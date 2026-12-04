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
SELECT dag_id, run_id, task_id, run_type, task_state, attempt,
       started_at, finished_at, duration_seconds, rows_loaded, checked_at
FROM sys.task_snapshot;
