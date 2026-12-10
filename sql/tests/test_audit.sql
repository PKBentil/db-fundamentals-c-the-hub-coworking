-- =====================================================================
-- Proves changes are recorded (who, when, old and new values) and that
-- price and plan history cannot be rewritten. Run after 01, 02 and 03.
-- ROLLS BACK at the end. Every result line should start with PASS.
--   Get-Content sql\tests\test_audit.sql | docker exec -i labdb psql -U postgres -d hub -q -t
-- =====================================================================
\set ON_ERROR_STOP 1
-- search_path is deliberately NOT set: the triggers must work for any client.
BEGIN;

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

CREATE FUNCTION pg_temp.check_true(label text, ok boolean) RETURNS text
LANGUAGE sql AS $$ SELECT CASE WHEN ok THEN 'PASS  ' ELSE 'FAIL  ' END || label $$;

SELECT pg_temp.check_true('the two plan changes in the old log are attributed to "manager"',
    (SELECT count(*) = 2 FROM hub.audit_log
     WHERE table_name = 'membership' AND changed_by = 'manager'
       AND changed_at::date IN (DATE '2025-01-15', DATE '2025-02-01')));

-- Who changed a booking, and when
SET LOCAL app.staff = 'manager';
UPDATE hub.booking SET status = 'CANCELLED' WHERE booking_id = 44;
SELECT pg_temp.check_true('cancelling booking 44 records who, when, old and new status',
    (SELECT count(*) = 1 FROM hub.v_audit_change
     WHERE table_name = 'booking' AND row_key = '44' AND field = 'status'
       AND old_value = 'CONFIRMED' AND new_value = 'CANCELLED'
       AND changed_by = 'manager' AND changed_at = now()));

UPDATE hub.booking SET status = 'CANCELLED' WHERE booking_id = 44;
SELECT pg_temp.check_true('an update that changes nothing adds no entry',
    (SELECT count(*) = 1 FROM hub.audit_log
     WHERE table_name = 'booking' AND row_key = '44' AND action = 'UPDATE'));

DELETE FROM hub.booking WHERE booking_id = 43;
SELECT pg_temp.check_true('a deleted booking can still be reconstructed',
    (SELECT old_row ->> 'period' LIKE '%2025-02-05 10:00:00%' FROM hub.audit_log
     WHERE table_name = 'booking' AND row_key = '43' AND action = 'DELETE'));

-- A price change done properly: end the old price, add the new one
UPDATE hub.plan_price SET valid_to = DATE '2025-04-01'
 WHERE plan_id = (SELECT plan_id FROM hub.plan WHERE code = 'STUDIO');
INSERT INTO hub.plan_price (plan_id, monthly_fee, extra_room_hour_fee, valid_from)
SELECT plan_id, 2200, 40, DATE '2025-04-01' FROM hub.plan WHERE code = 'STUDIO';
SELECT pg_temp.check_true('a price change is recorded (old price ended, new price added)',
    (SELECT count(*) = 2 FROM hub.audit_log
     WHERE table_name = 'plan_price' AND changed_by = 'manager' AND changed_at = now()));
SELECT pg_temp.check_true('old invoices keep the old price after the change',
    (SELECT bool_and(pp.monthly_fee = 2000) FROM hub.invoice i
     JOIN hub.plan_price pp USING (plan_price_id) WHERE i.amount = 2000));

-- Attribution
SELECT pg_temp.expect_error('a change under an unknown staff name is refused',
    $q$SELECT set_config('app.staff', 'nobody', true); UPDATE hub.booking SET status = 'CANCELLED' WHERE booking_id = 1$q$, '23514');
SET LOCAL app.staff = '';
UPDATE hub.booking SET status = 'CANCELLED' WHERE booking_id = 2;
SELECT pg_temp.check_true('with nobody named, the database login is recorded',
    (SELECT changed_by = 'db:' || session_user FROM hub.audit_log
     WHERE table_name = 'booking' AND row_key = '2' AND action = 'UPDATE'));

-- History cannot be rewritten
SELECT pg_temp.expect_error('editing a fee in place is refused',
    $q$UPDATE hub.plan_price SET monthly_fee = 1 WHERE monthly_fee = 900$q$, '23514');
SELECT pg_temp.expect_error('moving an existing membership to another plan is refused',
    $q$UPDATE hub.membership SET plan_id = (SELECT plan_id FROM hub.plan WHERE code = 'FLEX') WHERE plan_id = (SELECT plan_id FROM hub.plan WHERE code = 'STUDIO')$q$, '23514');
SELECT pg_temp.expect_error('ending a membership before an invoice raised under it is refused',
    $q$UPDATE hub.membership SET valid_to = DATE '2025-01-10' WHERE valid_to = DATE '2025-02-01'$q$, '23514');
SELECT pg_temp.expect_error('editing the audit log is refused',
    $q$UPDATE hub.audit_log SET changed_by = 'someone else'$q$, '42501');
SELECT pg_temp.expect_error('deleting from the audit log is refused',
    $q$DELETE FROM hub.audit_log$q$, '42501');

ROLLBACK;
