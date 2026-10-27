export type AppRole = 'USER' | 'TRAVEL_AGENT' | 'ADMIN';

export function normalizeRole(value: unknown): AppRole {
  return value === 'ADMIN' || value === 'TRAVEL_AGENT' ? value : 'USER';
}

export function profileIdentityVerified(profile: Record<string, unknown> | null | undefined) {
  return profile?.identity_verified === true;
}

export function profileOnboardingComplete(profile: Record<string, unknown> | null | undefined) {
  return profile?.onboarding_complete === true;
}
