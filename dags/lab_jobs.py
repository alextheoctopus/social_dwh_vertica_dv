import json
import os
import subprocess
import sys
from datetime import timedelta
from pathlib import Path

import pendulum
import sqlparse
import vertica_python
from airflow import DAG
from airflow.models import DagModel, TaskInstance, DagRun
from airflow.models.serialized_dag import SerializedDagModel
from airflow.operators.python import PythonOperator
from airflow.utils.session import create_session
from croniter import croniter

ROOT = Path("/opt/lab")
START = pendulum.datetime(2024, 1, 1, tz="UTC")


def connect():
    """Открывает и возвращает соединение с базой social_dwh в Vertica.

    Пароль берётся из переменной окружения VERTICA_DB_PASSWORD.
    Автоматическая фиксация транзакций отключена.
    """
    return vertica_python.connect(
        host="vertica", database="social_dwh", user="dbadmin",
        password=os.environ["VERTICA_DB_PASSWORD"], autocommit=False,
    )


def script(cursor, path):
    """Выполняет через cursor команды из файла path относительно каталога sql.

    Разбирает файл на отдельные SQL-команды и выполняет их по порядку.
    Если команда вернула строки, считывает их перед следующей командой.
    """
    for statement in sqlparse.split((ROOT / "sql" / path).read_text(encoding="utf-8")):
        cursor.execute(statement)
        if cursor.description:
            cursor.fetchall()


def prepare():
    """Запускает подготовку CSV в отдельном процессе Python.

    Скрипт записывает очищенные файлы в data/clean. При ненулевом коде
    завершения исключение передаётся Airflow, чтобы остановить загрузку.
    """
    subprocess.run([sys.executable, ROOT / "scripts/prepare_csv.py"], check=True)


def load_layer(ddl, dml, tables, replace=False):
    """Создаёт таблицы слоя по скрипту ddl и загружает данные скриптом dml.

    При replace=True сначала создаёт схемы и очищает таблицы из tables.
    Возвращает прирост числа строк за загрузку. Для STG отсчёт начинается
    после очистки, поэтому результат равен размеру загруженного снимка.
    Airflow сохраняет это число в XCom для системной витрины.
    """
    with connect() as db:
        c = db.cursor()
        if replace:
            script(c, 'stg/00_create_shemas.sql')
        script(c, ddl)
        if replace:
            for table in tables:
                c.execute(f"DELETE FROM {table}")
        def count():
            """Возвращает суммарное число строк во всех таблицах текущего слоя."""
            c.execute("SELECT " + " + ".join(f"(SELECT COUNT(*) FROM {t})" for t in tables))
            return c.fetchone()[0]
        before = count()
        script(c, dml)
        inserted = count() - before
        db.commit()
        return inserted


def refresh_analytics():
    """Создаёт аналитические витрины при первом запуске и обновляет их из Data Vault.

    Пересчитывает показатели по месяцам, группам и пользователям,
    затем фиксирует результаты обновления трёх таблиц схемы dm.
    """
    with connect() as db:
        cursor = db.cursor()
        script(cursor, "analytics/01_create_marts.sql")
        script(cursor, "analytics/02_refresh_marts.sql")
        db.commit()


def snapshot():
    """Обновляет в Vertica снимки расписаний и выполнения задач Airflow.

    Сопоставляет эталон из monitoring/expected.json с активными DAG
    и их шагами. Собирает состояния задач для запусков с логической датой
    за последние 30 дней. Для успешных шагов загрузки берёт из XCom число строк.
    Заменяет содержимое обеих таблиц снимков в схеме sys одной транзакцией.
    """
    expected = json.loads((ROOT / "monitoring/expected.json").read_text())
    now = pendulum.now("UTC")
    schedules, runs = [], []
    with create_session() as session:
        dags = {d.dag_id: d for d in session.query(DagModel).filter_by(is_active=True)}
        for key in sorted(set(expected) | set(dags)):
            spec = expected.get(key, {})
            dag = dags.get(key)
            serialized = SerializedDagModel.get(key, session=session) if dag else None
            actual_tasks = set(serialized.dag.task_ids if serialized else [])
            wanted = set(spec.get("tasks", []))
            cron = str(dag.schedule_interval) if dag and dag.schedule_interval else None
            schedules.append((key, spec.get("cron"), cron, key in expected, bool(dag),
                              bool(cron and croniter.is_valid(cron)), dag.is_paused if dag else None,
                              ",".join(sorted(wanted - actual_tasks)), ",".join(sorted(actual_tasks - wanted)),
                              dag.next_dagrun_create_after if dag else None, now))
        query = session.query(TaskInstance, DagRun.run_type).join(
            DagRun, (TaskInstance.dag_id == DagRun.dag_id) & (TaskInstance.run_id == DagRun.run_id)
        ).filter(DagRun.execution_date >= now - timedelta(days=30))
        for ti, kind in query:
            loaded = None
            if ti.dag_id == "load_social_dwh" and ti.task_id.startswith("load_") and ti.state == "success":
                loaded = ti.xcom_pull(task_ids=ti.task_id, session=session)
            runs.append((ti.dag_id, ti.run_id, ti.task_id, kind, ti.state or "pending",
                         ti.prev_attempted_tries, ti.start_date, ti.end_date, ti.duration, loaded, now))
    with connect() as db:
        c = db.cursor()
        script(c, "system/01_monitoring.sql")
        for table, rows in [("schedule_snapshot", schedules), ("task_snapshot", runs)]:
            c.execute(f"DELETE FROM sys.{table}")
            for row in rows:
                params = ", ".join(["%s"] * len(row))
                c.execute(f"INSERT INTO sys.{table} VALUES ({params})", row)
        db.commit()


with DAG("load_social_dwh", schedule="0 3 * * *", start_date=START,
         catchup=False, max_active_runs=1) as load_dag:
    previous = PythonOperator(task_id="prepare_csv", python_callable=prepare)
    layers = [
        ("staging", "stg/01_create_stg_tables.sql", "stg/02_load_stg.sql",
         ["stg.people", "stg.groups", "stg.chats"]),
        ("hubs", "data_vault/01_create_hubs.sql", "data_vault/02_load_hubs.sql",
         ["dv.h_people", "dv.h_groups", "dv.h_chats"]),
        ("links", "data_vault/04_create_links.sql", "data_vault/05_load_links.sql",
         ["dv.l_chat_owners", "dv.l_person_chat", "dv.l_groups"]),
        ("satellites", "data_vault/06_create_satellites.sql", "data_vault/07_load_satellites.sql",
         ["dv.s_person_info", "dv.s_group_info", "dv.s_chat_info"]),
    ]
    for layer, ddl, dml, tables in layers:
        task = PythonOperator(task_id=f"load_{layer}", python_callable=load_layer,
                              op_kwargs=dict(ddl=ddl, dml=dml, tables=tables, replace=layer == "staging"))
        previous >> task
        previous = task

    previous >> PythonOperator(task_id="refresh_analytics", python_callable=refresh_analytics)


with DAG("refresh_monitoring", schedule="*/15 * * * *", start_date=START,
         catchup=False, max_active_runs=1) as monitor_dag:
    PythonOperator(task_id="refresh_snapshot", python_callable=snapshot)
