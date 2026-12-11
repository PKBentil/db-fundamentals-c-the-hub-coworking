package com.thehub.dao;

import com.thehub.exception.MemberHasHistoryException;
import com.thehub.model.Member;
import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Types;
import java.time.LocalDate;
import java.util.ArrayList;
import java.util.List;
import java.util.Optional;

/**
 * Create, read, update and delete for hub.member.
 * Every value is sent as a "?" parameter, never joined into the SQL text.
 */
public final class MemberDao {

    public Member create(Connection connection, String fullName, String email,
                         Long companyId, boolean invoiceToCompany, LocalDate joinedOn) throws SQLException {
        String sql = """
                INSERT INTO hub.member (full_name, email, company_id, invoice_to_company, joined_on)
                VALUES (?, ?, ?, ?, ?)
                RETURNING member_id, full_name, email, company_id, invoice_to_company, joined_on
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setString(1, fullName);
            statement.setString(2, email);
            statement.setObject(3, companyId, Types.BIGINT);   // setLong cannot send NULL
            statement.setBoolean(4, invoiceToCompany);
            statement.setObject(5, joinedOn);
            try (ResultSet row = statement.executeQuery()) {
                if (!row.next()) {
                    throw new SQLException("Inserting member " + email + " returned no row");
                }
                return toMember(row);
            }
        } catch (SQLException e) {
            throw DatabaseErrors.explain(e);
        }
    }

    public Optional<Member> findById(Connection connection, long id) throws SQLException {
        String sql = """
                SELECT member_id, full_name, email, company_id, invoice_to_company, joined_on
                FROM hub.member
                WHERE member_id = ?
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setLong(1, id);
            try (ResultSet row = statement.executeQuery()) {
                return row.next() ? Optional.of(toMember(row)) : Optional.empty();
            }
        }
    }

    /** Emails are matched whatever case they are typed in, like the unique index. */
    public Optional<Member> findByEmail(Connection connection, String email) throws SQLException {
        String sql = """
                SELECT member_id, full_name, email, company_id, invoice_to_company, joined_on
                FROM hub.member
                WHERE lower(email) = lower(?)
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setString(1, email);
            try (ResultSet row = statement.executeQuery()) {
                return row.next() ? Optional.of(toMember(row)) : Optional.empty();
            }
        }
    }

    public List<Member> findAll(Connection connection) throws SQLException {
        String sql = """
                SELECT member_id, full_name, email, company_id, invoice_to_company, joined_on
                FROM hub.member
                ORDER BY full_name, member_id
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql);
             ResultSet rows = statement.executeQuery()) {
            List<Member> members = new ArrayList<>();
            while (rows.next()) {
                members.add(toMember(rows));
            }
            return members;
        }
    }

    /** Saves every field of the member. Returns false if no member has that id. */
    public boolean update(Connection connection, Member member) throws SQLException {
        String sql = """
                UPDATE hub.member
                SET full_name = ?, email = ?, company_id = ?, invoice_to_company = ?, joined_on = ?
                WHERE member_id = ?
                """;
        try (PreparedStatement statement = connection.prepareStatement(sql)) {
            statement.setString(1, member.fullName());
            statement.setString(2, member.email());
            statement.setObject(3, member.companyId(), Types.BIGINT);
            statement.setBoolean(4, member.invoiceToCompany());
            statement.setObject(5, member.joinedOn());
            statement.setLong(6, member.id());
            return statement.executeUpdate() == 1;
        } catch (SQLException e) {
            throw DatabaseErrors.explain(e);
        }
    }

    /**
     * Returns false if no member has that id.
     *
     * @throws MemberHasHistoryException if the member has bookings, plans or invoices
     */
    public boolean delete(Connection connection, long id) throws SQLException {
        try (PreparedStatement statement =
                     connection.prepareStatement("DELETE FROM hub.member WHERE member_id = ?")) {
            statement.setLong(1, id);
            return statement.executeUpdate() == 1;
        } catch (SQLException e) {
            // On a delete, this code means other rows still point at the member.
            throw DatabaseErrors.FOREIGN_KEY_VIOLATION.equals(e.getSQLState())
                    ? new MemberHasHistoryException(e) : e;
        }
    }

    private static Member toMember(ResultSet row) throws SQLException {
        return new Member(
                row.getLong("member_id"),
                row.getString("full_name"),
                row.getString("email"),
                row.getObject("company_id", Long.class),       // getLong would turn NULL into 0
                row.getBoolean("invoice_to_company"),
                row.getObject("joined_on", LocalDate.class));
    }
}
