export type OrganizerApplicationDetails = {
  legalName: string;
  residentialAddress: string;
  registeredEmail: string;
  accountEmail: string;
  primaryMobile: string;
  alternateMobile: string;
  drivingRelevant: boolean;
  hasPreviousExperience: boolean;
  previousTripDetails: string;
  declarationAccepted: boolean;
};

export function validateOrganizerApplication(details: OrganizerApplicationDetails): string | null {
  if (details.legalName.trim().length < 2 || details.legalName.trim().length > 160) {
    return 'Enter your legal name (2–160 characters).';
  }
  if (details.residentialAddress.trim().length < 5 || details.residentialAddress.trim().length > 1000) {
    return 'Enter your residential address (5–1,000 characters).';
  }
  if (!details.registeredEmail.trim() || details.registeredEmail.trim().toLowerCase() !== details.accountEmail.trim().toLowerCase()) {
    return 'Use the email address registered to this account.';
  }
  if (details.primaryMobile.trim().length < 7 || details.primaryMobile.trim().length > 32) {
    return 'Enter a valid primary mobile number.';
  }
  if (details.alternateMobile.trim() && (details.alternateMobile.trim().length < 7 || details.alternateMobile.trim().length > 32)) {
    return 'Enter a valid alternate mobile number or leave it blank.';
  }
  if (details.hasPreviousExperience && details.previousTripDetails.trim().length > 2000) {
    return 'Previous trip details must be 2,000 characters or fewer.';
  }
  if (!details.declarationAccepted) {
    return 'Confirm the organizer declaration before submitting.';
  }
  return null;
}

export function organizerProviderVerificationReady(
  aadhaarStatus: string | null | undefined,
  panStatus: string | null | undefined,
  drivingRelevant = false,
  drivingStatus?: string | null,
): boolean {
  return aadhaarStatus === 'VERIFIED' && panStatus === 'VERIFIED'
    && (!drivingRelevant || drivingStatus === 'VERIFIED');
}
