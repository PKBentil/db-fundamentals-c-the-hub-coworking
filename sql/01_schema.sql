-- =====================================================================
-- The Hub Coworking: physical schema (PostgreSQL 17), third normal form.
-- Implements the logical ERD in MODEL.md. Re-runnable: drops and rebuilds
-- the "hub" schema. Run with:
--   Get-Content sql\01_schema.sql | docker exec -i labdb psql -U postgres -d hub -v ON_ERROR_STOP=1
--
-- Conventions
--   * Surrogate keys: bigint identity. Natural keys get UNIQUE constraints.
--   * Date periods are [valid_from, valid_to): valid_to is EXCLUSIVE, NULL = still current.
--   * Booking times are local Accra time (GMT, no daylight saving), so plain
--     timestamp/tsrange is used; this also lets CHECK constraints use them.
--   * Money is Ghana cedis, numeric(10,2).
-- =====================================================================

-- btree_gist lets one exclusion constraint combine "same id" (=) with
-- "overlapping range" (&&). It is what makes double-booking impossible.
CREATE EXTENSION IF NOT EXISTS btree_gist;

DROP SCHEMA IF EXISTS hub CASCADE;
CREATE SCHEMA hub;
SET search_path = hub, public;

-- ---------------------------------------------------------------------
-- Staff: the people whose changes the audit trail records.
-- ---------------------------------------------------------------------
CREATE TABLE staff_user (
    staff_id   bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    username   text NOT NULL UNIQUE CHECK (username ~ '^[a-z][a-z0-9_.]*$'),
    full_name  text NOT NULL CHECK (btrim(full_name) <> ''),
    role       text NOT NULL CHECK (role IN ('MANAGER', 'RECEPTION', 'ADMIN'))
);

-- ---------------------------------------------------------------------
-- Companies and members
-- ---------------------------------------------------------------------
CREATE TABLE company (
    company_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name       text NOT NULL CHECK (btrim(name) <> '')
);
-- "Owusu & Co" and "owusu & co" are the same company.
CREATE UNIQUE INDEX uq_company_name ON company (lower(name));

CREATE TABLE member (
    member_id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    full_name          text NOT NULL CHECK (btrim(full_name) <> ''),
    email              text NOT NULL CHECK (email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
    -- Freelancers have no company (ambiguity #16). If a company record is
    -- removed its people stay members (SET NULL).
    company_id         bigint REFERENCES company (company_id) ON DELETE SET NULL,
    -- Pulled out of the free-form notes (ambiguity #17).
    invoice_to_company boolean NOT NULL DEFAULT false,
    joined_on          date NOT NULL DEFAULT current_date,
    -- You can only invoice a company if the member has one.
    CONSTRAINT ck_member_invoice_needs_company
        CHECK (NOT invoice_to_company OR company_id IS NOT NULL)
);
-- One person, one member, whatever case the email is typed in (finding 2, ambiguity #3).
CREATE UNIQUE INDEX uq_member_email ON member (lower(email));
CREATE INDEX ix_member_company ON member (company_id);

-- ---------------------------------------------------------------------
-- Plans, their price history and their features
-- ---------------------------------------------------------------------
CREATE TABLE plan (
    plan_id  bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    code     text NOT NULL UNIQUE CHECK (code ~ '^[A-Z][A-Z_]*$'),
    name     text NOT NULL CHECK (btrim(name) <> ''),
    -- PHYSICAL or VIRTUAL: the virtual office is a new row, not a new table (ambiguity #19).
    category text NOT NULL CHECK (category IN ('PHYSICAL', 'VIRTUAL'))
);

-- What a plan costs and how many room hours that buys, for a period.
-- A row is never edited: a change closes the current row and adds a new one,
-- so old invoices still point at the terms they were raised with (ambiguity #15, #23).
CREATE TABLE plan_price (
    plan_price_id       bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    plan_id             bigint NOT NULL REFERENCES plan (plan_id) ON DELETE RESTRICT,
    monthly_fee         numeric(10,2) NOT NULL CHECK (monthly_fee > 0),
    included_room_hours integer NOT NULL CHECK (included_room_hours >= 0),
    extra_room_hour_fee numeric(10,2) NOT NULL CHECK (extra_room_hour_fee >= 0),
    valid_from          date NOT NULL,
    valid_to            date,
    CONSTRAINT ck_plan_price_period CHECK (valid_to IS NULL OR valid_to > valid_from),
    -- A plan has at most one price on any day.
    CONSTRAINT ex_plan_price_no_overlap EXCLUDE USING gist (
        plan_id WITH =,
        daterange(valid_from, valid_to, '[)') WITH &&
    )
);

CREATE TABLE feature (
    feature_id  bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    code        text NOT NULL UNIQUE CHECK (code ~ '^[A-Z][A-Z_]*$'),
    description text NOT NULL
);

-- Which features each plan includes. The link row only describes the plan,
-- so it goes when either side goes (CASCADE).
CREATE TABLE plan_feature (
    plan_id    bigint NOT NULL REFERENCES plan (plan_id) ON DELETE CASCADE,
    feature_id bigint NOT NULL REFERENCES feature (feature_id) ON DELETE CASCADE,
    PRIMARY KEY (plan_id, feature_id)
);
CREATE INDEX ix_plan_feature_feature ON plan_feature (feature_id);

-- ---------------------------------------------------------------------
-- Membership: the plan history. One row per period a member is on a plan.
-- A plan change closes the old row and opens a new one; nothing is overwritten.
-- ---------------------------------------------------------------------
CREATE TABLE membership (
    membership_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    member_id     bigint NOT NULL REFERENCES member (member_id) ON DELETE RESTRICT,
    plan_id       bigint NOT NULL REFERENCES plan (plan_id) ON DELETE RESTRICT,
    valid_from    date NOT NULL,
    valid_to      date,
    CONSTRAINT ck_membership_period CHECK (valid_to IS NULL OR valid_to > valid_from),
    -- A member is on at most one plan on any day.
    CONSTRAINT ex_membership_no_overlap EXCLUDE USING gist (
        member_id WITH =,
        daterange(valid_from, valid_to, '[)') WITH &&
    ),
    -- Target for invoice's composite foreign key (membership must belong to the invoiced member).
    CONSTRAINT uq_membership_member UNIQUE (membership_id, member_id)
);
CREATE INDEX ix_membership_plan ON membership (plan_id);

-- ---------------------------------------------------------------------
-- Resources: the master list of rooms and desks (finding 7).
-- A closed room is deactivated, never deleted.
-- ---------------------------------------------------------------------
CREATE TABLE resource (
    resource_id   bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name          text NOT NULL UNIQUE CHECK (btrim(name) <> ''),
    resource_type text NOT NULL CHECK (resource_type IN ('ROOM', 'DESK')),
    capacity      integer CHECK (capacity > 0),
    is_active     boolean NOT NULL DEFAULT true
);

-- ---------------------------------------------------------------------
-- Bookings
-- ---------------------------------------------------------------------
CREATE TABLE booking (
    booking_id  bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    member_id   bigint NOT NULL REFERENCES member (member_id) ON DELETE RESTRICT,
    resource_id bigint NOT NULL REFERENCES resource (resource_id) ON DELETE RESTRICT,
    -- Half-open range [start, end): 09:00-10:00 and 10:00-11:00 touch but don't overlap.
    period      tsrange NOT NULL,
    status      text NOT NULL DEFAULT 'CONFIRMED' CHECK (status IN ('CONFIRMED', 'CANCELLED')),
    created_at  timestamptz NOT NULL DEFAULT now(),

    -- A real, finite, half-open period.
    CONSTRAINT ck_booking_period_shape CHECK (
        NOT isempty(period)
        AND NOT lower_inf(period) AND NOT upper_inf(period)
        AND lower_inc(period) AND NOT upper_inc(period)
    ),
    -- Whole hours only (BUSINESS_QUESTIONS.md).
    CONSTRAINT ck_booking_whole_hours CHECK (
        date_trunc('hour', lower(period)) = lower(period)
        AND date_trunc('hour', upper(period)) = upper(period)
    ),
    -- Inside opening hours on one day: 09:00 to 17:00 (ambiguity #11).
    CONSTRAINT ck_booking_opening_hours CHECK (
        lower(period) >= lower(period)::date + time '09:00'
        AND upper(period) <= lower(period)::date + time '17:00'
    ),
    -- Weekdays only (Mon=1 .. Fri=5). Opening on Saturdays means replacing this
    -- constraint: a schema change, chosen on purpose (MODEL.md 6.1).
    CONSTRAINT ck_booking_weekday CHECK (extract(isodow FROM lower(period)) BETWEEN 1 AND 5),

    -- THE RULE: a room or desk can never be booked twice for the same hour.
    -- Two confirmed bookings of the same resource whose periods overlap are
    -- refused by the database itself. Cancelled bookings don't hold the slot
    -- (ambiguity #12) but stay for history.
    CONSTRAINT ex_booking_no_double_booking EXCLUDE USING gist (
        resource_id WITH =,
        period      WITH &&
    ) WHERE (status = 'CONFIRMED')
);
CREATE INDEX ix_booking_member ON booking (member_id);

-- ---------------------------------------------------------------------
-- Invoices: tied to the exact membership (plan period) and price they were
-- raised under, so any invoice can be reconstructed (ambiguity #6).
-- ---------------------------------------------------------------------
CREATE TABLE invoice (
    invoice_id    bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    invoice_no    text NOT NULL UNIQUE,
    member_id     bigint NOT NULL REFERENCES member (member_id) ON DELETE RESTRICT,
    membership_id bigint NOT NULL,
    plan_price_id bigint NOT NULL REFERENCES plan_price (plan_price_id) ON DELETE RESTRICT,
    billing_month date NOT NULL CHECK (extract(day FROM billing_month) = 1),
    issued_on     date NOT NULL,
    amount        numeric(10,2) NOT NULL CHECK (amount > 0),
    status        text NOT NULL DEFAULT 'ISSUED' CHECK (status IN ('ISSUED', 'PAID', 'VOID')),
    CONSTRAINT ck_invoice_issued_after_month_start CHECK (issued_on >= billing_month),
    -- The membership must belong to the member being invoiced.
    CONSTRAINT fk_invoice_membership FOREIGN KEY (membership_id, member_id)
        REFERENCES membership (membership_id, member_id) ON DELETE RESTRICT
);
-- One live invoice per member per month; a voided invoice can be reissued (ambiguity #20).
CREATE UNIQUE INDEX uq_invoice_member_month ON invoice (member_id, billing_month)
    WHERE status <> 'VOID';
CREATE INDEX ix_invoice_membership ON invoice (membership_id);
CREATE INDEX ix_invoice_plan_price ON invoice (plan_price_id);

-- ---------------------------------------------------------------------
-- Free-form notes (placement argued in the design rationale).
-- ---------------------------------------------------------------------
CREATE TABLE member_note (
    note_id    bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    member_id  bigint NOT NULL REFERENCES member (member_id) ON DELETE CASCADE,
    body       text NOT NULL CHECK (btrim(body) <> ''),
    attributes jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(attributes) = 'object'),
    created_at timestamptz NOT NULL DEFAULT now(),
    created_by text NOT NULL DEFAULT current_user
);
CREATE INDEX ix_member_note_member ON member_note (member_id);

-- ---------------------------------------------------------------------
-- Audit log: filled by triggers (sql/03_audit.sql). No foreign keys on
-- purpose: the record of a change must survive whatever happens later
-- to the row or the staff account.
-- ---------------------------------------------------------------------
CREATE TABLE audit_log (
    audit_id   bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    table_name text NOT NULL,
    row_key    text NOT NULL,
    action     text NOT NULL CHECK (action IN ('INSERT', 'UPDATE', 'DELETE')),
    old_row    jsonb,
    new_row    jsonb,
    changed_by text NOT NULL,
    changed_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX ix_audit_log_row ON audit_log (table_name, row_key);

-- =====================================================================
-- Cross-table rules. A CHECK can only see its own row, so rules that need
-- another table are enforced by triggers. They still live in the database,
-- so no application can skip them.
-- =====================================================================

-- A confirmed booking needs a membership on that day whose plan allows the
-- resource type: DESK needs DESK_ACCESS, ROOM needs ROOM_BOOKING.
-- This is what stops a virtual-office member booking a desk.
CREATE FUNCTION trg_booking_entitlement() RETURNS trigger
LANGUAGE plpgsql SET search_path = hub, public AS $$
DECLARE
    v_type   text;
    v_needed text;
BEGIN
    IF NEW.status <> 'CONFIRMED' THEN
        RETURN NEW;
    END IF;

    SELECT resource_type INTO v_type FROM resource WHERE resource_id = NEW.resource_id;
    v_needed := CASE v_type WHEN 'DESK' THEN 'DESK_ACCESS' ELSE 'ROOM_BOOKING' END;

    IF NOT EXISTS (
        SELECT 1
        FROM membership ms
        JOIN plan_feature pf ON pf.plan_id = ms.plan_id
        JOIN feature f       ON f.feature_id = pf.feature_id
        WHERE ms.member_id = NEW.member_id
          AND daterange(ms.valid_from, ms.valid_to, '[)') @> lower(NEW.period)::date
          AND f.code = v_needed
    ) THEN
        RAISE EXCEPTION 'member % has no membership on % that includes %',
            NEW.member_id, lower(NEW.period)::date, v_needed
            USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER booking_entitlement
    BEFORE INSERT OR UPDATE OF member_id, resource_id, period, status ON booking
    FOR EACH ROW EXECUTE FUNCTION trg_booking_entitlement();

-- An invoice must be consistent with the history it points at: the membership
-- was active on the issue date, and the price belongs to that membership's
-- plan and was valid on the issue date. This is what makes an invoice
-- reconstructable and trustworthy in a dispute.
CREATE FUNCTION trg_invoice_consistency() RETURNS trigger
LANGUAGE plpgsql SET search_path = hub, public AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM membership ms
        JOIN plan_price pp ON pp.plan_id = ms.plan_id
        WHERE ms.membership_id = NEW.membership_id
          AND pp.plan_price_id = NEW.plan_price_id
          AND daterange(ms.valid_from, ms.valid_to, '[)') @> NEW.issued_on
          AND daterange(pp.valid_from, pp.valid_to, '[)') @> NEW.issued_on
    ) THEN
        RAISE EXCEPTION 'invoice %: membership % and price % do not match a plan held and priced on %',
            NEW.invoice_no, NEW.membership_id, NEW.plan_price_id, NEW.issued_on
            USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER invoice_consistency
    BEFORE INSERT OR UPDATE OF membership_id, plan_price_id, issued_on ON invoice
    FOR EACH ROW EXECUTE FUNCTION trg_invoice_consistency();
