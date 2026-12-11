# Findings from the raw data

Loaded the four CSVs as-is into a `raw` schema (`00_raw_load.sql`) and queried them (`01_explore.sql`).
Query letters below refer to the comments in that file.

## Problems found

1. **Double-booking (A):** Room A at 2025-02-20 11:00 is booked twice (booking 44 Nii Armah, booking 45 Zainab Musah). Nothing prevents it.
2. **Inconsistent member identity (B, D2):** Linda appears as both linda@owusuco.com and LINDA@owusuco.com; the uppercase row (booking 46) has no company. A plain join on email treats Linda as two people, so the uppercase booking matches no invoice. Email is a fragile identifier.
3. **Repeated member details (B):** name/company/plan/notes are copied onto every booking row (Naa: 11 copies), so one change must be made in many places, and Linda's blank-company row shows what happens when one copy is missed.
4. **Plan history is overwritten (C, C2, G2):** `current_plan` on bookings is always today's plan. All bookings are from February (2025-02-03 to 2025-02-27), so they cannot tell us anything about January. The only history is a two-row, hand-typed `plan_changes` log, with `changed_by = 'Manager'` (a role, not a person).
5. **A paying member with no activity (D, H):** efua@greenghana.org is invoiced 2000/month (STUDIO fee) but has zero bookings. Efua exists only as an email on invoices, so the full name and company are unknown. A query with an inner JOIN would drop this member entirely.
6. **Invoices don't record their plan (G1):** the plan can only be guessed by matching the amount to a plan fee. That works today only because every plan has a different fee.
   - Zainab: January 900 (RESIDENT), February 300 (FLEX), consistent with the plan change on 2025-02-01. This is the dispute in business question 4.
   - Bright: changed RESIDENT -> STUDIO on 2025-01-15, yet the January invoice is 2000 (full STUDIO fee). Bright was not charged pro rata for the two weeks on RESIDENT.
7. **No master list of rooms and desks (E):** resources exist only because someone booked them: Room A, Room B, Desk 1-3. A room nobody booked would not appear at all, yet business question 1 asks for "rooms nobody booked".
8. **"Company" is not always a company (B, I):** Kojo and Naa have company "Freelance". Efua has none known.
9. **Notes mix real data with free text (I):** "Invoice to the company, attention accounts" (Linda) is a billing rule hidden in a note; "Team of four, books Room B weekly" (Tunde) describes the company and contradicts the data (one booking in February). The others are preferences ("window desk", "quiet room", "dog on Fridays").

## Checked and fine

- Every `hour_starting` parses as a timestamp, is on the hour, falls on a weekday, and starts between 09:00 and 16:00 (F1, F2). The data itself respects opening hours; the schema should still enforce it.
- Each email has a single name and a single plan across its rows (B), apart from the Linda case issue.

## February usage, first look (H)

Room hours booked vs hours included in the plan (case-insensitive, double-booked hour counted for both members):

| Member | Plan | Included room hrs | Room hrs booked | All hrs (rooms + desks) |
|---|---|---|---|---|
| Bright | STUDIO | 30 | 4 | 6 |
| Efua | STUDIO | 30 | 0 | 0 |
| Kojo | FLEX | 4 | 2 | 5 |
| Linda | RESIDENT | 10 | 5 | 7 |
| Naa | FLEX | 4 | 4 | 11 |
| Nii | RESIDENT | 10 | 3 | 9 |
| Tunde | RESIDENT | 10 | 1 | 1 |
| Zainab | FLEX | 4 | 2 | 7 |

Whether desk hours count towards "included room hours" changes who is under-using, so it is an open question (below).

## Open questions for the ambiguity log (MODEL.md)

- Which of bookings 44/45 survives the double-booking? (44 has the lower id, so it was probably entered first: first come, first served.)
- Does a mid-month plan change get billed pro rata? Bright's January invoice says no: the plan held when the invoice was raised is charged in full.
- What plan was each member on before the change log starts? Assume the plan their January invoice matches, from the start of January.
- Do desk bookings count towards included room hours, or only rooms (the column is named `included_room_hours`)?
- Which rooms exist, and when are they available? Assume Room A and Room B, weekdays 09:00-17:00, unless told otherwise.
- Do cancelled bookings free the slot? (No cancellations in the data, but the model should allow them.)
- Who is "Manager" in the change log? The audit trail needs a real person.

## What each finding points to in the design

| Finding | Design response |
|---|---|
| 1 Double-booking | Booking table with a database constraint that rejects overlapping bookings for the same resource |
| 2, 3 Identity / repetition | `member` table with a surrogate id; email unique case-insensitively; bookings reference `member_id` |
| 4 Plan overwritten | `membership` table with one row per period on a plan (valid from / to), no overlaps per member |
| 5 Non-booker | Members exist independently of bookings; usage queries start from members and LEFT JOIN bookings |
| 6 Invoice plan unknown | Invoice stores the membership/plan and fee it was raised under |
| 7 No resource list | `resource` table (type ROOM/DESK) as the master list |
| 8 Freelance company | `company` optional on member |
| 9 Notes | Pull structured parts (billing contact) into columns; keep the rest as notes, decide where in the design rationale |
| Audit ("Manager") | Audit log recording the real user and timestamp for booking and price changes |
