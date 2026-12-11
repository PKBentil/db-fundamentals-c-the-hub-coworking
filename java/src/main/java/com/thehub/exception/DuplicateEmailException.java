package com.thehub.exception;

import java.sql.SQLException;

/** Another member already uses that email address, whatever case it is typed in. */
public class DuplicateEmailException extends RuleViolationException {

    public DuplicateEmailException(SQLException cause) {
        super("Another member already uses that email address", cause);
    }
}
