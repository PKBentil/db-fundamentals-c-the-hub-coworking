package com.thehub.database;

import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.PreparedStatement;
import java.sql.SQLException;

/**
 * Opens connections and runs work inside a transaction.
 * Connections are always closed here, so no caller can leak one.
 */
public final class Database {

    /** Some database work that uses a connection and returns a result. */
    @FunctionalInterface
    public interface Work<T> {
        T run(Connection connection) throws SQLException;
    }

    private static final String DEFAULT_URL = "jdbc:postgresql://localhost:5432/hub";
    private static final String DEFAULT_USER = "postgres";

    private final String url;
    private final String user;
    private final String password;

    public Database(String url, String user, String password) {
        this.url = url;
        this.user = user;
        this.password = password;
    }

    /**
     * Reads HUB_DB_URL, HUB_DB_USER and HUB_DB_PASSWORD. The first two have defaults
     * that match the README; the password has none, so it is never kept in the code.
     */
    public static Database fromEnvironment() {
        String password = System.getenv("HUB_DB_PASSWORD");
        if (password == null) {
            throw new IllegalStateException("Set HUB_DB_PASSWORD to the database password first");
        }
        return new Database(
                System.getenv().getOrDefault("HUB_DB_URL", DEFAULT_URL),
                System.getenv().getOrDefault("HUB_DB_USER", DEFAULT_USER),
                password);
    }

    /**
     * Runs the work as one transaction: everything is saved, or nothing is.
     *
     * @param staff username of the staff member acting, recorded in the audit log
     */
    public <T> T inTransaction(String staff, Work<T> work) throws SQLException {
        try (Connection connection = DriverManager.getConnection(url, user, password)) {
            connection.setAutoCommit(false);
            try {
                setActingStaff(connection, staff);
                T result = work.run(connection);
                connection.commit();
                return result;
            } catch (SQLException | RuntimeException e) {
                try {
                    connection.rollback();
                } catch (SQLException rollbackFailure) {
                    e.addSuppressed(rollbackFailure);
                }
                throw e;
            }
        }
    }

    /** The audit triggers read app.staff. "true" limits it to this transaction. */
    private static void setActingStaff(Connection connection, String staff) throws SQLException {
        try (PreparedStatement statement =
                     connection.prepareStatement("SELECT set_config('app.staff', ?, true)")) {
            statement.setString(1, staff);
            statement.execute();
        }
    }
}
