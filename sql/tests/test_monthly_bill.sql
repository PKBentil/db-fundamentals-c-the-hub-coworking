-- =====================================================================
-- Proves monthly_bill() charges extra room hours correctly and spots money
-- that was not invoiced. Run after 01, 02, 03 and 05.
-- ROLLS BACK at the end. Every result line should start with PASS.
--   Get-Content sql\tests\test_monthly_bill.sql | docker exec -i labdb psql -U postgres -d hub -q -t
-- =====================================================================
\set ON_ERROR_STOP 1
-- search_path is deliberately NOT set: the function must work for any client.
BEGIN;
SET LOCAL app.staff = 'manager';

CREATE FUNCTION pg_temp.check_true(label text, ok boolean) RETURNS text
LANGUAGE sql AS $$ SELECT CASE WHEN ok THEN 'PASS  ' ELSE 'FAIL  ' END || label $$;

CREATE FUNCTION pg_temp.book(who text, what text, starts timestamp, ends timestamp) RETURNS void
LANGUAGE sql AS $$
    INSERT INTO hub.booking (member_id, resource_id, period)
    SELECT m.member_id, r.resource_id, tsrange(starts, ends)
    FROM hub.member m, hub.resource r WHERE m.full_name = who AND r.name = what
$$;

-- The real data
-- What each seeded member owes. One line per member and month, so a failure names the bill that is wrong.
WITH expected (month, member, plan, amount_due) AS (VALUES
    (DATE '2025-01-01', 'Bright Asare', 'STUDIO',   2000),
    (DATE '2025-01-01', 'Efua',         'STUDIO',   2000),
    (DATE '2025-01-01', 'Kojo Anane',   'FLEX',      300),
    (DATE '2025-01-01', 'Linda Owusu',  'RESIDENT',  900),
    (DATE '2025-01-01', 'Naa Dedei',    'FLEX',      300),
    (DATE '2025-01-01', 'Nii Armah',    'RESIDENT',  900),
    (DATE '2025-01-01', 'Tunde Bello',  'RESIDENT',  900),
    (DATE '2025-01-01', 'Zainab Musah', 'RESIDENT',  900),
    (DATE '2025-02-01', 'Bright Asare', 'STUDIO',   2000),
    (DATE '2025-02-01', 'Efua',         'STUDIO',   2000),
    (DATE '2025-02-01', 'Kojo Anane',   'FLEX',      300),
    (DATE '2025-02-01', 'Linda Owusu',  'RESIDENT',  900),
    (DATE '2025-02-01', 'Naa Dedei',    'FLEX',      300),
    (DATE '2025-02-01', 'Nii Armah',    'RESIDENT',  900),
    (DATE '2025-02-01', 'Tunde Bello',  'RESIDENT',  900),
    (DATE '2025-02-01', 'Zainab Musah', 'FLEX',      300)
),
actual AS (
    SELECT months.month, b.*
    FROM (VALUES (DATE '2025-01-01'), (DATE '2025-02-01')) AS months(month)
    CROSS JOIN LATERAL hub.monthly_bill(months.month) b
)
SELECT pg_temp.check_true(
           format('%s %s: expected %s at %s, fully invoiced; got %s at %s, %s not invoiced',
                  to_char(month, 'YYYY-MM'), member, e.plan, e.amount_due,
                  coalesce(a.plan, 'no bill'), a.amount_due, a.not_invoiced),
           coalesce(a.plan = e.plan AND a.amount_due = e.amount_due AND a.not_invoiced = 0, false))
FROM expected e
FULL JOIN actual a USING (month, member)     -- FULL JOIN: a missing or an unexpected bill also fails
ORDER BY month, member;
SELECT pg_temp.check_true('Efua, who booked nothing, is still billed the plan fee',
    (SELECT room_hours = 0 AND amount_due = 2000 FROM hub.monthly_bill('2025-02-01') WHERE member = 'Efua'));
SELECT pg_temp.check_true('Zainab is on RESIDENT in January and FLEX in February',
    (SELECT plan = 'RESIDENT' FROM hub.monthly_bill('2025-01-01') WHERE member = 'Zainab Musah')
    AND (SELECT plan = 'FLEX' FROM hub.monthly_bill('2025-02-01') WHERE member = 'Zainab Musah'));
SELECT pg_temp.check_true('any day in the month gives the same bill',
    NOT EXISTS (SELECT * FROM hub.monthly_bill('2025-02-01') EXCEPT SELECT * FROM hub.monthly_bill('2025-02-28')));

-- Naa has used exactly 4 of 4 hours
SELECT pg_temp.check_true('using exactly the included hours costs nothing extra',
    (SELECT room_hours = 4 AND extra_charge = 0 FROM hub.monthly_bill('2025-02-01') WHERE member = 'Naa Dedei'));
SELECT pg_temp.book('Naa Dedei', 'Desk 1', '2025-02-28 09:00', '2025-02-28 11:00');
SELECT pg_temp.check_true('desk hours never cost extra',
    (SELECT extra_charge = 0 FROM hub.monthly_bill('2025-02-01') WHERE member = 'Naa Dedei'));
SELECT pg_temp.book('Naa Dedei', 'Room B', '2025-02-28 09:00', '2025-02-28 11:00');
SELECT pg_temp.check_true('2 hours over on FLEX: 2 x 60 = 120 owed and not invoiced',
    (SELECT extra_hours = 2 AND extra_charge = 120 AND amount_due = 420 AND not_invoiced = 120
     FROM hub.monthly_bill('2025-02-01') WHERE member = 'Naa Dedei'));
SELECT pg_temp.check_true('nobody else''s bill changed',
    (SELECT bool_and(not_invoiced = 0) FROM hub.monthly_bill('2025-02-01') WHERE member <> 'Naa Dedei'));

-- Void the old invoice and reissue it with the extra hours
SELECT i.invoice_id AS naa_invoice
FROM hub.invoice i JOIN hub.member m ON m.member_id = i.member_id
WHERE m.email = 'naa.dedei@example.com' AND i.billing_month = '2025-02-01'
\gset
UPDATE hub.invoice SET status = 'VOID' WHERE invoice_id = :naa_invoice;
SELECT pg_temp.check_true('a voided invoice no longer counts as charged',
    (SELECT not_invoiced = 420 FROM hub.monthly_bill('2025-02-01') WHERE member = 'Naa Dedei'));
INSERT INTO hub.invoice (invoice_no, member_id, membership_id, plan_price_id, billing_month, issued_on, amount)
SELECT 'TEST-REISSUE', member_id, membership_id, plan_price_id, billing_month, issued_on, 420
FROM hub.invoice WHERE invoice_id = :naa_invoice;
SELECT pg_temp.check_true('once reissued at 420, nothing is outstanding',
    (SELECT not_invoiced = 0 FROM hub.monthly_bill('2025-02-01') WHERE member = 'Naa Dedei'));

UPDATE hub.booking SET status = 'CANCELLED'
 WHERE period = tsrange('2025-02-28 09:00', '2025-02-28 11:00')
   AND resource_id = (SELECT resource_id FROM hub.resource WHERE name = 'Room B');
SELECT pg_temp.check_true('cancelling the booking removes the charge and shows the 120 overcharge',
    (SELECT extra_charge = 0 AND not_invoiced = -120 FROM hub.monthly_bill('2025-02-01') WHERE member = 'Naa Dedei'));

-- New terms (dearer, and fewer included hours) apply from their own month only
UPDATE hub.plan_price SET valid_to = '2025-03-01'
 WHERE plan_id = (SELECT plan_id FROM hub.plan WHERE code = 'FLEX');
INSERT INTO hub.plan_price (plan_id, monthly_fee, included_room_hours, extra_room_hour_fee, valid_from)
SELECT plan_id, 350, 2, 70, '2025-03-01' FROM hub.plan WHERE code = 'FLEX';
SELECT pg_temp.check_true('a March price rise leaves February alone',
    (SELECT monthly_fee = 300 FROM hub.monthly_bill('2025-02-01') WHERE member = 'Kojo Anane')
    AND (SELECT monthly_fee = 350 FROM hub.monthly_bill('2025-03-01') WHERE member = 'Kojo Anane'));
SELECT pg_temp.check_true('cutting included hours from 4 to 2 in March leaves February alone',
    (SELECT included_room_hours = 4 AND room_hours = 4 AND extra_hours = 0
     FROM hub.monthly_bill('2025-02-01') WHERE member = 'Naa Dedei'));
SELECT pg_temp.book('Kojo Anane', 'Room B', '2025-03-03 09:00', '2025-03-03 12:00');
SELECT pg_temp.check_true('3 hours in March on the new terms: 1 extra hour, 350 + 70 = 420',
    (SELECT included_room_hours = 2 AND extra_hours = 1 AND amount_due = 420
     FROM hub.monthly_bill('2025-03-01') WHERE member = 'Kojo Anane'));

-- The coming virtual office: rows only, no schema change (prices are made up)
INSERT INTO hub.plan (code, name, category) VALUES ('VIRTUAL', 'Virtual Office', 'VIRTUAL');
INSERT INTO hub.plan_price (plan_id, monthly_fee, included_room_hours, extra_room_hour_fee, valid_from)
SELECT plan_id, 150, 0, 80, '2025-01-01' FROM hub.plan WHERE code = 'VIRTUAL';
INSERT INTO hub.plan_feature (plan_id, feature_id)
SELECT p.plan_id, f.feature_id FROM hub.plan p, hub.feature f
WHERE p.code = 'VIRTUAL' AND f.code IN ('BUSINESS_ADDRESS', 'MAIL_HANDLING', 'ROOM_BOOKING');
INSERT INTO hub.member (full_name, email) VALUES ('Virtual Test', 'virtual.test@example.com');
INSERT INTO hub.membership (member_id, plan_id, valid_from)
SELECT m.member_id, p.plan_id, '2025-02-01' FROM hub.member m, hub.plan p
WHERE m.full_name = 'Virtual Test' AND p.code = 'VIRTUAL';
SELECT pg_temp.book('Virtual Test', 'Room A', '2025-02-28 13:00', '2025-02-28 16:00');
SELECT pg_temp.check_true('a virtual member pays for every room hour: 150 + 3 x 80 = 390',
    (SELECT included_room_hours = 0 AND extra_hours = 3 AND amount_due = 390 AND not_invoiced = 390
     FROM hub.monthly_bill('2025-02-01') WHERE member = 'Virtual Test'));
SELECT pg_temp.check_true('a member is not billed for months before they joined',
    NOT EXISTS (SELECT 1 FROM hub.monthly_bill('2025-01-01') WHERE member = 'Virtual Test'));

ROLLBACK;
