-- =====================================================================
-- The Hub Coworking: answers to BUSINESS_QUESTIONS.md.
-- Today is 2025-02-28; "last month" is February 2025.
-- Run after 01_schema, 02_seed and 03_audit:
--   Get-Content sql\04_business_questions.sql | docker exec -i labdb psql -U postgres -d hub
--
-- Only CONFIRMED bookings count as use, and VOID invoices are not revenue.
-- Months are written as >= first day and < first day of the next month, so
-- nothing on the last day is missed.
-- =====================================================================
SET search_path = hub, public;

\echo
\echo 'Q1. How well is each room used? (February 2025)'
-- Q1: For every room, hours booked in February as a share of its weekday 09:00-17:00 hours, including rooms nobody booked.
WITH available AS (
    SELECT count(*) * 8 AS hours                       -- 8 opening hours per weekday
    FROM generate_series(DATE '2025-02-01', DATE '2025-02-28', interval '1 day') AS d(day)
    WHERE extract(isodow FROM d.day) <= 5
)
SELECT r.name AS room,
       coalesce(sum(extract(epoch FROM upper(b.period) - lower(b.period)) / 3600), 0)::int AS hours_booked,
       a.hours AS hours_available,
       round(coalesce(sum(extract(epoch FROM upper(b.period) - lower(b.period)) / 3600), 0)
             * 100 / a.hours, 2) AS used_percent
FROM resource r
CROSS JOIN available a
LEFT JOIN booking b                                    -- LEFT JOIN keeps rooms with no bookings
       ON b.resource_id = r.resource_id
      AND b.status = 'CONFIRMED'                       -- these filters must be in ON, not WHERE:
      AND lower(b.period) >= TIMESTAMP '2025-02-01'    -- in WHERE they would drop the unbooked rooms
      AND lower(b.period) <  TIMESTAMP '2025-03-01'
WHERE r.resource_type = 'ROOM'
GROUP BY r.resource_id, r.name, a.hours
ORDER BY used_percent DESC, r.name;

\echo
\echo 'Q2. How much revenue does each member bring? (January and February 2025, GHS)'
-- Q2: Invoiced amounts (paid or not) per member for January and February, including members with no invoices.
SELECT m.full_name AS member,
       coalesce(sum(i.amount) FILTER (WHERE i.billing_month = DATE '2025-01-01'), 0) AS january,
       coalesce(sum(i.amount) FILTER (WHERE i.billing_month = DATE '2025-02-01'), 0) AS february,
       coalesce(sum(i.amount), 0) AS total
FROM member m
LEFT JOIN invoice i
       ON i.member_id = m.member_id
      AND i.status <> 'VOID'
      AND i.billing_month IN (DATE '2025-01-01', DATE '2025-02-01')
GROUP BY m.member_id, m.full_name
ORDER BY total DESC, member;

\echo
\echo 'Q3. Which members are barely using what they pay for? (February 2025)'
-- Q3: Members whose February room hours are below what their plan includes, least used first, including members who booked nothing.
-- Plans include ROOM hours, so only rooms are compared (MODEL.md #8); desk hours are shown for context.
WITH usage AS (
    SELECT m.member_id,
           m.full_name,
           p.code AS plan,
           pp.included_room_hours,
           coalesce(sum(extract(epoch FROM upper(b.period) - lower(b.period)) / 3600)
                    FILTER (WHERE r.resource_type = 'ROOM'), 0)::int AS room_hours,
           coalesce(sum(extract(epoch FROM upper(b.period) - lower(b.period)) / 3600)
                    FILTER (WHERE r.resource_type = 'DESK'), 0)::int AS desk_hours
    FROM member m
    JOIN membership ms                                 -- the plan held at month end, the one invoiced (#6)
      ON ms.member_id = m.member_id
     AND ms.valid_from <= DATE '2025-02-28'
     AND (ms.valid_to IS NULL OR ms.valid_to > DATE '2025-02-28')
    JOIN plan p ON p.plan_id = ms.plan_id
    JOIN plan_price pp                                 -- the hours that plan included on that day (#23)
      ON pp.plan_id = p.plan_id
     AND pp.valid_from <= DATE '2025-02-28'
     AND (pp.valid_to IS NULL OR pp.valid_to > DATE '2025-02-28')
    LEFT JOIN booking b
           ON b.member_id = m.member_id
          AND b.status = 'CONFIRMED'
          AND lower(b.period) >= TIMESTAMP '2025-02-01'
          AND lower(b.period) <  TIMESTAMP '2025-03-01'
    LEFT JOIN resource r ON r.resource_id = b.resource_id
    GROUP BY m.member_id, m.full_name, p.code, pp.included_room_hours
)
SELECT full_name AS member,
       plan,
       included_room_hours,
       room_hours,
       included_room_hours - room_hours AS unused_room_hours,
       round(room_hours * 100.0 / included_room_hours, 1) AS used_percent,
       desk_hours
FROM usage
WHERE room_hours < included_room_hours
ORDER BY used_percent, unused_room_hours DESC, member;

\echo
\echo 'Q4. Reconstruct an invoice, for a dispute. (Zainab Musah, January against February 2025)'
-- Q4: Each invoice with the plan and fee it was raised under, and the plan change (who and when) that explains the difference.
SELECT i.invoice_no,
       to_char(i.billing_month, 'YYYY-MM') AS month,
       i.issued_on,
       p.code AS plan_when_raised,
       pp.monthly_fee AS plan_fee,
       i.amount,
       i.status,
       i.amount - lag(i.amount) OVER w AS difference,
       CASE WHEN lag(p.code) OVER w <> p.code
            THEN 'Moved from ' || lag(p.code) OVER w || ' to ' || p.code
                 || ' on ' || ms.valid_from || coalesce(', changed by ' || a.changed_by, '')
            WHEN lag(i.plan_price_id) OVER w <> i.plan_price_id
            THEN 'The price of ' || p.code || ' changed'
       END AS why_it_differs
FROM invoice i
JOIN member m      ON m.member_id = i.member_id
JOIN membership ms ON ms.membership_id = i.membership_id    -- the plan period the invoice itself points to
JOIN plan p        ON p.plan_id = ms.plan_id
JOIN plan_price pp ON pp.plan_price_id = i.plan_price_id
LEFT JOIN LATERAL (                                         -- who started that plan period
    SELECT al.changed_by
    FROM audit_log al
    WHERE al.table_name = 'membership'
      AND al.row_key = ms.membership_id::text
      AND al.action = 'INSERT'
    ORDER BY al.changed_at                                  -- earliest: the real change, not a later import
    LIMIT 1
) a ON true
WHERE m.email = 'zainab@sahelfoods.com'
  AND i.billing_month IN (DATE '2025-01-01', DATE '2025-02-01')
  AND i.status <> 'VOID'
WINDOW w AS (ORDER BY i.billing_month)
ORDER BY i.billing_month;

\echo
\echo 'Q5. Which plan was a member on, on a given date? (Bright Asare on 2025-01-10)'
-- Q5: The membership period that contains the date; valid_to is exclusive, and empty means still current.
SELECT m.full_name AS member,
       DATE '2025-01-10' AS on_date,
       p.code AS plan,
       ms.valid_from,
       ms.valid_to
FROM member m
JOIN membership ms ON ms.member_id = m.member_id
JOIN plan p        ON p.plan_id = ms.plan_id
WHERE m.email = 'bright@voltalabs.com'
  AND ms.valid_from <= DATE '2025-01-10'
  AND (ms.valid_to IS NULL OR ms.valid_to > DATE '2025-01-10');
