-- Одна строка на сообщение. Для атрибутов и привязки к группе берём последнюю загруженную версию.
CREATE LOCAL TEMP TABLE mart_messages ON COMMIT PRESERVE ROWS AS
SELECT h.msg_id, CAST(SUBSTR(h.msg_time, 1, 10) AS DATE) AS sent_date,
       s.msg_from, s.msg_to, g.hk_group_id
FROM dv.h_chats h
LEFT JOIN (
    SELECT hk_msg_id, msg_from, msg_to,
           ROW_NUMBER() OVER (PARTITION BY hk_msg_id ORDER BY load_date DESC) AS rn
    FROM dv.s_chat_info
) s ON s.hk_msg_id = h.hk_msg_id AND s.rn = 1
LEFT JOIN (
    SELECT hk_msg_id, hk_group_id,
           ROW_NUMBER() OVER (PARTITION BY hk_msg_id ORDER BY load_date DESC, hk_group_id) AS rn
    FROM dv.l_groups
) g ON g.hk_msg_id = h.hk_msg_id AND g.rn = 1;

-- Обновляем три результата одной транзакцией.
DELETE FROM dm.activity_monthly;
INSERT INTO dm.activity_monthly
WITH calendar_days AS (
    SELECT slice_day FROM (
        SELECT DISTINCT sent_date::TIMESTAMP AS ts FROM mart_messages WHERE sent_date IS NOT NULL
    ) dates TIMESERIES slice_day AS '1 day' OVER (ORDER BY ts)
), months AS (
    SELECT DISTINCT DATE_TRUNC('month', slice_day)::DATE AS month_start FROM calendar_days
), activity AS (
    SELECT DATE_TRUNC('month', sent_date)::DATE AS month_start,
           COUNT(*) AS message_count, COUNT(DISTINCT msg_from) AS author_count,
           COUNT(DISTINCT hk_group_id) AS group_count, COUNT(DISTINCT sent_date) AS active_days
    FROM mart_messages GROUP BY 1
)
SELECT m.month_start, COALESCE(a.message_count, 0), COALESCE(a.author_count, 0),
       COALESCE(a.group_count, 0), COALESCE(a.active_days, 0),
       a.message_count::NUMERIC / NULLIF(a.author_count, 0)
FROM months m LEFT JOIN activity a USING (month_start);

DELETE FROM dm.group_activity;
INSERT INTO dm.group_activity
WITH names AS (
    SELECT hk_group_id, title,
           ROW_NUMBER() OVER (PARTITION BY hk_group_id ORDER BY load_date DESC) AS rn
    FROM dv.s_group_info
), activity AS (
    SELECT hk_group_id, COUNT(*) AS message_count, COUNT(DISTINCT msg_from) AS author_count,
           MIN(sent_date) AS first_date, MAX(sent_date) AS last_date
    FROM mart_messages GROUP BY hk_group_id
), total AS (SELECT COUNT(*) AS messages FROM mart_messages)
SELECT h.group_id, n.title, COALESCE(a.message_count, 0), COALESCE(a.author_count, 0),
       a.first_date, a.last_date, 100.0 * COALESCE(a.message_count, 0) / NULLIF(t.messages, 0)
FROM dv.h_groups h CROSS JOIN total t
LEFT JOIN names n ON n.hk_group_id = h.hk_group_id AND n.rn = 1
LEFT JOIN activity a ON a.hk_group_id = h.hk_group_id;

DELETE FROM dm.user_activity;
INSERT INTO dm.user_activity
WITH names AS (
    SELECT hk_person_id, name,
           ROW_NUMBER() OVER (PARTITION BY hk_person_id ORDER BY load_date DESC) AS rn
    FROM dv.s_person_info
), sent AS (
    SELECT msg_from, COUNT(*) AS messages, COUNT(DISTINCT hk_group_id) AS groups_used,
           MAX(sent_date) AS last_date, COUNT(DISTINCT msg_to) AS recipients
    FROM mart_messages GROUP BY msg_from
), received AS (
    SELECT msg_to, COUNT(*) AS messages FROM mart_messages GROUP BY msg_to
)
SELECT h.person_id, n.name, COALESCE(s.messages, 0), COALESCE(r.messages, 0),
       COALESCE(s.groups_used, 0), s.last_date, COALESCE(s.recipients, 0)
FROM dv.h_people h
LEFT JOIN names n ON n.hk_person_id = h.hk_person_id AND n.rn = 1
LEFT JOIN sent s ON s.msg_from = h.person_id
LEFT JOIN received r ON r.msg_to = h.person_id;
