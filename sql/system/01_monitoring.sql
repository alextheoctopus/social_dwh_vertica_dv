CREATE SCHEMA IF NOT EXISTS sys;

CREATE TABLE IF NOT EXISTS sys.schedule_snapshot (
    dag_id VARCHAR(250) PRIMARY KEY ENABLED,
    expected_cron VARCHAR(200), actual_cron VARCHAR(200),
    is_expected BOOLEAN, is_present BOOLEAN, cron_valid BOOLEAN, paused BOOLEAN,
    missing_tasks VARCHAR(2048), extra_tasks VARCHAR(2048),
    next_run_at TIMESTAMPTZ, checked_at TIMESTAMPTZ NOT NULL
);

CREATE TABLE IF NOT EXISTS sys.task_snapshot (
    dag_id VARCHAR(250), run_id VARCHAR(250), task_id VARCHAR(250),
    run_type VARCHAR(50), task_state VARCHAR(50), attempt INT,
    started_at TIMESTAMPTZ, finished_at TIMESTAMPTZ, duration_seconds FLOAT,
    rows_loaded INT, checked_at TIMESTAMPTZ NOT NULL
);

CREATE OR REPLACE VIEW sys.schedule_check AS
SELECT s.*,
    CASE
        WHEN NOT is_present THEN 'MISSING'
        WHEN NOT is_expected THEN 'NOT_REGISTERED'
        WHEN NOT cron_valid THEN 'INVALID_CRON'
        WHEN expected_cron <> actual_cron THEN 'SCHEDULE_MISMATCH'
        WHEN paused THEN 'PAUSED'
        WHEN missing_tasks <> '' THEN 'MISSING_TASK'
        WHEN extra_tasks <> '' THEN 'EXTRA_TASK'
        ELSE 'OK'
    END AS check_status
FROM sys.schedule_snapshot s;

CREATE OR REPLACE VIEW sys.task_status AS
WITH runs AS (
    SELECT dag_id,
           run_id,
           MIN(started_at) AS first_task_started_at
    FROM sys.task_snapshot
    GROUP BY dag_id, run_id
    HAVING MIN(started_at) IS NOT NULL
),
ranked_runs AS (
    SELECT dag_id,
           run_id,
           ROW_NUMBER() OVER (
               PARTITION BY dag_id
               ORDER BY first_task_started_at DESC, run_id DESC
           ) AS rn
    FROM runs
)
SELECT t.dag_id, t.run_id, t.task_id, t.run_type, t.task_state,
       t.attempt, t.started_at, t.finished_at, t.duration_seconds,
       t.rows_loaded, t.checked_at
FROM sys.task_snapshot t
JOIN ranked_runs r
  ON r.dag_id = t.dag_id
 AND r.run_id = t.run_id
WHERE r.rn = 1;
