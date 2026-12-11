package com.thehub.exception;

import java.sql.SQLException;

/**
 * The database refused a change because it breaks a business rule. The message
 * says which rule in plain words. Subclasses exist for refusals a caller is
 * likely to handle differently.
 */
public class RuleViolationException extends SQLException {

    public RuleViolationException(String message, SQLException cause) {
        super(message, cause.getSQLState(), cause);
    }
}
