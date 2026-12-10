package com.thehub;

import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.time.LocalDateTime;
import java.time.OffsetDateTime;
import java.util.ArrayList;
import java.util.List;
import java.util.Optional;

/**
 * Create, read, update and delete for hub.booking.
 * Every value is sent as a "?" parameter, never joined into the SQL text.
 *
 * There is no "is it free?" check before saving. Two people could both be told
 * "yes" and then both save. The database constraint decides instead, and its
 * refusal is reported as a DoubleBookingException.
 */
public final class BookingDao {

    /** PostgreSQL's code for "an exclusion constraint was broken". Booking has only one. */
    private static final String EXCLUSION_VIOLATION = "23P01";

    /** Makes a confirmed booking. */
    public Booking create(Connection connection, long memberId, long resourceId,
                          LocalDateTime startsAt, LocalDateTime endsAt) throws SQLException {
        String sql = """
                INSERT INTO hub.booking (member_id, resource_id, period)
                VALUES (?, ?, tsrange(?, ?, '[)'))
                RETURNING booking_id, member_id, resource_id,
                          lower(period) AS starts_at, upper(period) AS ends_at, status, created_at
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, memberId);
            statement.setLong(2, resourceId);
            statement.setObject(3, startsAt);
            statement.setObject(4, endsAt);
            try (ResultSet row = statement.executeQuery()) {
                row.next();
                return toBooking(row);
            }
        } catch (SQLException e) {
            throw explain(e);
        }
    }

    public Optional<Booking> findById(Connection connection, long id) throws SQLException {
        String sql = """
                SELECT booking_id, member_id, resource_id,
                       lower(period) AS starts_at, upper(period) AS ends_at, status, created_at
                FROM hub.booking
                WHERE booking_id = ?
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, id);
            try (ResultSet row = statement.executeQuery()) {
                return row.next() ? Optional.of(toBooking(row)) : Optional.empty();
            }
        }
    }

    public List<Booking> findByMember(Connection connection, long memberId) throws SQLException {
        String sql = """
                SELECT booking_id, member_id, resource_id,
                       lower(period) AS starts_at, upper(period) AS ends_at, status, created_at
                FROM hub.booking
                WHERE member_id = ?
                ORDER BY lower(period), booking_id
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, memberId);
            try (ResultSet rows = statement.executeQuery()) {
                List<Booking> bookings = new ArrayList<>();
                while (rows.next()) {
                    bookings.add(toBooking(rows));
                }
                return bookings;
            }
        }
    }

    /**
     * Saves the booking's member, resource, times and status.
     * Returns false if no booking has that id.
     */
    public boolean update(Connection connection, Booking booking) throws SQLException {
        String sql = """
                UPDATE hub.booking
                SET member_id = ?, resource_id = ?, period = tsrange(?, ?, '[)'), status = ?
                WHERE booking_id = ?
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, booking.memberId());
            statement.setLong(2, booking.resourceId());
            statement.setObject(3, booking.startsAt());
            statement.setObject(4, booking.endsAt());
            statement.setString(5, booking.status().name());
            statement.setLong(6, booking.id());
            return statement.executeUpdate() == 1;
        } catch (SQLException e) {
            throw explain(e);
        }
    }

    /**
     * Returns false if no booking has that id. For a real booking, prefer updating
     * the status to CANCELLED, which keeps the row. Deletions are still audited.
     */
    public boolean delete(Connection connection, long id) throws SQLException {
        try (PreparedStatement statement =
                     connection.prepareStatement("DELETE FROM hub.booking WHERE booking_id = ?")) {
            statement.setLong(1, id);
            return statement.executeUpdate() == 1;
        }
    }

    /** Looks up a room or desk by name, so callers need not know its id. */
    public Optional<Long> findResourceId(Connection connection, String name) throws SQLException {
        try (PreparedStatement statement =
                     connection.prepareStatement("SELECT resource_id FROM hub.resource WHERE name = ?")) {
            statement.setString(1, name);
            try (ResultSet row = statement.executeQuery()) {
                return row.next() ? Optional.of(row.getLong("resource_id")) : Optional.empty();
            }
        }
    }

    private static SQLException explain(SQLException e) {
        return EXCLUSION_VIOLATION.equals(e.getSQLState()) ? new DoubleBookingException(e) : e;
    }

    private static Booking toBooking(ResultSet row) throws SQLException {
        return new Booking(
                row.getLong("booking_id"),
                row.getLong("member_id"),
                row.getLong("resource_id"),
                row.getObject("starts_at", LocalDateTime.class),
                row.getObject("ends_at", LocalDateTime.class),
                Booking.Status.valueOf(row.getString("status")),
                row.getObject("created_at", OffsetDateTime.class));
    }
}
