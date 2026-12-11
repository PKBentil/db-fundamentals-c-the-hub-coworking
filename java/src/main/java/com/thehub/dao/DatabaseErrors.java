package com.thehub.dao;

import com.thehub.exception.DoubleBookingException;
import com.thehub.exception.DuplicateEmailException;
import com.thehub.exception.MissingReferenceException;
import com.thehub.exception.RuleViolationException;
import java.sql.SQLException;
import java.util.Map;
import org.postgresql.util.PSQLException;
import org.postgresql.util.ServerErrorMessage;

/** Turns PostgreSQL's error codes into exceptions that say which rule was broken. */
final class DatabaseErrors {

    static final String FOREIGN_KEY_VIOLATION = "23503";
    private static final String UNIQUE_VIOLATION = "23505";
    private static final String CHECK_VIOLATION = "23514";
    private static final String EXCLUSION_VIOLATION = "23P01";

    /** Constraint names from sql/01_schema.sql, and what each one means. */
    private static final Map<String, String> MEANINGS = Map.ofEntries(
            Map.entry("ck_booking_whole_hours", "Bookings must be in whole hours"),
            Map.entry("ck_booking_opening_hours", "Bookings must be between 09:00 and 17:00 on one day"),
            Map.entry("ck_booking_weekday", "Bookings must be on a weekday"),
            Map.entry("booking_member_id_fkey", "That member does not exist"),
            Map.entry("booking_resource_id_fkey", "That room or desk does not exist"),
            Map.entry("member_full_name_check", "A member must have a name"),
            Map.entry("member_email_check", "That is not a valid email address"),
            Map.entry("ck_member_invoice_needs_company", "Only a member with a company can be invoiced through it"),
            Map.entry("member_company_id_fkey", "That company does not exist"));

    private DatabaseErrors() {
    }

    /** Explains a failed insert or update. Anything that is not a known rule is returned unchanged. */
    static SQLException explain(SQLException e) {
        String state = e.getSQLState() == null ? "" : e.getSQLState();
        return switch (state) {
            case EXCLUSION_VIOLATION -> new DoubleBookingException(e);   // booking has the only one in use here
            case UNIQUE_VIOLATION -> new DuplicateEmailException(e);     // likewise uq_member_email
            case FOREIGN_KEY_VIOLATION -> new MissingReferenceException(meaningOf(e), e);
            case CHECK_VIOLATION -> new RuleViolationException(meaningOf(e), e);
            default -> e;
        };
    }

    /**
     * Rules enforced by a trigger have no constraint name. Their own message
     * already says what is wrong, for example that the plan does not include desks.
     */
    private static String meaningOf(SQLException e) {
        ServerErrorMessage details = e instanceof PSQLException p ? p.getServerErrorMessage() : null;
        if (details == null) {
            return e.getMessage();
        }
        String constraint = details.getConstraint();
        return constraint == null ? details.getMessage() : MEANINGS.getOrDefault(constraint, details.getMessage());
    }
}
