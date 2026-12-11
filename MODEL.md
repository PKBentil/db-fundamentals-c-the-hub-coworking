# The Hub Coworking: Data Model

This document holds the data model for The Hub Coworking: what the business needs, the conceptual
and logical ERDs, and the ambiguity log. It was written **before** any schema, after loading the
CSV exports as-is and querying them (see `exploration/`). The design rationale (section 6) and the
improvement (section 7) were added once the schema, queries and Java layer were built. Section 8 lists
what changed after the model review.

---

## 1. What the business needs from the data

| Need (from the brief and the data) | Stated or implied? | Where the model meets it |
|---|---|---|
| A room or desk can never be booked twice for the same hour | Stated | `booking` holds a time range per resource; the schema rejects overlapping ranges for the same resource |
| How well each room is used, including rooms nobody booked | Stated | `resource` is a master list independent of bookings |
| Revenue per member | Stated | `invoice` belongs to a member and a billing month |
| Members barely using what they pay for, including members who never book | Stated | `member` exists independently of bookings; `plan_price` holds the room hours a plan includes |
| Reconstruct any invoice, including the plan held when it was raised | Stated | `invoice` points to the exact `membership` (plan period) and `plan_price` it was raised under |
| Which plan a member was on, on any date | Stated | `membership` keeps one row per period on a plan; nothing is overwritten |
| Who changed a booking or a price, and when | Stated | `audit_log` records every change to bookings, prices, memberships and invoices, with the staff user and time |
| Prices and included hours change over time without rewriting old invoices | Implied | `plan_price` is a dated history; new terms are a new row |
| One person is one member, whatever case their email is typed in | Implied (data) | Surrogate `member_id`; email unique case-insensitively |
| Virtual-office plans with no desk | Coming change | Plans have a category and a set of features; adding one is data, not a schema change |
| Free-form notes about members and companies | Stated, placement open | `member_note` entity; where it should live is argued in the design rationale |

## 2. What the raw data showed

Full findings and queries are in `exploration/FINDING.md` and `exploration/01_explore.sql`. In short:

1. Room A is double-booked at 2025-02-20 11:00 (bookings 44 and 45).
2. Linda appears as `linda@owusuco.com` and `LINDA@owusuco.com`, one row with no company.
3. Member details are copied onto every booking row (up to 11 copies).
4. `current_plan` is always today's plan, so plan history is lost; the only history is a two-row hand-typed log.
5. Efua is invoiced every month but has no bookings and no known name or company.
6. Invoices don't say which plan they were raised under; it can only be guessed from the amount.
7. There is no master list of rooms and desks.
8. "Freelance" is stored as a company name.
9. Notes mix real data (a billing instruction) with free text (preferences).

---

## 3. Conceptual ERD

Entities and how they relate, without attributes.

```mermaid
erDiagram
    COMPANY       |o--o{ MEMBER        : "employs"
    MEMBER        ||--o{ MEMBERSHIP    : "holds over time"
    PLAN          ||--o{ MEMBERSHIP    : "is held as"
    PLAN          ||--|{ PLAN_PRICE    : "is priced by (over time)"
    PLAN          }o--o{ FEATURE       : "includes"
    MEMBER        ||--o{ BOOKING       : "makes"
    RESOURCE      ||--o{ BOOKING       : "is reserved by"
    MEMBERSHIP    ||--o{ INVOICE       : "is billed by"
    PLAN_PRICE    ||--o{ INVOICE       : "sets the fee of"
    MEMBER        ||--o{ MEMBER_NOTE   : "is described by"
    STAFF_USER    ||--o{ AUDIT_LOG     : "is recorded making"
```

| Entity | What it is |
|---|---|
| Company | An organisation members belong to. Optional: freelancers have none. |
| Member | A person who holds a membership and books space. |
| Plan | A membership product (FLEX, RESIDENT, STUDIO, and later VIRTUAL OFFICE). |
| Plan price | What a plan costs, and how many room hours it includes, during a period. Terms change; old ones are kept. |
| Feature | Something a plan includes: desk access, room booking, business address, mail handling. |
| Membership | A member being on a plan from one date to another. This is the plan history. |
| Resource | A bookable room or desk. |
| Booking | A member reserving a resource for a whole-hour time range. |
| Invoice | A monthly bill, tied to the membership and price it was raised under. |
| Member note | Free-form information about a member or their company. |
| Staff user | A person working at The Hub who makes changes. |
| Audit log | A permanent record of each change: what, old and new values, who, when. |

---

## 4. Logical ERD

Tables, attributes, keys and the relationships between them. Types are logical; the physical schema
picks exact PostgreSQL types (for example `numeric(10,2)` for money, `tsrange` for booking periods).

```mermaid
erDiagram
    COMPANY {
        bigint company_id PK
        text   name UK
    }
    MEMBER {
        bigint  member_id PK
        text    full_name
        text    email UK "unique, case-insensitive"
        bigint  company_id FK "nullable: freelancers"
        boolean invoice_to_company
        date    joined_on
    }
    PLAN {
        bigint  plan_id PK
        text    code UK "FLEX, RESIDENT, STUDIO, VIRTUAL"
        text    name
        text    category "PHYSICAL or VIRTUAL"
    }
    PLAN_PRICE {
        bigint  plan_price_id PK
        bigint  plan_id FK
        numeric monthly_fee "> 0"
        int     included_room_hours ">= 0"
        numeric extra_room_hour_fee ">= 0"
        date    valid_from
        date    valid_to "null = current; no overlaps per plan"
    }
    FEATURE {
        bigint feature_id PK
        text   code UK "DESK_ACCESS, ROOM_BOOKING, BUSINESS_ADDRESS, MAIL_HANDLING"
        text   description
    }
    PLAN_FEATURE {
        bigint plan_id PK, FK
        bigint feature_id PK, FK
    }
    MEMBERSHIP {
        bigint membership_id PK
        bigint member_id FK
        bigint plan_id FK
        date   valid_from
        date   valid_to "null = current; no overlaps per member"
    }
    RESOURCE {
        bigint  resource_id PK
        text    name UK
        text    resource_type "ROOM or DESK"
        int     capacity "nullable"
        boolean is_active
    }
    BOOKING {
        bigint    booking_id PK
        bigint    member_id FK
        bigint    resource_id FK
        tsrange   period "whole hours, weekdays 09-17; no overlaps per resource unless cancelled"
        text      status "CONFIRMED or CANCELLED"
        timestamp created_at
    }
    INVOICE {
        bigint  invoice_id PK
        text    invoice_no UK
        bigint  member_id FK "with membership_id: composite FK to membership"
        bigint  membership_id FK "plan held when raised"
        bigint  plan_price_id FK "price applied"
        date    billing_month "first day of month; unique per member"
        date    issued_on
        numeric amount "> 0"
        text    status "ISSUED, PAID or VOID"
    }
    MEMBER_NOTE {
        bigint    note_id PK
        bigint    member_id FK
        text      body
        jsonb     attributes "optional structured extras"
        timestamp created_at
        text      created_by
    }
    STAFF_USER {
        bigint staff_id PK
        text   username UK
        text   full_name
        text   role
    }
    AUDIT_LOG {
        bigint    audit_id PK
        text      table_name
        text      row_key
        text      action "INSERT, UPDATE or DELETE"
        jsonb     old_row
        jsonb     new_row
        text      changed_by "staff username"
        timestamp changed_at
    }

    COMPANY    |o--o{ MEMBER       : "company_id"
    MEMBER     ||--o{ MEMBERSHIP   : "member_id"
    PLAN       ||--o{ MEMBERSHIP   : "plan_id"
    PLAN       ||--|{ PLAN_PRICE   : "plan_id"
    PLAN       ||--o{ PLAN_FEATURE : "plan_id"
    FEATURE    ||--o{ PLAN_FEATURE : "feature_id"
    MEMBER     ||--o{ BOOKING      : "member_id"
    RESOURCE   ||--o{ BOOKING      : "resource_id"
    MEMBER     ||--o{ INVOICE      : "member_id"
    MEMBERSHIP ||--o{ INVOICE      : "membership_id"
    PLAN_PRICE ||--o{ INVOICE      : "plan_price_id"
    MEMBER     ||--o{ MEMBER_NOTE  : "member_id"
    STAFF_USER ||--o{ AUDIT_LOG    : "changed_by (no FK)"
```

### Rules the schema enforces

| Rule | How |
|---|---|
| A resource can't be booked twice for overlapping hours | Exclusion constraint on `booking (resource_id, period)` ignoring cancelled bookings |
| Bookings are whole hours, on weekdays, between 09:00 and 17:00 | `CHECK` constraints on `period` |
| A member is on at most one plan at any moment | Exclusion constraint on `membership (member_id, valid_from..valid_to)` |
| A plan has at most one price at any moment | Exclusion constraint on `plan_price (plan_id, valid_from..valid_to)` |
| One email is one member, whatever the case | Unique index on `lower(email)` |
| An invoice's membership belongs to the invoiced member | Composite FK `invoice (membership_id, member_id)` → `membership (membership_id, member_id)` |
| One invoice per member per month, not counting voided ones | Partial unique index on `invoice (member_id, billing_month)` |
| Money is positive; statuses and types come from a fixed list | `CHECK` constraints |
| A booking needs a membership that day whose plan includes that type of resource | Trigger on `booking` |
| An invoice's plan and price are the ones that applied on its issue date | Trigger on `invoice` |
| Past prices and plan periods can't be rewritten, only ended, and not before an invoice raised under them | Trigger on `plan_price` and `membership` |
| Every change to a booking, price, membership or invoice records who and when; entries can't be edited or deleted | Audit triggers, append-only `audit_log` |

### Referential actions (each is a business decision)

| Relationship | On delete of parent | Business reason |
|---|---|---|
| member → booking, membership, invoice | `RESTRICT` | Financial and usage history must survive; a member who leaves keeps their records (their last membership is closed, not deleted) |
| plan → membership, plan_price | `RESTRICT` | A plan that was ever sold explains past invoices; retire it, don't delete it |
| resource → booking | `RESTRICT` | Past bookings must stay explainable; a closed room is marked `is_active = false` |
| membership, plan_price → invoice | `RESTRICT` | An invoice must always be reconstructable |
| company → member | `SET NULL` | If a company record is removed, its people remain members |
| member → member_note | `CASCADE` | Notes have no meaning without the member; they are not financial records |
| plan / feature → plan_feature | `CASCADE` | The link row only describes the plan |
| All `ON UPDATE` | `NO ACTION` | Surrogate keys never change |

---

## 5. Ambiguity log

| # | What the brief or data left unclear | Decision | Why |
|---|---|---|---|
| 1 | Room A is double-booked at 2025-02-20 11:00 (booking 44 Nii, 45 Zainab). Which one stands? | Keep 44 as CONFIRMED; load 45 as CANCELLED. | 44 has the lower id, so it was entered first: first come, first served. Loading 45 as cancelled keeps the evidence for the dispute instead of deleting it, and cancelled bookings don't block the slot. |
| 2 | Does the no-double-booking rule cover desks too? | Yes: rooms and desks. | `BUSINESS_QUESTIONS.md` says "a room or desk can never be booked twice". |
| 3 | Is `LINDA@owusuco.com` a different member from `linda@owusuco.com`? | Same member. Email is stored once and unique case-insensitively. | Email addresses are case-insensitive in practice; same name and plan; the uppercase row is a data-entry slip. |
| 4 | Efua appears only on invoices: no name, no company. | Load Efua as a member under that name (taken from the email address) and no company, to be completed by staff. | Efua is a paying member and must appear in usage and revenue answers. Inventing a surname would be worse than an incomplete record. |
| 5 | Which plan was each member on before the change log starts, and since when? | **Assumption, not a fact from the data:** every membership history starts 2025-01-01. For a member in the change log, the first plan is the `old_plan` of their earliest change; for everyone else it is the plan their January invoice fee matches. *(Revised while writing the seed: the first draft used the January invoice for everyone, which is wrong for Bright, whose January invoice was raised after the change.)* | The earliest data is January 2025. The change log is the only record of earlier plans; for members who never changed, their January invoice and their current plan agree, which the seed script checks. The real start dates are not in the export, so 2025-01-01 only means "no later than this". The same assumption sets `member.joined_on` and the start of each plan's price. If The Hub finds an earlier date, staff add an earlier `membership` row ending on 2025-01-01; nothing is rewritten. |
| 6 | When is an invoice "raised", and which plan does it use? | An invoice is raised on the last day of its billing month and charges the full fee of the plan held on that day. No pro-rating. | This is the only rule consistent with the data: Bright moved to STUDIO on 15 Jan and was charged 2000 for January; Zainab moved to FLEX on 1 Feb and was charged 900 (RESIDENT) for January. |
| 7 | How do bookings longer than an hour work? | A booking is a time range of whole hours. The sample data is all one-hour bookings. | A range lets the database detect overlaps of any length, not only identical start times. |
| 8 | Do desk hours count towards "included room hours"? | No: only ROOM bookings count. | The plan column is named `included_room_hours` and the extra charge is per room hour. Desk use is part of the membership. |
| 9 | Which rooms and desks exist? Do any exist that were never booked? | Room A, Room B, Desk 1, Desk 2, Desk 3. Capacity unknown (nullable). | Only these appear in any data; inventing rooms would distort utilisation. New ones are added as rows. |
| 10 | When is a room "available"? | Weekdays 09:00 to 17:00, ignoring public holidays. February 2025 = 20 weekdays x 8 h = 160 h per room. | Stated in `BUSINESS_QUESTIONS.md`. No public holidays in Ghana fall in February 2025. |
| 11 | Can bookings fall outside opening hours? | No; the schema rejects them. | All existing data respects opening hours, and utilisation is measured against those hours. Opening on a Saturday would be a schema change: see 6.1. |
| 12 | Do cancelled bookings free the slot? | Yes. They stay in the table with status CANCELLED. | Disputes need the history; the slot must still be bookable by someone else. |
| 13 | Who is "Manager" in the change log, and who counts as "who changed it"? | Changes are recorded against a named staff user. The two historic changes are attributed to a staff user `manager`. | The brief asks for who and when. A role name is not a person, but it is all the old data has. |
| 14 | Which changes need an audit trail? | Bookings, plan prices, memberships and invoices. | The brief names bookings and prices; memberships and invoices are what a dispute reconstructs. |
| 15 | When a plan price changes, do existing members keep the old price? | No grandfathering: a new price applies to every member on that plan from its `valid_from`. Old invoices keep the price they used. | Simplest rule consistent with the data (one price per plan). If The Hub wants grandfathering later, membership can carry its own price reference. |
| 16 | Is "Freelance" a company? | No. Freelancers have no company (`company_id` is null). | Treating "Freelance" as one company would group unrelated people as colleagues. |
| 17 | Notes contain a billing instruction ("Invoice to the company, attention accounts"). | Pull it into `member.invoice_to_company`. Other notes stay as free text. | Anything the business acts on systematically belongs in a column; preferences don't. |
| 18 | Do the free-form notes belong in this database or a document store? | Modelled as `member_note` (with an optional `jsonb` field) for now. Final call in the design rationale. | The brief asks for a reasoned recommendation; the model keeps either option open. |
| 19 | How does the virtual-office membership fit? | A plan with category VIRTUAL, 0 included room hours, and the features BUSINESS_ADDRESS, MAIL_HANDLING and ROOM_BOOKING but not DESK_ACCESS. It can book rooms at the extra-hour rate. | The change becomes new rows in `plan`, `plan_price` and `plan_feature`, with no schema rebuild. |
| 20 | What are the invoice statuses? | ISSUED, PAID, VOID. Wrong invoices are voided and reissued, never edited or deleted. | Data has ISSUED and PAID; VOID keeps the audit trail intact. |
| 21 | Currency. | All amounts are Ghana cedis (GHS), stored with 2 decimal places. | The export uses `amount_ghs` throughout. |
| 22 | "Today" and "last month". | Today is 2025-02-28; last month is February 2025. | Stated in `BUSINESS_QUESTIONS.md`. |
| 23 | Can the room hours a plan includes change over time? | Yes. `included_room_hours` sits in `plan_price`, next to the fee, with the same dates. *(Revised after the model review: it was first a column on `plan`, with no dates.)* | With no dates, changing 4 hours to 2 today would also change what February's bill should have been. |
| 24 | Do the imported rows have audit entries? | No. The seed runs before the audit triggers exist, so the log starts after the import. The exception is the two plan changes in the old log, which the seed writes in by hand under `manager` with their original dates. | The old system didn't record who made each booking or when, so an entry per row would only say "the import did this". A row with no `INSERT` entry came from the CSV exports, which stay in `data/`. |

---

## 6. Design rationale

### 6.1 Key modelling choices

**The database prevents double-booking, not the application.** An exclusion constraint on `booking`
refuses two confirmed bookings of the same room or desk whose times overlap. Checking first in Java
is not enough: two people can both be told "it's free" and then both save. The constraint holds
however the data arrives, whether through Java, a script or a person typing SQL.

**A booking is a time range, not a start hour.** A unique rule on "room + start hour" would have
fitted the one-hour export, but it would miss a 09:00–11:00 booking clashing with a 10:00 one.
Ranges include the start and exclude the end, so 09:00–10:00 and 10:00–11:00 can sit side by side.

**Rooms and desks are one table.** `resource` has a type column, because both follow the same booking
rule. One table means one constraint protects both.

**Rooms and members exist without bookings.** In the CSV, a room or member only appears if there is a
booking. That is how Efua, who pays 2000 GHS a month and never books, stayed out of sight.

**Rules sit as low as they can.** Rules about one row are `CHECK` constraints, and rules between rows
are unique or exclusion constraints. Triggers are used only for rules that need another table, such as
"this member's plan must include desks".

**Opening hours are part of the schema, so opening on a Saturday is a schema change.** It is not a new
row. Someone with rights to alter the table replaces one constraint:

```sql
ALTER TABLE hub.booking
    DROP CONSTRAINT ck_booking_weekday,
    ADD  CONSTRAINT ck_booking_weekday CHECK (extract(isodow FROM lower(period)) BETWEEN 1 AND 6);
```

Existing bookings still pass, because the new rule is wider. Question 1 must change too: it counts
weekdays times 8 hours as the time a room was available. Different Saturday hours would also mean
changing `ck_booking_opening_hours`. The Java message "Bookings must be on a weekday" would need
new wording as well.

This is a trade-off. A `CHECK` is simple and cannot be bypassed, and the brief gives one fixed set of
hours. If hours start to vary by day, or staff need to change them, they should become data: an
`opening_hours` table (weekday, opens, closes, valid from, valid to) checked by a trigger, with
question 1 reading the same table.

### 6.2 Normalization

The bookings export has one row per booked hour and repeats the member's name, company, plan and notes
on every row. That caused real errors: Linda has two spellings of one email, and one of those rows has
no company.

| Form | What it asks | What changed |
|---|---|---|
| 1NF | One value per field, no repeating groups | The billing instruction hidden in a note became its own column, `invoice_to_company` |
| 2NF | Every column depends on the whole key | `plan_feature` has a two-column key and holds nothing else |
| 3NF | Columns depend on the key only, not on each other | In the export, booking → member → name, company, plan. Each fact now lives once, in `member`, `company`, `membership` or `plan` |

Three places repeat data on purpose:

- **`invoice.member_id`** could be found through `membership`, so strictly this breaks 3NF. It is kept
  because "one invoice per member per month" needs the column in `invoice`. A composite foreign key
  makes it impossible for the two to disagree.
- **`invoice.amount`** is what was actually charged. It usually equals the plan fee, but may include
  extra room hours, and it must not move if something else changes later.
- **`audit_log`** stores whole copies of rows. It has to show what a row looked like at the time, even
  if that row has since been deleted.

### 6.3 History and audit

These answer two different questions, so they are stored separately.

**"What was true on that date?"** is answered by dated rows. `membership` and `plan_price` each have a
`valid_from` and a `valid_to`. A change of plan, price or included hours ends the current row and adds a new one, and
constraints stop periods overlapping. Each invoice points to the exact plan period and price it was
raised under. That is how Zainab's dispute is settled: 900 GHS on RESIDENT in January, 300 GHS on FLEX
in February, after a change on 1 February.

**"Who changed it, and when?"** is answered by `audit_log`. Triggers record every insert, update and
delete on bookings, prices, memberships and invoices, with the old and new values. The application names
the staff member at the start of each transaction, and an unknown name is refused.

Recording a change does not stop it doing damage: editing an old price would still rewrite the past. So
a trigger also refuses changes to past prices and plan periods, and `audit_log` refuses edits and
deletions.

**Known limits**

- The owner of the database could switch the triggers off. In production, the application should log in
  with an account that does not own the tables.
- The database trusts the application to give the right staff name. It checks that the name exists, not
  that the person is who they say they are.
- Rows loaded by the seed have no audit entry, because the triggers are installed after it (#24).
- Ending a membership does not cancel bookings already made for later dates.

### 6.4 How the virtual office fits

It needs new rows, not new tables or columns:

| Step | Table |
|---|---|
| Add the plan, category `VIRTUAL` | `plan` |
| Set its monthly fee, 0 included room hours and room-hour rate | `plan_price` |
| Give it a business address, mail handling and room booking, but **not** desk access | `plan_feature` |
| Sign members up | `membership` |

What a member may book comes from their plan's features, not from a plan name written into the code. So
the existing trigger already refuses a desk for a virtual member, and `monthly_bill` already charges
their room hours. The tests check both by adding a virtual plan and then undoing it.

If The Hub later wants to log each letter or parcel, that would be one new table linked to `member`.
Nothing that exists would need to change.

### 6.5 Where should the free-form notes live?

**Recommendation: keep them in PostgreSQL, in `member_note`. Do not add a document store.**

The case for a document store is real. Notes have no fixed shape, and a document store handles varied
fields and very large volumes well. But that is not the situation here:

| Question | What the data shows |
|---|---|
| How many notes are there, and how long? | Five, each one short sentence |
| How are they used? | Read with the member, for example by reception. That is a simple join |
| Must they stay in step with members? | Yes. The foreign key means no note can belong to a missing member, and deleting a member deletes their notes |
| Do they need flexible fields? | Perhaps later. The `attributes` column is `jsonb`, so a note can carry extra fields without a schema change |

A second database would mean a second system to run, back up and secure. It would also mean two stores of
personal data that can drift apart, and application code in place of the foreign key.

**The rule for staff:** if the business acts on it, it becomes a column. "Invoice to the company" affects
billing, so it did. "Prefers the window desk" stays a note.

**What would change this answer:** large attachments such as scanned contracts, a very large volume of
notes, or note types with deeply nested content that is mostly used without the member. None is in sight.

**Limit: notes about a company.** Today a note must belong to a member. One exported note, "Team of four,
books Room B weekly", is really about a company. It is stored on Tunde, the only member from that company,
so nothing is lost yet. When company notes are needed, the same table takes both kinds:

```sql
ALTER TABLE hub.member_note
    ALTER COLUMN member_id DROP NOT NULL,
    ADD COLUMN company_id bigint REFERENCES hub.company (company_id) ON DELETE CASCADE,
    ADD CONSTRAINT ck_note_has_one_owner CHECK (num_nonnulls(member_id, company_id) = 1);
```

The last line makes every note belong to exactly one member or one company, never both or neither.
Existing notes are untouched. Copying a company note onto each of its members would be worse: the copies
could disagree, which is the problem the old spreadsheet had.

### 6.6 The Java layer

`member` and `booking` were chosen because they cover two different cases: a simple table with an
optional company, and one where the database can refuse a save for business reasons.

| Package | What it holds |
|---|---|
| `com.thehub` | `Demo`, the runnable example |
| `com.thehub.model` | `Member` and `Booking`: one row each, with no SQL |
| `com.thehub.dao` | `MemberDao` and `BookingDao`: all the SQL for members and bookings. `DatabaseErrors` translates refusals for them |
| `com.thehub.exception` | One exception per kind of refusal, all based on `RuleViolationException` |
| `com.thehub.database` | `Database`: settings, connections and transactions |

- Every value is sent as a `?` parameter, so input can never become SQL.
- `try (...)` closes connections, statements and results, even after an error.
- Each piece of work is one transaction that names the staff member for the audit log.
- Java does not repeat the booking rules. It turns the database's refusal into a named exception, such as
  `DoubleBookingException` or `DuplicateEmailException`, with a message a screen could show to a user.
- The password comes from an environment variable, not the code.
- It opens a new connection each time, which is fine for a demo. A live application would use a
  connection pool.

---

## 7. Improvement beyond the brief: the monthly bill check

**What it is.** `monthly_bill(month)` in `sql/05_monthly_bill.sql` lists, for every member, what they
should pay for a month (plan fee plus extra room hours) next to what was invoiced. The last column,
`not_invoiced`, is the money still to be charged, or a negative amount if the member was overcharged.

```sql
SELECT * FROM hub.monthly_bill('2025-02-01');
```

**The problem it solves.** Every plan has a price for extra room hours (40 to 60 GHS), but none of
today's records show when one is owed. Staff would have to count each member's bookings by hand.

**Why it is worth having**

- **It protects income.** One member going 2 hours over on FLEX owes 120 GHS on top of a 300 GHS fee.
- **The virtual office depends on it.** That plan includes 0 room hours, so every room hour is
  chargeable. Without this check, those hours could be used and never billed.
- **It prevents disputes.** Staff can run it before sending invoices and fix a wrong amount first.

**What it shows today.** All 16 January and February invoices match what was owed, and nobody has gone
over their hours. So it finds no lost money yet. The closest is Naa Dedei, who used 4 of 4 hours in
February: one more room hour would have been the first one to charge.

**Choices made**

- It uses the plan, price and included hours in force on the last day of the month, the same rule as invoices (#6).
- Only confirmed room bookings count; desks and cancelled bookings do not (#8, #12).
- It calculates from the bookings each time and stores nothing, so it can't disagree with them.
- It reports and does not raise invoices: a person still decides what to charge.

**Limits.** A member whose membership ends before the last day of the month is not listed, because #6
gives no rule for billing a part month.

---

## 8. Changes after the model review

| Point raised | What was done | Where |
|---|---|---|
| `included_room_hours` had no dates, so a change would alter past months | **Schema changed:** moved from `plan` to `plan_price`. Tests show that cutting the hours in March leaves February's bill alone, and that editing them in place is refused | #23, `sql/01_schema.sql` |
| What happens if The Hub opens on a Saturday? | Stated: a schema change, with the exact statement and when hours should become data | #11, 6.1 |
| Every membership starts on 2025-01-01 | Labelled as an assumption, with how to correct it | #5 |
| Notes belong to members only | Stated how a company note would be stored | 6.5 |
| Seeded rows have no audit entries | Stated, with the reason and the exception | #24, 6.3 |
