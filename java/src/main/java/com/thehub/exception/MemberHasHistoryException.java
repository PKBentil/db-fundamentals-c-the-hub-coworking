package com.thehub.exception;

import java.sql.SQLException;

/** The member has bookings, plans or invoices, which must be kept. */
public class MemberHasHistoryException extends RuleViolationException {

    public MemberHasHistoryException(SQLException cause) {
        super("That member has bookings, plans or invoices, which must be kept", cause);
    }
}
