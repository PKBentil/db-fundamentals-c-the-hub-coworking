-- =====================================================================
-- The Hub Coworking: seed data, migrated from the raw CSV exports.
--
-- Reads the as-is copies in schema "raw" (exploration/00_raw_load.sql)
-- and writes clean, normalized rows into schema "hub" (sql/01_schema.sql).
-- Every decision below is from the ambiguity log in MODEL.md (#n).
--
-- Run order:
--   Get-Content exploration\00_raw_load.sql | docker exec -i labdb psql -U postgres -d hub -v ON_ERROR_STOP=1
--   Get-Content sql\01_schema.sql           | docker exec -i labdb psql -U postgres -d hub -v ON_ERROR_STOP=1
--   Get-Content sql\02_seed.sql             | docker exec -i labdb psql -U postgres -d hub -v ON_ERROR_STOP=1
-- Re-runnable: it empties the hub tables first. All or nothing: one transaction.
-- =====================================================================
\set ON_ERROR_STOP 1
SET search_path = hub, public;
BEGIN;

TRUNCATE audit_log, member_note, invoice, booking, membership, plan_feature,
         plan_price, feature, plan, resource, member, company, staff_user
         RESTART IDENTITY CASCADE;

-- ---------------------------------------------------------------------
-- Staff. The change log only says "Manager"; that becomes a staff account (#13).
-- ---------------------------------------------------------------------
INSERT INTO staff_user (username, full_name, role) VALUES
    ('manager',   'The Hub Manager',          'MANAGER'),
    ('migration', 'Data migration from CSVs', 'ADMIN');

-- In the normal run order the audit triggers (sql/03_audit.sql) do not exist yet,
-- so imported rows get no audit entry (#24). If this file is run again after them,
-- the import is recorded under this account.
SET LOCAL app.staff = 'migration';

-- ---------------------------------------------------------------------
-- Features, plans, prices
-- ---------------------------------------------------------------------
INSERT INTO feature (code, description) VALUES
    ('DESK_ACCESS',      'Can book hot desks'),
    ('ROOM_BOOKING',     'Can book meeting rooms by the hour'),
    ('BUSINESS_ADDRESS', 'Use of The Hub as a registered business address'),
    ('MAIL_HANDLING',    'Mail received and held for the member');

-- The three plans in plans.csv are all physical memberships.
INSERT INTO plan (code, name, category)
SELECT upper(btrim(plan)), initcap(btrim(plan)), 'PHYSICAL'
FROM raw.plans;

-- Today's prices and included hours, still current. ASSUMPTION: they applied from
-- 2025-01-01, the start of the data; the export gives no date (#5).
INSERT INTO plan_price (plan_id, monthly_fee, included_room_hours, extra_room_hour_fee, valid_from)
SELECT p.plan_id, r.monthly_fee_ghs::numeric, r.included_room_hours::int,
       r.extra_room_hour_ghs::numeric, DATE '2025-01-01'
FROM raw.plans r
JOIN plan p ON p.code = upper(btrim(r.plan));

-- Every physical plan includes desks and rooms.
INSERT INTO plan_feature (plan_id, feature_id)
SELECT p.plan_id, f.feature_id
FROM plan p
CROSS JOIN feature f
WHERE p.category = 'PHYSICAL'
  AND f.code IN ('DESK_ACCESS', 'ROOM_BOOKING');

-- ---------------------------------------------------------------------
-- Companies. "Freelance" is not a company (#16).
-- ---------------------------------------------------------------------
INSERT INTO company (name)
SELECT DISTINCT btrim(company)
FROM raw.bookings
WHERE nullif(btrim(company), '') IS NOT NULL
  AND lower(btrim(company)) <> 'freelance';

-- ---------------------------------------------------------------------
-- Members: one per email, ignoring case (#3).
-- For each email, take the most complete booking row (one with a company
-- beats the uppercase LINDA@ row with none). Emails are stored lowercase.
-- ---------------------------------------------------------------------
INSERT INTO member (full_name, email, company_id, invoice_to_company, joined_on)
SELECT DISTINCT ON (lower(btrim(b.member_email)))
       btrim(b.member_name),
       lower(btrim(b.member_email)),
       c.company_id,
       -- The billing instruction found in the notes becomes a column (#17).
       coalesce(b.member_notes ILIKE 'invoice to the company%', false),
       DATE '2025-01-01'                                   -- ASSUMPTION: earliest data we hold (#5)
FROM raw.bookings b
LEFT JOIN company c ON lower(c.name) = lower(btrim(b.company))
ORDER BY lower(btrim(b.member_email)),
         (nullif(btrim(b.company), '') IS NULL),           -- rows with a company first
         b.booking_id::int;

-- Members who appear only on invoices (Efua): name taken from the email,
-- to be completed by staff (#4).
INSERT INTO member (full_name, email, joined_on)
SELECT DISTINCT initcap(split_part(lower(btrim(i.member_email)), '@', 1)),
       lower(btrim(i.member_email)),
       DATE '2025-01-01'
FROM raw.invoices i
WHERE NOT EXISTS (SELECT 1 FROM member m WHERE m.email = lower(btrim(i.member_email)));

-- ---------------------------------------------------------------------
-- Membership history (#5, #6).
-- ASSUMPTION: each member's first plan starts on 2025-01-01, the start of the
-- data. The real start dates are not in the export. Which plan that was:
--   * if the change log mentions them, it is the OLD plan of their earliest change;
--   * otherwise it is the plan whose fee their January invoice charged
--     (nobody else changed plan, so that is also their current plan).
-- Each logged change starts a new period; a period ends where the next begins.
-- ---------------------------------------------------------------------
WITH changes AS (
    SELECT lower(btrim(member_email)) AS email,
           upper(btrim(old_plan))     AS old_plan,
           upper(btrim(new_plan))     AS new_plan,
           changed_on::date           AS changed_on
    FROM raw.plan_changes
),
first_plan AS (
    SELECT m.email,
           coalesce(
               (SELECT c.old_plan FROM changes c WHERE c.email = m.email ORDER BY c.changed_on LIMIT 1),
               (SELECT upper(btrim(p.plan))
                FROM raw.invoices i JOIN raw.plans p ON p.monthly_fee_ghs = i.amount_ghs
                WHERE lower(btrim(i.member_email)) = m.email AND i.month = '2025-01')
           ) AS plan_code
    FROM member m
),
periods AS (
    SELECT email, plan_code, DATE '2025-01-01' AS valid_from FROM first_plan
    UNION ALL
    SELECT email, new_plan, changed_on FROM changes
)
INSERT INTO membership (member_id, plan_id, valid_from, valid_to)
SELECT m.member_id,
       p.plan_id,
       pr.valid_from,
       lead(pr.valid_from) OVER (PARTITION BY pr.email ORDER BY pr.valid_from)
FROM periods pr
JOIN member m ON m.email = pr.email
JOIN plan p   ON p.code  = pr.plan_code;

-- The change log also says who made each change and when. Keep that in the
-- audit trail (#13). The log has a date but no time, so midnight is stored.
INSERT INTO audit_log (table_name, row_key, action, new_row, changed_by, changed_at)
SELECT 'membership', ms.membership_id::text, 'INSERT', to_jsonb(ms),
       lower(btrim(c.changed_by)), c.changed_on::date
FROM raw.plan_changes c
JOIN member m      ON m.email = lower(btrim(c.member_email))
JOIN membership ms ON ms.member_id = m.member_id AND ms.valid_from = c.changed_on::date;

-- ---------------------------------------------------------------------
-- Resources: every room and desk that appears in the data (#9).
-- ---------------------------------------------------------------------
INSERT INTO resource (name, resource_type)
SELECT DISTINCT btrim(resource), upper(btrim(resource_type))
FROM raw.bookings;

-- ---------------------------------------------------------------------
-- Bookings. Original booking ids are kept so staff can match a disputed
-- booking to the old export ("booking 44"). Each export row is one hour.
-- Where a resource was booked twice for the same hour, the first entered
-- (lowest id) stays CONFIRMED and the others are loaded CANCELLED, so the
-- evidence is kept but the slot is held only once (#1). Loading both as
-- CONFIRMED is exactly what the schema refuses.
-- ---------------------------------------------------------------------
INSERT INTO booking (booking_id, member_id, resource_id, period, status)
OVERRIDING SYSTEM VALUE
SELECT b.booking_id::bigint,
       m.member_id,
       r.resource_id,
       tsrange(b.hour_starting::timestamp, b.hour_starting::timestamp + interval '1 hour', '[)'),
       CASE WHEN row_number() OVER (PARTITION BY r.resource_id, b.hour_starting::timestamp
                                    ORDER BY b.booking_id::int) = 1
            THEN 'CONFIRMED' ELSE 'CANCELLED' END
FROM raw.bookings b
JOIN member m   ON m.email = lower(btrim(b.member_email))
JOIN resource r ON r.name  = btrim(b.resource);

-- New bookings continue numbering after the imported ones.
SELECT setval(pg_get_serial_sequence('hub.booking', 'booking_id'), (SELECT max(booking_id) FROM booking));

-- ---------------------------------------------------------------------
-- Invoices (#6): raised on the last day of the billing month, under the
-- membership held that day and the price valid that day. The consistency
-- trigger re-checks this for every row.
-- ---------------------------------------------------------------------
INSERT INTO invoice (invoice_no, member_id, membership_id, plan_price_id,
                     billing_month, issued_on, amount, status)
SELECT i.invoice_no,
       m.member_id,
       ms.membership_id,
       pp.plan_price_id,
       d.billing_month,
       d.issued_on,
       i.amount_ghs::numeric,
       upper(btrim(i.status))
FROM raw.invoices i
JOIN member m ON m.email = lower(btrim(i.member_email))
CROSS JOIN LATERAL (
    SELECT (i.month || '-01')::date                                          AS billing_month,
           ((i.month || '-01')::date + interval '1 month' - interval '1 day')::date AS issued_on
) d
JOIN membership ms ON ms.member_id = m.member_id
                  AND daterange(ms.valid_from, ms.valid_to, '[)') @> d.issued_on
JOIN plan_price pp ON pp.plan_id = ms.plan_id
                  AND daterange(pp.valid_from, pp.valid_to, '[)') @> d.issued_on;

-- ---------------------------------------------------------------------
-- Notes: one per member, kept verbatim instead of repeated on every booking.
-- ---------------------------------------------------------------------
INSERT INTO member_note (member_id, body, attributes, created_by)
SELECT DISTINCT m.member_id,
       btrim(b.member_notes),
       '{"source": "bookings.csv export"}'::jsonb,
       'migration'
FROM raw.bookings b
JOIN member m ON m.email = lower(btrim(b.member_email))
WHERE nullif(btrim(b.member_notes), '') IS NOT NULL;

-- ---------------------------------------------------------------------
-- Reconciliation: stop the whole load if anything doesn't add up.
-- ---------------------------------------------------------------------
DO $$
DECLARE
    n bigint;
BEGIN
    -- Every raw row arrived.
    IF (SELECT count(*) FROM booking) <> (SELECT count(*) FROM raw.bookings) THEN
        RAISE EXCEPTION 'bookings: % loaded, % in export', (SELECT count(*) FROM booking), (SELECT count(*) FROM raw.bookings);
    END IF;
    IF (SELECT count(*) FROM invoice) <> (SELECT count(*) FROM raw.invoices) THEN
        RAISE EXCEPTION 'invoices: % loaded, % in export', (SELECT count(*) FROM invoice), (SELECT count(*) FROM raw.invoices);
    END IF;

    -- Every member holds exactly one plan today.
    SELECT count(*) INTO n FROM member m
    WHERE NOT EXISTS (SELECT 1 FROM membership ms WHERE ms.member_id = m.member_id AND ms.valid_to IS NULL);
    IF n > 0 THEN RAISE EXCEPTION '% member(s) without a current membership', n; END IF;

    -- Every invoice charged exactly the fee of the plan it was raised under.
    SELECT count(*) INTO n FROM invoice i JOIN plan_price pp USING (plan_price_id)
    WHERE i.amount <> pp.monthly_fee;
    IF n > 0 THEN RAISE EXCEPTION '% invoice(s) do not match the fee of the plan held', n; END IF;

    -- Today's plan agrees with the plan the export showed on bookings.
    SELECT count(*) INTO n
    FROM raw.bookings b
    JOIN member m      ON m.email = lower(btrim(b.member_email))
    JOIN membership ms ON ms.member_id = m.member_id AND ms.valid_to IS NULL
    JOIN plan p        ON p.plan_id = ms.plan_id
    WHERE p.code <> upper(btrim(b.current_plan));
    IF n > 0 THEN RAISE EXCEPTION '% booking row(s) disagree with the member''s current plan', n; END IF;
END $$;

COMMIT;

-- Summary
SELECT 'staff_user' AS table_name, count(*) AS rows FROM staff_user
UNION ALL SELECT 'company',      count(*) FROM company
UNION ALL SELECT 'member',       count(*) FROM member
UNION ALL SELECT 'plan',         count(*) FROM plan
UNION ALL SELECT 'plan_price',   count(*) FROM plan_price
UNION ALL SELECT 'feature',      count(*) FROM feature
UNION ALL SELECT 'plan_feature', count(*) FROM plan_feature
UNION ALL SELECT 'membership',   count(*) FROM membership
UNION ALL SELECT 'resource',     count(*) FROM resource
UNION ALL SELECT 'booking',      count(*) FROM booking
UNION ALL SELECT 'invoice',      count(*) FROM invoice
UNION ALL SELECT 'member_note',  count(*) FROM member_note;
