package com.thehub;

import java.sql.SQLException;
import java.time.LocalDate;
import java.time.LocalDateTime;

/**
 * Runs create, read, update and delete on members and bookings, and shows the
 * database refusing what it should. It deletes the member and booking it makes,
 * so it can be run again. Only the audit log keeps a trace of the booking.
 */
public final class Demo {

    private static final String STAFF = "manager";

    private final Database database = Database.fromEnvironment();
    private final MemberDao members = new MemberDao();
    private final BookingDao bookings = new BookingDao();

    public static void main(String[] args) throws SQLException {
        Demo demo = new Demo();
        demo.showMembers();
        demo.showBookings();
    }

    private void showMembers() throws SQLException {
        System.out.println("=== Members ===");

        Member ama = database.inTransaction(STAFF, c ->
                members.create(c, "Ama Demo", "ama.demo@example.com", null, false, LocalDate.of(2025, 3, 3)));
        System.out.println("Created:  " + ama);

        try {
            System.out.println("Read:     " + database.inTransaction(STAFF, c -> members.findById(c, ama.id())).orElseThrow());

            Member renamed = new Member(ama.id(), "Ama Demo-Mensah", ama.email(),
                    ama.companyId(), ama.invoiceToCompany(), ama.joinedOn());
            database.inTransaction(STAFF, c -> members.update(c, renamed));
            System.out.println("Updated:  " + database.inTransaction(STAFF, c -> members.findById(c, ama.id())).orElseThrow());

            System.out.println("Members in total: " + database.inTransaction(STAFF, members::findAll).size());

            // With SQL built by joining strings, this input would match every member.
            String attack = "' OR '1'='1";
            System.out.println("Injection attempt finds a member: "
                    + database.inTransaction(STAFF, c -> members.findByEmail(c, attack)).isPresent());
        } finally {
            System.out.println("Deleted:  " + database.inTransaction(STAFF, c -> members.delete(c, ama.id())));
        }
        System.out.println("Still there after delete: "
                + database.inTransaction(STAFF, c -> members.findById(c, ama.id())).isPresent());

        Member linda = findMember("linda@owusuco.com");
        try {
            database.inTransaction(STAFF, c -> members.delete(c, linda.id()));
            throw new IllegalStateException("A member with history was deleted");
        } catch (SQLException e) {
            System.out.println("Refused:  deleting Linda, who has history (SQLSTATE " + e.getSQLState() + ")");
        }
    }

    private void showBookings() throws SQLException {
        System.out.println();
        System.out.println("=== Bookings ===");

        Member linda = findMember("linda@owusuco.com");
        Member nii = findMember("nii@armahdigital.com");
        long roomA = database.inTransaction(STAFF, c -> bookings.findResourceId(c, "Room A")).orElseThrow();

        // A Monday after the last booking in the seed data.
        LocalDateTime nine = LocalDateTime.of(2025, 3, 3, 9, 0);
        LocalDateTime ten = nine.plusHours(1);
        LocalDateTime eleven = nine.plusHours(2);

        Booking booking = database.inTransaction(STAFF, c ->
                bookings.create(c, linda.id(), roomA, nine, eleven));
        System.out.println("Created:  " + booking);

        try {
            System.out.println("Read:     " + database.inTransaction(STAFF, c -> bookings.findById(c, booking.id())).orElseThrow());

            try {
                database.inTransaction(STAFF, c -> bookings.create(c, nii.id(), roomA, ten, eleven));
                throw new IllegalStateException("Room A was double-booked");
            } catch (DoubleBookingException e) {
                System.out.println("Refused:  Nii, Room A, 10:00 to 11:00. " + e.getMessage());
            }

            database.inTransaction(STAFF, c -> bookings.update(c, booking.withTimes(nine, ten)));
            System.out.println("Updated:  " + database.inTransaction(STAFF, c -> bookings.findById(c, booking.id())).orElseThrow());

            database.inTransaction(STAFF, c ->
                    bookings.update(c, booking.withTimes(nine, ten).withStatus(Booking.Status.CANCELLED)));
            System.out.println("Cancelled: "
                    + database.inTransaction(STAFF, c -> bookings.findById(c, booking.id())).orElseThrow().status());

            System.out.println("Linda's bookings: "
                    + database.inTransaction(STAFF, c -> bookings.findByMember(c, linda.id())).size());
        } finally {
            System.out.println("Deleted:  " + database.inTransaction(STAFF, c -> bookings.delete(c, booking.id())));
        }
        System.out.println("Still there after delete: "
                + database.inTransaction(STAFF, c -> bookings.findById(c, booking.id())).isPresent());
    }

    private Member findMember(String email) throws SQLException {
        return database.inTransaction(STAFF, c -> members.findByEmail(c, email))
                .orElseThrow(() -> new IllegalStateException(email + " not found: run sql/02_seed.sql first"));
    }
}
