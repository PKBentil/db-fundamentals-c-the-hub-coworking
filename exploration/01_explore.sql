-- Questions asked of the raw CSV copies before designing anything.
-- Run after 00_raw_load.sql. The answers are written up in FINDING.md.

-- A: Which resource is booked more than once for the same hour? (the double-booking)
SELECT resource,
       hour_starting,
       count(*) AS times_booked,
       string_agg(booking_id || ':' || member_name, ', ') AS who
FROM raw.bookings
GROUP BY resource, hour_starting
HAVING count(*) > 1;

-- B: Each email should mean one person - check how often details repeat and whether they disagree.
SELECT member_email,
       count(DISTINCT member_name)  AS names,
       count(DISTINCT company)      AS companies,
       count(DISTINCT current_plan) AS plans,
       count(DISTINCT member_notes) AS notes,
       count(*)                     AS rows_repeating_it
FROM raw.bookings
GROUP BY member_email
ORDER BY member_email;

-- C: Zainab changed plan on 2025-02-01 - what plan do the bookings before and after show?
SELECT booking_id, hour_starting, current_plan
FROM raw.bookings
WHERE member_email = 'zainab@sahelfoods.com'
ORDER BY hour_starting;

-- D: Which invoiced members have no bookings at all?
SELECT DISTINCT i.member_email
FROM raw.invoices i
LEFT JOIN raw.bookings b ON b.member_email = i.member_email
WHERE b.member_email IS NULL;

-- D2: The reverse - which booking emails have no invoice? (exact text match, as a naive join would do it)
SELECT DISTINCT b.member_email
FROM raw.bookings b
LEFT JOIN raw.invoices i ON i.member_email = b.member_email
WHERE i.member_email IS NULL;

-- C2: The only plan history that exists is the manager's hand-typed change log.
SELECT * FROM raw.plan_changes ORDER BY changed_on;

-- E: Is there a list of rooms and desks, or only the ones someone happened to book?
SELECT resource, resource_type, count(*) AS bookings
FROM raw.bookings
GROUP BY resource, resource_type
ORDER BY resource_type, resource;

-- F1: Do all booking times parse, and what range of dates does the export cover?
SELECT min(hour_starting::timestamp) AS first_booking,
       max(hour_starting::timestamp) AS last_booking,
       count(*) FILTER (WHERE extract(minute FROM hour_starting::timestamp) <> 0) AS not_on_the_hour
FROM raw.bookings;

-- F2: Any bookings outside opening hours (weekdays 09:00-17:00)?
SELECT booking_id, resource, hour_starting,
       to_char(hour_starting::timestamp, 'Dy') AS weekday
FROM raw.bookings
WHERE extract(isodow FROM hour_starting::timestamp) > 5
   OR extract(hour FROM hour_starting::timestamp) NOT BETWEEN 9 AND 16;

-- G1: Invoices next to the plan whose fee they match - the invoice itself never says which plan.
SELECT i.invoice_no, i.member_email, i.month, i.amount_ghs, i.status,
       string_agg(p.plan, ' or ') AS plan_matching_fee
FROM raw.invoices i
LEFT JOIN raw.plans p ON p.monthly_fee_ghs = i.amount_ghs
GROUP BY i.invoice_no, i.member_email, i.month, i.amount_ghs, i.status
ORDER BY i.member_email, i.month;

-- G2: Does the booking's "current_plan" agree with the plan the February invoice was charged at?
SELECT DISTINCT lower(b.member_email) AS member, b.current_plan, i.amount_ghs AS feb_invoice, p.monthly_fee_ghs AS current_plan_fee
FROM raw.bookings b
JOIN raw.plans p ON p.plan = b.current_plan
LEFT JOIN raw.invoices i ON lower(i.member_email) = lower(b.member_email) AND i.month = '2025-02'
ORDER BY member;

-- H: February room hours per member vs hours their plan includes (case-insensitive, LEFT JOIN keeps non-bookers).
SELECT lower(i.member_email) AS member,
       count(b.booking_id) FILTER (WHERE b.resource_type = 'ROOM') AS feb_room_hours,
       count(b.booking_id) AS feb_all_hours,
       p.plan, p.included_room_hours
FROM raw.invoices i
JOIN raw.plans p ON p.monthly_fee_ghs = i.amount_ghs
LEFT JOIN raw.bookings b ON lower(b.member_email) = lower(i.member_email)
                        AND b.hour_starting LIKE '2025-02%'
WHERE i.month = '2025-02'
GROUP BY lower(i.member_email), p.plan, p.included_room_hours
ORDER BY member;

-- I: Free-form notes - what kinds of information hide in them?
SELECT DISTINCT lower(member_email) AS member, company, member_notes
FROM raw.bookings
WHERE member_notes IS NOT NULL
ORDER BY member;
