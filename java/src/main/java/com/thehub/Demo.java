package com.thehub;

import com.thehub.dao.BookingDao;
import com.thehub.dao.MemberDao;
import com.thehub.database.Database;
import com.thehub.exception.DoubleBookingException;
import com.thehub.exception.DuplicateEmailException;
import com.thehub.exception.MemberHasHistoryException;
import com.thehub.exception.MissingReferenceException;
import com.thehub.exception.RuleViolationException;
import com.thehub.model.Booking;
import com.thehub.model.Member;
import java.sql.SQLException;
import java.time.LocalDate;
import java.time.LocalDateTime;

/**
 * Runs create, read, update and delete on members and bookings, and shows the
 * database refusing what it should. It deletes the member and booking it makes,
 * so it can be run again. Only the audit log keeps a trace of the booking.
 */
public final class Demo {

    /** Recorded in the audit log. Must be a username in hub.staff_user; sql/02_seed.sql adds this one. */
    private static final String ACTING_STAFF = "manager";

    /** The seed data the demo relies on. */
    private record SeedData(Member linda, Member nii, long roomA) {
    }

    private final Database database;
    private final MemberDao members = new MemberDao();
    private final BookingDao bookings = new BookingDao();

    private Demo(Database database) {
        this.database = database;
    }

    public static void main(String[] args) throws SQLException {
        Demo demo = new Demo(Database.fromEnvironment());
        SeedData seed = demo.findSeedData();   // stops here, before changing anything, if it is missing
        demo.showMembers(seed);
        demo.showBookings(seed);
    }

    private SeedData findSeedData() throws SQLException {
        return run(c -> new SeedData(
                members.findByEmail(c, "linda@owusuco.com").orElseThrow(() -> notSeeded("Member linda@owusuco.com")),
                members.findByEmail(c, "nii@armahdigital.com").orElseThrow(() -> notSeeded("Member nii@armahdigital.com")),
                bookings.findResourceId(c, "Room A").orElseThrow(() -> notSeeded("Room A"))));
    }

    private static IllegalStateException notSeeded(String what) {
        return new IllegalStateException(what + " not found. Load the seed data first: see README.md");
    }

    private void showMembers(SeedData seed) throws SQLException {
        System.out.println("=== Members ===");

        Member ama = run(c ->
                members.create(c, "Ama Demo", "ama.demo@example.com", null, false, LocalDate.of(2025, 3, 3)));
        System.out.println("Created:  " + ama);

        try {
            System.out.println("Read:     " + run(c -> members.findById(c, ama.id())).orElseThrow());

            Member renamed = new Member(ama.id(), "Ama Demo-Mensah", ama.email(),
                    ama.companyId(), ama.invoiceToCompany(), ama.joinedOn());
            run(c -> members.update(c, renamed));
            System.out.println("Updated:  " + run(c -> members.findById(c, ama.id())).orElseThrow());

            System.out.println("Members in total: " + run(members::findAll).size());

            // With SQL built by joining strings, this input would match every member.
            String attack = "' OR '1'='1";
            System.out.println("Injection attempt finds a member: "
                    + run(c -> members.findByEmail(c, attack)).isPresent());

            expectRefusal("a second member with Ama's email", DuplicateEmailException.class, c ->
                    members.create(c, "Ama Again", "AMA.DEMO@example.com", null, false, LocalDate.of(2025, 3, 3)));
        } finally {
            System.out.println("Deleted:  " + run(c -> members.delete(c, ama.id())));
        }
        System.out.println("Still there after delete: " + run(c -> members.findById(c, ama.id())).isPresent());

        expectRefusal("deleting Linda", MemberHasHistoryException.class, c ->
                members.delete(c, seed.linda().id()));
    }

    private void showBookings(SeedData seed) throws SQLException {
        System.out.println();
        System.out.println("=== Bookings ===");

        long lindaId = seed.linda().id();
        long niiId = seed.nii().id();
        long roomA = seed.roomA();

        // A Monday after the last booking in the seed data.
        LocalDateTime bookingStart = LocalDateTime.of(2025, 3, 3, 9, 0);
        LocalDateTime oneHourLater = bookingStart.plusHours(1);
        LocalDateTime twoHoursLater = bookingStart.plusHours(2);
        LocalDateTime saturday = bookingStart.plusDays(5);

        Booking booking = run(c -> bookings.create(c, lindaId, roomA, bookingStart, twoHoursLater));
        System.out.println("Created:  " + booking);

        try {
            System.out.println("Read:     " + run(c -> bookings.findById(c, booking.id())).orElseThrow());

            expectRefusal("Nii booking Room A during Linda's booking", DoubleBookingException.class, c ->
                    bookings.create(c, niiId, roomA, oneHourLater, twoHoursLater));
            expectRefusal("a Saturday booking", RuleViolationException.class, c ->
                    bookings.create(c, niiId, roomA, saturday, saturday.plusHours(1)));
            expectRefusal("a booking for an unknown room", MissingReferenceException.class, c ->
                    bookings.create(c, niiId, -1, twoHoursLater, twoHoursLater.plusHours(1)));

            Booking shortened = booking.withTimes(bookingStart, oneHourLater);
            run(c -> bookings.update(c, shortened));
            System.out.println("Updated:  " + run(c -> bookings.findById(c, booking.id())).orElseThrow());

            run(c -> bookings.update(c, shortened.withStatus(Booking.Status.CANCELLED)));
            System.out.println("Cancelled: " + run(c -> bookings.findById(c, booking.id())).orElseThrow().status());

            System.out.println("Linda's bookings: " + run(c -> bookings.findByMember(c, lindaId)).size());
        } finally {
            System.out.println("Deleted:  " + run(c -> bookings.delete(c, booking.id())));
        }
        System.out.println("Still there after delete: " + run(c -> bookings.findById(c, booking.id())).isPresent());
    }

    private <T> T run(Database.Work<T> work) throws SQLException {
        return database.inTransaction(ACTING_STAFF, work);
    }

    /** Runs work the database must refuse, and prints why. Fails if it is accepted or refused for another reason. */
    private void expectRefusal(String action, Class<? extends RuleViolationException> expected,
                               Database.Work<?> work) throws SQLException {
        try {
            run(work);
        } catch (RuleViolationException e) {
            if (!expected.isInstance(e)) {
                throw e;
            }
            System.out.println("Refused:  " + action + ". " + e.getMessage() + " (SQLSTATE " + e.getSQLState() + ")");
            return;
        }
        throw new IllegalStateException("The database should have refused " + action);
    }
}
