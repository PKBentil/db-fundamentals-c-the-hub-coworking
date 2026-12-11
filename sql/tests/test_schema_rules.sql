-- =====================================================================
-- Proves the schema's rules hold: each test tries something the business
-- says must (or must not) happen and checks the database's answer.
-- Run it after sql/02_seed.sql: the last test uses the real double-booking.
-- Runs inside a transaction and ROLLS BACK, so it leaves no data behind.
--   Get-Content sql\tests\test_schema_rules.sql | docker exec -i labdb psql -U postgres -d hub -q
-- Every line of output should start with PASS.
-- =====================================================================
\set ON_ERROR_STOP 1
-- search_path is deliberately NOT set: the rules must hold for any client.
BEGIN;

-- Run a statement that MUST be refused with the given SQLSTATE.
CREATE FUNCTION pg_temp.expect_error(label text, stmt text, expected text) RETURNS text
LANGUAGE plpgsql AS $$
BEGIN
    EXECUTE stmt;
    RETURN 'FAIL  ' || label || '  (was accepted)';
EXCEPTION WHEN others THEN
    IF SQLSTATE = expected THEN
        RETURN 'PASS  ' || label || '  [' || SQLSTATE || ']';
    END IF;
    RETURN 'FAIL  ' || label || '  (got ' || SQLSTATE || ': ' || SQLERRM || ')';
END $$;

-- Run a statement that MUST be accepted.
CREATE FUNCTION pg_temp.expect_ok(label text, stmt text) RETURNS text
LANGUAGE plpgsql AS $$
BEGIN
    EXECUTE stmt;
    RETURN 'PASS  ' || label;
EXCEPTION WHEN others THEN
    RETURN 'FAIL  ' || label || '  (' || SQLSTATE || ': ' || SQLERRM || ')';
END $$;

-- ---------------------------------------------------------------------
-- Fixtures (test-only data)
-- ---------------------------------------------------------------------
INSERT INTO hub.feature (code, description) VALUES
    ('DESK_ACCESS', 'desk'), ('ROOM_BOOKING', 'rooms'), ('MAIL_HANDLING', 'mail')
ON CONFLICT (code) DO NOTHING;   -- already there if the seed has run
INSERT INTO hub.plan (code, name, category) VALUES
    ('T_PHYS', 'Test physical', 'PHYSICAL'),
    ('T_VIRT', 'Test virtual',  'VIRTUAL');
INSERT INTO hub.plan_feature (plan_id, feature_id)
SELECT p.plan_id, f.feature_id FROM hub.plan p, hub.feature f
WHERE (p.code = 'T_PHYS' AND f.code IN ('DESK_ACCESS', 'ROOM_BOOKING'))
   OR (p.code = 'T_VIRT' AND f.code IN ('ROOM_BOOKING', 'MAIL_HANDLING'));
INSERT INTO hub.plan_price (plan_id, monthly_fee, included_room_hours, extra_room_hour_fee, valid_from)
SELECT plan_id, 300, CASE code WHEN 'T_PHYS' THEN 4 ELSE 0 END, 60, DATE '2025-01-01' FROM hub.plan WHERE code LIKE 'T\_%';
INSERT INTO hub.member (full_name, email) VALUES
    ('Ada Phys', 'ada@test.com'), ('Ben Virt', 'ben@test.com'), ('Cy Nobody', 'cy@test.com');
INSERT INTO hub.membership (member_id, plan_id, valid_from)
SELECT m.member_id, p.plan_id, DATE '2025-01-01'
FROM hub.member m JOIN hub.plan p ON (m.email, p.code) IN (('ada@test.com', 'T_PHYS'), ('ben@test.com', 'T_VIRT'));
INSERT INTO hub.resource (name, resource_type) VALUES ('T Room', 'ROOM'), ('T Room 2', 'ROOM'), ('T Desk', 'DESK');

-- Look up the ids used in the statements below
CREATE FUNCTION pg_temp.member_id_for(member_email text) RETURNS bigint
LANGUAGE sql AS $$ SELECT member_id FROM hub.member WHERE email = member_email $$;
CREATE FUNCTION pg_temp.resource_id_for(resource_name text) RETURNS bigint
LANGUAGE sql AS $$ SELECT resource_id FROM hub.resource WHERE name = resource_name $$;

-- ---------------------------------------------------------------------
-- Tests
-- ---------------------------------------------------------------------
SELECT result FROM (VALUES
 -- The rule: no double-booking
 (1,  pg_temp.expect_ok   ('booking 09-10 in a room',
        $q$INSERT INTO hub.booking (member_id, resource_id, period) VALUES (pg_temp.member_id_for('ada@test.com'), pg_temp.resource_id_for('T Room'), '[2025-02-03 09:00, 2025-02-03 10:00)')$q$)),
 (2,  pg_temp.expect_error('same room, same hour is refused (double-booking)',
        $q$INSERT INTO hub.booking (member_id, resource_id, period) VALUES (pg_temp.member_id_for('ben@test.com'), pg_temp.resource_id_for('T Room'), '[2025-02-03 09:00, 2025-02-03 10:00)')$q$, '23P01')),
 (3,  pg_temp.expect_error('booking starting before 09:00 is refused',
        $q$INSERT INTO hub.booking (member_id, resource_id, period) VALUES (pg_temp.member_id_for('ben@test.com'), pg_temp.resource_id_for('T Room'), '[2025-02-03 08:00, 2025-02-03 11:00)')$q$, '23514')),
 (4,  pg_temp.expect_error('3-hour booking overlapping a booked hour is refused',
        $q$INSERT INTO hub.booking (member_id, resource_id, period) VALUES (pg_temp.member_id_for('ben@test.com'), pg_temp.resource_id_for('T Room'), '[2025-02-03 09:00, 2025-02-03 12:00)')$q$, '23P01')),
 (5,  pg_temp.expect_ok   ('next hour 10-11 in the same room (touching, not overlapping)',
        $q$INSERT INTO hub.booking (member_id, resource_id, period) VALUES (pg_temp.member_id_for('ben@test.com'), pg_temp.resource_id_for('T Room'), '[2025-02-03 10:00, 2025-02-03 11:00)')$q$)),
 (6,  pg_temp.expect_ok   ('same hour in a different room',
        $q$INSERT INTO hub.booking (member_id, resource_id, period) VALUES (pg_temp.member_id_for('ben@test.com'), pg_temp.resource_id_for('T Room 2'), '[2025-02-03 09:00, 2025-02-03 10:00)')$q$)),
 (7,  pg_temp.expect_ok   ('desk booking',
        $q$INSERT INTO hub.booking (member_id, resource_id, period) VALUES (pg_temp.member_id_for('ada@test.com'), pg_temp.resource_id_for('T Desk'), '[2025-02-04 09:00, 2025-02-04 10:00)')$q$)),
 (8,  pg_temp.expect_error('desk double-booking is refused too',
        $q$INSERT INTO hub.booking (member_id, resource_id, period) VALUES (pg_temp.member_id_for('ada@test.com'), pg_temp.resource_id_for('T Desk'), '[2025-02-04 09:00, 2025-02-04 10:00)')$q$, '23P01')),
 (9,  pg_temp.expect_ok   ('a CANCELLED booking may sit on a taken slot (kept for history)',
        $q$INSERT INTO hub.booking (member_id, resource_id, period, status) VALUES (pg_temp.member_id_for('ben@test.com'), pg_temp.resource_id_for('T Room'), '[2025-02-03 09:00, 2025-02-03 10:00)', 'CANCELLED')$q$)),
 (10, pg_temp.expect_error('...but cannot be re-confirmed while the slot is taken',
        $q$UPDATE hub.booking SET status = 'CONFIRMED'
           WHERE member_id = pg_temp.member_id_for('ben@test.com') AND resource_id = pg_temp.resource_id_for('T Room')
             AND period = '[2025-02-03 09:00, 2025-02-03 10:00)' AND status = 'CANCELLED'$q$, '23P01')),
 -- Booking shape
 (11, pg_temp.expect_error('half-hour booking is refused',
        $q$INSERT INTO hub.booking (member_id, resource_id, period) VALUES (pg_temp.member_id_for('ada@test.com'), pg_temp.resource_id_for('T Room 2'), '[2025-02-05 09:00, 2025-02-05 09:30)')$q$, '23514')),
 (12, pg_temp.expect_error('Saturday booking is refused',
        $q$INSERT INTO hub.booking (member_id, resource_id, period) VALUES (pg_temp.member_id_for('ada@test.com'), pg_temp.resource_id_for('T Room 2'), '[2025-02-08 10:00, 2025-02-08 11:00)')$q$, '23514')),
 (13, pg_temp.expect_error('booking ending after 17:00 is refused',
        $q$INSERT INTO hub.booking (member_id, resource_id, period) VALUES (pg_temp.member_id_for('ada@test.com'), pg_temp.resource_id_for('T Room 2'), '[2025-02-05 16:00, 2025-02-05 18:00)')$q$, '23514')),
 -- Entitlement (virtual office)
 (14, pg_temp.expect_error('virtual-office member cannot book a desk',
        $q$INSERT INTO hub.booking (member_id, resource_id, period) VALUES (pg_temp.member_id_for('ben@test.com'), pg_temp.resource_id_for('T Desk'), '[2025-02-06 09:00, 2025-02-06 10:00)')$q$, '23514')),
 (15, pg_temp.expect_error('member with no membership cannot book',
        $q$INSERT INTO hub.booking (member_id, resource_id, period) VALUES (pg_temp.member_id_for('cy@test.com'), pg_temp.resource_id_for('T Room 2'), '[2025-02-06 09:00, 2025-02-06 10:00)')$q$, '23514')),
 -- Members
 (16, pg_temp.expect_error('same email in different case is refused',
        $q$INSERT INTO hub.member (full_name, email) VALUES ('Ada Again', 'ADA@test.com')$q$, '23505')),
 (17, pg_temp.expect_error('invoice_to_company without a company is refused',
        $q$INSERT INTO hub.member (full_name, email, invoice_to_company) VALUES ('Dee', 'dee@test.com', true)$q$, '23514')),
 (18, pg_temp.expect_error('deleting a member who has bookings is refused',
        $q$DELETE FROM hub.member WHERE email = 'ada@test.com'$q$, '23503')),
 -- History
 (19, pg_temp.expect_error('overlapping memberships for one member are refused',
        $q$INSERT INTO hub.membership (member_id, plan_id, valid_from) SELECT pg_temp.member_id_for('ada@test.com'), plan_id, DATE '2025-02-01' FROM hub.plan WHERE code = 'T_VIRT'$q$, '23P01')),
 (20, pg_temp.expect_error('two prices for one plan on the same day are refused',
        $q$INSERT INTO hub.plan_price (plan_id, monthly_fee, included_room_hours, extra_room_hour_fee, valid_from) SELECT plan_id, 999, 4, 60, DATE '2025-03-01' FROM hub.plan WHERE code = 'T_PHYS'$q$, '23P01')),
 (21, pg_temp.expect_error('deleting a plan that members hold is refused',
        $q$DELETE FROM hub.plan WHERE code = 'T_PHYS'$q$, '23503'))
) AS t(n, result)
ORDER BY n;

-- Invoices
SELECT pg_temp.expect_ok('valid invoice for January',
  $q$INSERT INTO hub.invoice (invoice_no, member_id, membership_id, plan_price_id, billing_month, issued_on, amount)
     SELECT 'T-1', ms.member_id, ms.membership_id, pp.plan_price_id, DATE '2025-01-01', DATE '2025-01-31', 300
     FROM hub.membership ms JOIN hub.plan_price pp USING (plan_id) WHERE ms.member_id = pg_temp.member_id_for('ada@test.com')$q$) AS result
UNION ALL
SELECT pg_temp.expect_error('second live invoice for the same member and month is refused',
  $q$INSERT INTO hub.invoice (invoice_no, member_id, membership_id, plan_price_id, billing_month, issued_on, amount)
     SELECT 'T-2', ms.member_id, ms.membership_id, pp.plan_price_id, DATE '2025-01-01', DATE '2025-01-31', 300
     FROM hub.membership ms JOIN hub.plan_price pp USING (plan_id) WHERE ms.member_id = pg_temp.member_id_for('ada@test.com')$q$, '23505')
UNION ALL
SELECT pg_temp.expect_error('invoice priced with another plan''s price is refused',
  $q$INSERT INTO hub.invoice (invoice_no, member_id, membership_id, plan_price_id, billing_month, issued_on, amount)
     SELECT 'T-3', ms.member_id, ms.membership_id, pp.plan_price_id, DATE '2025-02-01', DATE '2025-02-28', 300
     FROM hub.membership ms, hub.plan_price pp JOIN hub.plan p USING (plan_id)
     WHERE ms.member_id = pg_temp.member_id_for('ada@test.com') AND p.code = 'T_VIRT'$q$, '23514')
UNION ALL
SELECT pg_temp.expect_error('invoice using another member''s membership is refused',
  $q$INSERT INTO hub.invoice (invoice_no, member_id, membership_id, plan_price_id, billing_month, issued_on, amount)
     SELECT 'T-4', pg_temp.member_id_for('cy@test.com'), ms.membership_id, pp.plan_price_id, DATE '2025-02-01', DATE '2025-02-28', 300
     FROM hub.membership ms JOIN hub.plan_price pp USING (plan_id) WHERE ms.member_id = pg_temp.member_id_for('ada@test.com')$q$, '23503')
UNION ALL
SELECT pg_temp.expect_error('deleting a price an invoice used is refused',
  $q$DELETE FROM hub.plan_price WHERE plan_price_id = (SELECT plan_price_id FROM hub.invoice WHERE invoice_no = 'T-1')$q$, '23503')
UNION ALL
-- On the real data: the export's double-booking (Room A, 2025-02-20 11:00) can't be confirmed.
SELECT pg_temp.expect_error('seeded data: re-confirming Zainab''s cancelled half of the Room A double-booking is refused',
  $q$UPDATE hub.booking SET status = 'CONFIRMED'
     WHERE member_id = pg_temp.member_id_for('zainab@sahelfoods.com') AND resource_id = pg_temp.resource_id_for('Room A')
       AND period = '[2025-02-20 11:00, 2025-02-20 12:00)' AND status = 'CANCELLED'$q$, '23P01');

ROLLBACK;
