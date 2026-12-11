-- =====================================================================
-- The Hub Coworking: history and audit.
--   1. Audit trail: who changed a booking, price, membership or invoice, and when.
--   2. Protected history: prices and plan periods cannot be rewritten.
--   3. A readable view of changes for staff handling a dispute.
--
-- Run after sql/01_schema.sql and sql/02_seed.sql. Re-runnable.
-- Auditing starts here: rows the seed loaded have no entry (MODEL.md #24).
--   Get-Content sql\03_audit.sql | docker exec -i labdb psql -U postgres -d hub -v ON_ERROR_STOP=1 -q
--
-- The application says who is acting at the start of each transaction:
--   SET LOCAL app.staff = 'manager';                    (psql)
--   SELECT set_config('app.staff', ?, true);            (JDBC, parameterized)
-- =====================================================================
\set ON_ERROR_STOP 1
SET search_path = hub, public;
BEGIN;

-- ---------------------------------------------------------------------
-- 1. Audit trail
-- One function serves every audited table. The trigger passes the name of
-- the table's primary key column as its argument.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION trg_audit() RETURNS trigger
LANGUAGE plpgsql SET search_path = hub, public AS $$
DECLARE
    v_old  jsonb;
    v_new  jsonb;
    v_user text := nullif(current_setting('app.staff', true), '');
BEGIN
    IF TG_OP <> 'INSERT' THEN v_old := to_jsonb(OLD); END IF;
    IF TG_OP <> 'DELETE' THEN v_new := to_jsonb(NEW); END IF;

    -- An UPDATE that changes nothing is not a change.
    IF v_old = v_new THEN RETURN NULL; END IF;

    IF v_user IS NULL THEN
        -- Nobody was named: record the database login, marked so it is never
        -- mistaken for a member of staff.
        v_user := 'db:' || session_user;
    ELSIF NOT EXISTS (SELECT 1 FROM staff_user WHERE username = v_user) THEN
        RAISE EXCEPTION 'app.staff "%" is not a known staff user', v_user
            USING ERRCODE = 'check_violation';
    END IF;

    INSERT INTO audit_log (table_name, row_key, action, old_row, new_row, changed_by)
    VALUES (TG_TABLE_NAME, coalesce(v_new, v_old) ->> TG_ARGV[0], TG_OP, v_old, v_new, v_user);
    RETURN NULL;   -- ignored for AFTER triggers
END $$;

-- The brief names bookings and prices; memberships and invoices are what a
-- dispute has to reconstruct (ambiguity #14).
CREATE OR REPLACE TRIGGER audit_booking    AFTER INSERT OR UPDATE OR DELETE ON booking
    FOR EACH ROW EXECUTE FUNCTION trg_audit('booking_id');
CREATE OR REPLACE TRIGGER audit_plan_price AFTER INSERT OR UPDATE OR DELETE ON plan_price
    FOR EACH ROW EXECUTE FUNCTION trg_audit('plan_price_id');
CREATE OR REPLACE TRIGGER audit_membership AFTER INSERT OR UPDATE OR DELETE ON membership
    FOR EACH ROW EXECUTE FUNCTION trg_audit('membership_id');
CREATE OR REPLACE TRIGGER audit_invoice    AFTER INSERT OR UPDATE OR DELETE ON invoice
    FOR EACH ROW EXECUTE FUNCTION trg_audit('invoice_id');

-- Audit entries can be added but not edited or deleted. (A database owner
-- could still disable this; in production the application would connect as
-- a role that does not own the tables.)
CREATE OR REPLACE FUNCTION trg_audit_log_append_only() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    RAISE EXCEPTION 'audit_log is append-only: % refused', TG_OP
        USING ERRCODE = 'insufficient_privilege';
END $$;

CREATE OR REPLACE TRIGGER audit_log_append_only BEFORE UPDATE OR DELETE ON audit_log
    FOR EACH ROW EXECUTE FUNCTION trg_audit_log_append_only();

-- ---------------------------------------------------------------------
-- 2. Protected history
-- An audit entry says a price was changed; it does not stop the change from
-- altering what an old invoice appears to have been charged at. So once a
-- price or plan period exists, only its end date may change, and it may not
-- be ended on or before the date of an invoice raised under it.
-- To change a price or plan: end the current row, then insert a new one.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION trg_protect_history() RETURNS trigger
LANGUAGE plpgsql SET search_path = hub, public AS $$
DECLARE
    v_last_invoice date;
BEGIN
    IF to_jsonb(OLD) - 'valid_to' <> to_jsonb(NEW) - 'valid_to' THEN
        RAISE EXCEPTION '% rows are history: end this one (valid_to) and insert a new one', TG_TABLE_NAME
            USING ERRCODE = 'check_violation';
    END IF;

    IF TG_TABLE_NAME = 'plan_price' THEN
        SELECT max(issued_on) INTO v_last_invoice FROM invoice WHERE plan_price_id = OLD.plan_price_id;
    ELSE
        SELECT max(issued_on) INTO v_last_invoice FROM invoice WHERE membership_id = OLD.membership_id;
    END IF;

    IF NEW.valid_to <= v_last_invoice THEN
        RAISE EXCEPTION '% cannot end on %: an invoice was raised under it on %',
            TG_TABLE_NAME, NEW.valid_to, v_last_invoice
            USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
END $$;

CREATE OR REPLACE TRIGGER protect_plan_price BEFORE UPDATE ON plan_price
    FOR EACH ROW EXECUTE FUNCTION trg_protect_history();
CREATE OR REPLACE TRIGGER protect_membership BEFORE UPDATE ON membership
    FOR EACH ROW EXECUTE FUNCTION trg_protect_history();

-- ---------------------------------------------------------------------
-- 3. Readable history: one line per field that changed in an UPDATE.
--   SELECT * FROM hub.v_audit_change WHERE table_name = 'booking' AND row_key = '44';
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW v_audit_change AS
SELECT a.audit_id,
       a.table_name,
       a.row_key,
       a.changed_at,
       a.changed_by,
       n.key               AS field,
       a.old_row ->> n.key AS old_value,
       n.value             AS new_value
FROM audit_log a
CROSS JOIN LATERAL jsonb_each_text(a.new_row) AS n(key, value)
WHERE a.action = 'UPDATE'
  AND a.old_row ->> n.key IS DISTINCT FROM n.value;

COMMIT;
