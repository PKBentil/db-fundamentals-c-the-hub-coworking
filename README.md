# The Hub Coworking

A PostgreSQL database for a coworking business that kept its records in a calendar and a spreadsheet. It makes
double-booking a room or desk impossible, keeps the history of plans and prices, records who changed
what, and answers the owner's business questions in SQL. A small Java layer reads and writes members
and bookings.

Built for the **Database Fundamentals** applied lab.

## Where to find things

| Path | What it holds |
|---|---|
| [MODEL.md](MODEL.md) | The design: diagrams, ambiguity log, rationale and the improvement beyond the brief |
| [BUSINESS_QUESTIONS.md](BUSINESS_QUESTIONS.md) | The questions to answer and the rule to enforce |
| [data/](data) | The original CSV exports |
| [exploration/](exploration) | Loading and querying the raw data, and [what it showed](exploration/FINDING.md) |
| [sql/](sql) | Schema, seed data, audit trail, business questions and improvement, numbered in order |
| [sql/tests/](sql/tests) | 54 checks that the rules hold |
| [java/](java) | Data-access layer for members and bookings, with a runnable demo |

## Running it

**You need** Docker, and for the Java demo a JDK (21 or later) and Maven. Run everything from the project
folder. The commands are for Windows PowerShell; in bash, use `docker exec -i ... < file` instead of
`Get-Content file | docker exec -i ...`.

### 1. Start PostgreSQL and create the database

```powershell
docker run --name labdb -e POSTGRES_PASSWORD=lab -p 5432:5432 -d postgres:17
```

Wait about 10 seconds for it to start, then:

```powershell
docker exec labdb psql -U postgres -c "create database hub"
docker cp data/. labdb:/data
```

### 2. Build and load it, in this order

```powershell
$files = "exploration\00_raw_load.sql", "sql\01_schema.sql", "sql\02_seed.sql", "sql\03_audit.sql", "sql\05_monthly_bill.sql"
foreach ($f in $files) { $f; Get-Content $f | docker exec -i labdb psql -U postgres -d hub -v ON_ERROR_STOP=1 -q -P pager=off }
```

| File | What it does |
|---|---|
| `exploration/00_raw_load.sql` | Copies the CSVs as they are into a `raw` schema |
| `sql/01_schema.sql` | Creates the tables, constraints and rules. **Deletes and rebuilds the `hub` schema** |
| `sql/02_seed.sql` | Cleans the raw data and loads it |
| `sql/03_audit.sql` | Adds the audit trail and protects past prices and plans |
| `sql/05_monthly_bill.sql` | Adds the improvement: what each member owes against what was invoiced |

### 3. Answer the business questions

```powershell
Get-Content sql\04_business_questions.sql | docker exec -i labdb psql -U postgres -d hub -P pager=off
```

### 4. Run the tests

Each result line should start with `PASS`: 54 in total. The tests undo their own changes.

```powershell
$tests = "schema_rules", "audit", "monthly_bill"
foreach ($t in $tests) { Get-Content "sql\tests\test_$t.sql" | docker exec -i labdb psql -U postgres -d hub -q -t }
```

### 5. Run the Java demo

```powershell
$env:HUB_DB_PASSWORD = "lab"
mvn -f java/pom.xml -q compile exec:java
```

It creates, reads, updates and deletes a member and a booking, and shows a double-booking being refused.

If the login is refused, another PostgreSQL on your computer may be answering `localhost:5432`. Point the
demo at Docker instead, then run it again:

```powershell
$env:HUB_DB_URL = "jdbc:postgresql://127.0.0.2:5432/hub"
```

## The original lab instructions

Starter materials for the **Database Fundamentals** applied lab. Read the lab brief
alongside these files; it explains the business and how your work is assessed.
There is no starter code: you design and build the database from the brief.

### What you are given

- `data/bookings.csv`, `data/invoices.csv`, `data/plans.csv`, `data/plan_changes.csv`: today's records.
- `BUSINESS_QUESTIONS.md`: the questions your database and SQL must answer, and the
  rule it must enforce. Your schema and queries are checked against it.

The files are exports from how the business keeps its records today. They are messy
on purpose. Read them before you design anything: they show what goes wrong when the
data lives this way.

### Setting up PostgreSQL

The lab uses **PostgreSQL**. The quickest setup is Docker:

```bash
docker run --name labdb -e POSTGRES_PASSWORD=lab -p 5432:5432 -d postgres:17
```

Then connect with any client (psql, IntelliJ's database tool, DBeaver) to
`localhost:5432`, user `postgres`, password `lab`. Load the CSV files with your
client's import tool or with `\copy` in psql.

### What you hand in

See the lab brief for the full list. In short:

1. **MODEL.md**, committed before you write any schema: your draft ERD and your
   ambiguity log. Your reviewer reads it, and when it was committed, in the live review.
2. Your schema (DDL) and seed-data scripts. Your constraints must make a double-booked room or desk impossible.
3. Your SQL answers to every question in `BUSINESS_QUESTIONS.md`, each with a one-line note.
4. A Java data-access layer over JDBC for two of your entities, with full create, read,
   update and delete and a small runnable demo. Every query must use parameters: never
   build SQL by pasting values into a string.
5. Your design rationale and one improvement beyond the brief.
