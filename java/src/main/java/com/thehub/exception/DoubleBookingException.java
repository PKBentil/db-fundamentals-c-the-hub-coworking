package com.thehub.exception;

import java.sql.SQLException;

/** The room or desk is already booked for some of the requested time. */
public class DoubleBookingException extends RuleViolationException {

    public DoubleBookingException(SQLException cause) {
        super("That room or desk is already booked for some of that time", cause);
    }
}
