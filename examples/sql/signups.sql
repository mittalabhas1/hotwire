-- title: Signups
-- strip: signups
-- label.signups: Signups
-- label.active_now: Online
SELECT
  COUNT(*) FILTER (WHERE created_at >= date_trunc('day', now()))                     AS signups,
  COUNT(*) FILTER (WHERE created_at >= date_trunc('day', now()) - interval '1 day'
                     AND created_at <  now() - interval '1 day')                     AS signups__prev,
  COUNT(*) FILTER (WHERE last_seen_at >= now() - interval '5 minutes')               AS active_now
FROM users;
