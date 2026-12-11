# The Hub Coworking

A PostgreSQL database for a coworking business that kept its records in a calendar and a spreadsheet. It makes
double-booking a room or desk impossible, keeps the history of plans and prices, records who changed
what, and answers the owner's business questions in SQL. A small Java layer reads and writes members
and bookings.

Built for the **Database Fundamentals** applied lab.

## What was built and what was provided

**Built for this solution**

| Path | What it holds |
|---|---|
| [MODEL.md](MODEL.md) | The design: diagrams, ambiguity log, rationale and the improvement beyond the brief |
| [exploration/](exploration) | Loading and querying the raw data, and [what it showed](exploration/FINDING.md) |
| [sql/](sql) | Schema, seed data, audit trail, business questions and improvement |
| [sql/tests/](sql/tests) | Checks that the rules hold |
| [java/](java) | Data-access layer for members and bookings, with a runnable demo |
| [run_all.ps1](run_all.ps1), [run_all.sh](run_all.sh) | Build and test everything with one command |

**Provided by the lab**

| Path | What it holds |
|---|---|
| [data/](data) | The original CSV exports |
| [BUSINESS_QUESTIONS.md](BUSINESS_QUESTIONS.md) | The questions to answer and the rule to enforce |

## Running it

**You need** Docker, and for the Java demo a JDK (21 or later) and Maven. Run everything from the project
folder.

### 1. Build the database, answer the questions and run the tests

PowerShell:

```powershell
powershell -ExecutionPolicy Bypass -File run_all.ps1
```

bash:

```bash
bash run_all.sh
```

The script starts a PostgreSQL container called `labdb` if there isn't one, loads everything, prints the
answers to the business questions and runs the tests. It ends with `All tests passed`. If anything fails,
it says what and exits with an error.

**It deletes and rebuilds the `hub` database's contents each time.**

The load order is in one place, [sql/run_all.sql](sql/run_all.sql):

| File | What it does |
|---|---|
| `exploration/00_raw_load.sql` | Copies the CSVs as they are into a `raw` schema |
| `sql/01_schema.sql` | Creates the tables, constraints and rules |
| `sql/02_seed.sql` | Cleans the raw data and loads it |
| `sql/03_audit.sql` | Adds the audit trail and protects past prices and plans |
| `sql/05_monthly_bill.sql` | Adds the improvement: what each member owes against what was invoiced |
| `sql/04_business_questions.sql` | Answers the business questions |

### 2. Run one part again

After step 1 the SQL files are also inside the container, so these commands are the same in PowerShell and
bash. They use the copies made by the last run of step 1.

Only the business questions:

```
docker exec labdb psql -U postgres -d hub -f /hub/sql/04_business_questions.sql
```

Only one test file. Each result line starts with `PASS` or `FAIL`, and the test undoes its own changes:

```
docker exec labdb psql -U postgres -d hub -q -t -f /hub/sql/tests/test_schema_rules.sql
```

### 3. Run the Java demo

PowerShell:

```powershell
$env:HUB_DB_PASSWORD = "lab"
mvn -f java/pom.xml -q compile exec:java
```

bash:

```bash
export HUB_DB_PASSWORD=lab
mvn -f java/pom.xml -q compile exec:java
```

It creates, reads, updates and deletes a member and a booking, and shows the database refusing changes that
break a rule, such as a double-booking.

The demo reads its settings from environment variables:

| Variable | Default | Notes |
|---|---|---|
| `HUB_DB_URL` | `jdbc:postgresql://localhost:5432/hub` | |
| `HUB_DB_USER` | `postgres` | |
| `HUB_DB_PASSWORD` | none: you must set it | `lab` for the container above |

It records its changes in the audit log as the staff user `manager`, which `sql/02_seed.sql` creates. The
database refuses a staff name it doesn't know.

**If the login is refused,** another PostgreSQL on your computer may be answering `localhost:5432`. On
Windows or Linux, point the demo at Docker instead, then run it again.

PowerShell:

```powershell
$env:HUB_DB_URL = "jdbc:postgresql://127.0.0.2:5432/hub"
```

bash:

```bash
export HUB_DB_URL=jdbc:postgresql://127.0.0.2:5432/hub
```

## Appendix: the original lab instructions

*This part came with the lab and is kept for reference. It describes the task, not this solution.*

Starter materials for the **Database Fundamentals** applied lab. Read the lab brief
alongside these files; it explains the business and how your work is assessed.
There is no starter code: you design and build the database from the brief.

### What the lab provided

- `data/bookings.csv`, `data/invoices.csv`, `data/plans.csv`, `data/plan_changes.csv`: today's records.
- `BUSINESS_QUESTIONS.md`: the questions your database and SQL must answer, and the
  rule it must enforce. Your schema and queries are checked against it.

The files are exports from how the business keeps its records today. They are messy
on purpose. Read them before you design anything: they show what goes wrong when the
data lives this way.

### The lab's PostgreSQL setup

The lab uses **PostgreSQL**. The quickest setup is Docker:

```bash
docker run --name labdb -e POSTGRES_PASSWORD=lab -p 5432:5432 -d postgres:17
```

Then connect with any client (psql, IntelliJ's database tool, DBeaver) to
`localhost:5432`, user `postgres`, password `lab`. Load the CSV files with your
client's import tool or with `\copy` in psql.

### What the lab asked for

See the lab brief for the full list. In short:

1. **MODEL.md**, committed before you write any schema: your draft ERD and your
   ambiguity log. Your reviewer reads it, and when it was committed, in the live review.
2. Your schema (DDL) and seed-data scripts. Your constraints must make a double-booked room or desk impossible.
3. Your SQL answers to every question in `BUSINESS_QUESTIONS.md`, each with a one-line note.
4. A Java data-access layer over JDBC for two of your entities, with full create, read,
   update and delete and a small runnable demo. Every query must use parameters: never
   build SQL by pasting values into a string.
5. Your design rationale and one improvement beyond the brief.
