package com.thehub.exception;

import java.sql.SQLException;

/** The change points at a member, company, room or desk that does not exist. */
public class MissingReferenceException extends RuleViolationException {

    public MissingReferenceException(String message, SQLException cause) {
        super(message, cause);
    }
}
