-- =====================================================================
-- The Hub Coworking: improvement beyond the brief.
-- monthly_bill(month): what each member should pay for a month, including
-- extra room hours, next to what was actually invoiced.
--
-- Why: every plan has an extra-room-hour fee, but nothing worked out when it
-- is owed. See "Improvement beyond the brief" in MODEL.md.
--
-- Run after 01_schema, 02_seed and 03_audit. Re-runnable.
--   Get-Content sql\05_monthly_bill.sql | docker exec -i labdb psql -U postgres -d hub -v ON_ERROR_STOP=1 -q
-- =====================================================================
\set ON_ERROR_STOP 1
SET search_path = hub, public;

-- One row per member with a plan at the end of the month. Any day in the month will do.
--   not_invoiced > 0 : money still to be charged
--   not_invoiced < 0 : the member was charged too much
-- The plan, price and included hours are those in force on the last day of the month, the
-- same rule invoices follow (MODEL.md #6). Only confirmed ROOM bookings use up
-- included hours (#8, #12).
CREATE OR REPLACE FUNCTION monthly_bill(p_month date)
RETURNS TABLE (
    member_id           bigint,
    member              text,
    plan                text,
    included_room_hours integer,
    room_hours          integer,
    extra_hours         integer,
    monthly_fee         numeric,
    extra_charge        numeric,
    amount_due          numeric,
    amount_invoiced     numeric,
    not_invoiced        numeric
)
LANGUAGE sql STABLE SET search_path = hub, public AS $$
    WITH month AS (
        SELECT date_trunc('month', p_month)::date                                 AS first_day,
               (date_trunc('month', p_month) + interval '1 month')::date          AS next_month,
               (date_trunc('month', p_month) + interval '1 month - 1 day')::date  AS last_day
    ),
    room_use AS (
        SELECT b.member_id,
               sum(extract(epoch FROM upper(b.period) - lower(b.period)) / 3600)::int AS hours
        FROM booking b
        JOIN resource r ON r.resource_id = b.resource_id AND r.resource_type = 'ROOM'
        CROSS JOIN month
        WHERE b.status = 'CONFIRMED'
          AND lower(b.period) >= month.first_day
          AND lower(b.period) <  month.next_month
        GROUP BY b.member_id
    ),
    invoiced AS (
        SELECT i.member_id, sum(i.amount) AS amount
        FROM invoice i
        JOIN month ON i.billing_month = month.first_day
        WHERE i.status <> 'VOID'
        GROUP BY i.member_id
    ),
    bill AS (
        SELECT m.member_id,
               m.full_name,
               p.code,
               pp.included_room_hours,
               coalesce(u.hours, 0) AS room_hours,
               -- CASE: greatest() ignores NULL, so a plan with no price that day would show 0
               CASE WHEN pp.included_room_hours IS NOT NULL
                    THEN greatest(coalesce(u.hours, 0) - pp.included_room_hours, 0) END AS extra_hours,
               pp.monthly_fee,
               pp.extra_room_hour_fee,
               coalesce(i.amount, 0) AS invoiced
        FROM month
        JOIN membership ms  ON daterange(ms.valid_from, ms.valid_to) @> month.last_day
        JOIN member m       ON m.member_id = ms.member_id
        JOIN plan p         ON p.plan_id = ms.plan_id
        -- LEFT JOIN: a plan with no price that day shows an empty amount instead of vanishing
        LEFT JOIN plan_price pp ON pp.plan_id = p.plan_id
                               AND daterange(pp.valid_from, pp.valid_to) @> month.last_day
        LEFT JOIN room_use u ON u.member_id = m.member_id    -- keeps members who booked nothing
        LEFT JOIN invoiced i ON i.member_id = m.member_id    -- keeps members not invoiced yet
    )
    SELECT b.member_id,
           b.full_name,
           b.code,
           b.included_room_hours,
           b.room_hours,
           b.extra_hours,
           b.monthly_fee,
           b.extra_hours * b.extra_room_hour_fee,
           b.monthly_fee + b.extra_hours * b.extra_room_hour_fee,
           b.invoiced,
           b.monthly_fee + b.extra_hours * b.extra_room_hour_fee - b.invoiced
    FROM bill b
    ORDER BY b.full_name, b.member_id
$$;

\echo
\echo 'Monthly bill, February 2025 (GHS)'
SELECT member, plan, included_room_hours AS included, room_hours AS used, extra_hours AS extra,
       monthly_fee, extra_charge, amount_due, amount_invoiced, not_invoiced
FROM monthly_bill(DATE '2025-02-01');
