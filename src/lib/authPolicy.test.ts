import assert from 'node:assert/strict';
import test from 'node:test';
import { isTripOrganizerRole, normalizeRole, profileIdentityVerified, profileOnboardingComplete } from './authPolicy.ts';

test('only recognized database roles are retained', () => {
  assert.equal(normalizeRole('ADMIN'), 'ADMIN');
  assert.equal(normalizeRole('TRIP_ORGANIZER'), 'TRIP_ORGANIZER');
  assert.equal(normalizeRole('TRAVEL_AGENT'), 'TRAVEL_AGENT');
  assert.equal(normalizeRole('USER'), 'USER');
  assert.equal(normalizeRole('admin'), 'USER');
  assert.equal(normalizeRole(undefined), 'USER');
});

test('new and legacy organizer roles retain organizer permissions', () => {
  assert.equal(isTripOrganizerRole('TRIP_ORGANIZER'), true);
  assert.equal(isTripOrganizerRole('TRAVEL_AGENT'), true);
  assert.equal(isTripOrganizerRole('USER'), false);
});

test('verification and onboarding flags require literal database booleans', () => {
  assert.equal(profileIdentityVerified({ identity_verified: true }), true);
  assert.equal(profileIdentityVerified({ identity_verified: 'true' }), false);
  assert.equal(profileIdentityVerified({ identity_verified: 1 }), false);
  assert.equal(profileIdentityVerified(null), false);

  assert.equal(profileOnboardingComplete({ onboarding_complete: true }), true);
  assert.equal(profileOnboardingComplete({ onboarding_complete: 'true' }), false);
  assert.equal(profileOnboardingComplete(undefined), false);
});
