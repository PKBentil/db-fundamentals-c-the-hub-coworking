package com.thehub.model;

import java.time.LocalDateTime;
import java.time.OffsetDateTime;

/** One row of hub.booking. The end is exclusive: 09:00 to 11:00 frees the room at 11:00. */
public record Booking(
        long id,
        long memberId,
        long resourceId,
        LocalDateTime startsAt,
        LocalDateTime endsAt,
        Status status,
        OffsetDateTime createdAt) {

    /** The names match the values the database allows. */
    public enum Status { CONFIRMED, CANCELLED }

    public Booking withTimes(LocalDateTime newStart, LocalDateTime newEnd) {
        return new Booking(id, memberId, resourceId, newStart, newEnd, status, createdAt);
    }

    public Booking withStatus(Status newStatus) {
        return new Booking(id, memberId, resourceId, startsAt, endsAt, newStatus, createdAt);
    }
}
