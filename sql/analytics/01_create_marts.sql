CREATE TABLE IF NOT EXISTS dm.activity_monthly (
    month_start DATE PRIMARY KEY ENABLED,
    message_count INT NOT NULL,
    author_count INT NOT NULL,
    group_count INT NOT NULL,
    active_days INT NOT NULL,
    messages_per_author NUMERIC(18,4)
);

CREATE TABLE IF NOT EXISTS dm.group_activity (
    group_id INT PRIMARY KEY ENABLED,
    group_name VARCHAR(200),
    message_count INT NOT NULL,
    author_count INT NOT NULL,
    first_message_date DATE,
    last_message_date DATE,
    message_share_pct NUMERIC(7,4)
);

CREATE TABLE IF NOT EXISTS dm.user_activity (
    person_id INT PRIMARY KEY ENABLED,
    person_name VARCHAR(200),
    sent_count INT NOT NULL,
    received_count INT NOT NULL,
    group_count INT NOT NULL,
    last_sent_date DATE,
    recipient_count INT NOT NULL
);
