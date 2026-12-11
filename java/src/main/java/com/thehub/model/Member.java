package com.thehub.model;

import java.time.LocalDate;

/** One row of hub.member. companyId is null for a freelancer. */
public record Member(
        long id,
        String fullName,
        String email,
        Long companyId,
        boolean invoiceToCompany,
        LocalDate joinedOn) {
}
