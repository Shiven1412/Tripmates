import assert from 'node:assert/strict';
import test from 'node:test';
import { organizerProviderVerificationReady, validateOrganizerApplication } from './organizerApplication.ts';

const validApplication = {
  legalName: 'Taylor Traveler',
  residentialAddress: '12 Example Street, Sample City',
  registeredEmail: 'taylor@example.com',
  accountEmail: 'taylor@example.com',
  primaryMobile: '+1 555 010 1234',
  alternateMobile: '',
  drivingRelevant: false,
  hasPreviousExperience: false,
  previousTripDetails: '',
  declarationAccepted: true,
};

test('individual organizers may apply without an organization or prior trip history', () => {
  assert.equal(validateOrganizerApplication(validApplication), null);
});

test('organizer application requires registered contact and declaration', () => {
  assert.match(validateOrganizerApplication({ ...validApplication, registeredEmail: 'other@example.com' }) ?? '', /registered to this account/);
  assert.match(validateOrganizerApplication({ ...validApplication, declarationAccepted: false }) ?? '', /declaration/);
  assert.match(validateOrganizerApplication({ ...validApplication, primaryMobile: '123' }) ?? '', /primary mobile/);
});

test('only provider-confirmed Aadhaar and PAN results satisfy identity approval', () => {
  assert.equal(organizerProviderVerificationReady('VERIFIED', 'VERIFIED'), true);
  assert.equal(organizerProviderVerificationReady('VERIFIED', 'PENDING'), false);
  assert.equal(organizerProviderVerificationReady('APPROVED', 'APPROVED'), false);
  assert.equal(organizerProviderVerificationReady(null, null), false);
  assert.equal(organizerProviderVerificationReady('VERIFIED', 'VERIFIED', true, 'PENDING'), false);
  assert.equal(organizerProviderVerificationReady('VERIFIED', 'VERIFIED', true, 'VERIFIED'), true);
});
