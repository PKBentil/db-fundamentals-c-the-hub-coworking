package com.thehub;

import java.sql.SQLException;

/** The room or desk is already booked for some of the requested time. */
public class DoubleBookingException extends SQLException {

    public DoubleBookingException(SQLException cause) {
        super("That room or desk is already booked for some of that time", cause.getSQLState(), cause);
    }
}
