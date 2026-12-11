-- =====================================================================
-- Builds the whole database and answers the business questions.
-- The load order lives here and nowhere else. Paths are relative to this file.
-- DELETES and rebuilds the raw and hub schemas.
-- Run through run_all.ps1 or run_all.sh, which copy the files into the container.
-- =====================================================================
\set ON_ERROR_STOP 1
\ir ../exploration/00_raw_load.sql
\ir 01_schema.sql
\ir 02_seed.sql
\ir 03_audit.sql
\ir 05_monthly_bill.sql
\ir 04_business_questions.sql
