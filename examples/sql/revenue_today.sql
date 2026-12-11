-- title: Revenue today
-- strip: revenue
-- format.revenue: currency $
-- label.revenue: Revenue
-- format.orders: integer
-- format.refund_rate: percent
-- label.refund_rate: Refunds
--
-- One row in, one tile per column out. A column named <x>__prev is not shown:
-- it is compared against <x> and drawn as a green/red ▲/▼ percentage.
-- Table and column names are placeholders for your own schema (Postgres syntax).
WITH t AS (
  SELECT
    SUM(amount)           FILTER (WHERE created_at >= date_trunc('day', now()))                      AS revenue,
    COUNT(*)              FILTER (WHERE created_at >= date_trunc('day', now()))                      AS orders,
    SUM(amount)           FILTER (WHERE created_at >= date_trunc('day', now()) - interval '1 day'
                                    AND created_at <  now() - interval '1 day')                      AS revenue__prev,
    100.0 * COUNT(*) FILTER (WHERE status = 'refunded' AND created_at >= date_trunc('day', now()))
          / NULLIF(COUNT(*) FILTER (WHERE created_at >= date_trunc('day', now())), 0)                AS refund_rate
  FROM orders
  WHERE created_at >= now() - interval '2 days'
)
SELECT COALESCE(revenue, 0) AS revenue, revenue__prev, orders, refund_rate
FROM t;
