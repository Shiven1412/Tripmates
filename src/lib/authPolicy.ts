export type AppRole = 'USER' | 'TRIP_ORGANIZER' | 'TRAVEL_AGENT' | 'ADMIN';

export function normalizeRole(value: unknown): AppRole {
  return value === 'ADMIN' || value === 'TRIP_ORGANIZER' || value === 'TRAVEL_AGENT' ? value : 'USER';
}

export function isTripOrganizerRole(value: unknown): boolean {
  return value === 'TRIP_ORGANIZER' || value === 'TRAVEL_AGENT';
}

export function profileIdentityVerified(profile: Record<string, unknown> | null | undefined) {
  return profile?.identity_verified === true;
}

export function profileOnboardingComplete(profile: Record<string, unknown> | null | undefined) {
  return profile?.onboarding_complete === true;
}
