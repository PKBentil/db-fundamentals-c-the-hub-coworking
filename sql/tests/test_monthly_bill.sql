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
SELECT pg_temp.check_true('January and February: all 16 invoices match what was owed',
    (SELECT count(*) = 16 AND bool_and(not_invoiced = 0)
     FROM (SELECT * FROM hub.monthly_bill('2025-01-01')
           UNION ALL SELECT * FROM hub.monthly_bill('2025-02-01')) x));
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
UPDATE hub.invoice SET status = 'VOID' WHERE invoice_no = 'INV-012';
SELECT pg_temp.check_true('a voided invoice no longer counts as charged',
    (SELECT not_invoiced = 420 FROM hub.monthly_bill('2025-02-01') WHERE member = 'Naa Dedei'));
INSERT INTO hub.invoice (invoice_no, member_id, membership_id, plan_price_id, billing_month, issued_on, amount)
SELECT 'TEST-012', member_id, membership_id, plan_price_id, billing_month, issued_on, 420
FROM hub.invoice WHERE invoice_no = 'INV-012';
SELECT pg_temp.check_true('once reissued at 420, nothing is outstanding',
    (SELECT not_invoiced = 0 FROM hub.monthly_bill('2025-02-01') WHERE member = 'Naa Dedei'));

UPDATE hub.booking SET status = 'CANCELLED'
 WHERE period = tsrange('2025-02-28 09:00', '2025-02-28 11:00')
   AND resource_id = (SELECT resource_id FROM hub.resource WHERE name = 'Room B');
SELECT pg_temp.check_true('cancelling the booking removes the charge and shows the 120 overcharge',
    (SELECT extra_charge = 0 AND not_invoiced = -120 FROM hub.monthly_bill('2025-02-01') WHERE member = 'Naa Dedei'));

-- A new price applies from its own month only
UPDATE hub.plan_price SET valid_to = '2025-03-01' WHERE monthly_fee = 300;
INSERT INTO hub.plan_price (plan_id, monthly_fee, extra_room_hour_fee, valid_from)
SELECT plan_id, 350, 70, '2025-03-01' FROM hub.plan WHERE code = 'FLEX';
SELECT pg_temp.check_true('a March price rise leaves February alone',
    (SELECT monthly_fee = 300 FROM hub.monthly_bill('2025-02-01') WHERE member = 'Kojo Anane')
    AND (SELECT monthly_fee = 350 FROM hub.monthly_bill('2025-03-01') WHERE member = 'Kojo Anane'));

-- The coming virtual office: rows only, no schema change (prices are made up)
INSERT INTO hub.plan (code, name, category, included_room_hours) VALUES ('VIRTUAL', 'Virtual Office', 'VIRTUAL', 0);
INSERT INTO hub.plan_price (plan_id, monthly_fee, extra_room_hour_fee, valid_from)
SELECT plan_id, 150, 80, '2025-01-01' FROM hub.plan WHERE code = 'VIRTUAL';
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
