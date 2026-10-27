import assert from 'node:assert/strict';
import test from 'node:test';
import { validateTripDraft } from './tripValidation.ts';

const draft = {
  title: '',
  tripType: '',
  destination: '',
  startDate: '',
  endDate: '',
  shortDescription: '',
  maxMembers: 6,
  budgetAccommodation: 0,
  budgetTransport: 0,
  budgetFood: 0,
  budgetActivities: 0,
  budgetOther: 0,
};

test('allows incomplete drafts but validates persisted numeric values', () => {
  assert.equal(validateTripDraft(draft), null);
  assert.match(validateTripDraft({ ...draft, maxMembers: 51 }) ?? '', /2 to 50/);
  assert.match(validateTripDraft({ ...draft, budgetFood: -1 }) ?? '', /non-negative/);
});

test('requires complete trip details and ordered dates before publishing', () => {
  assert.match(validateTripDraft(draft, true) ?? '', /title, trip type, and destination/);
  assert.match(validateTripDraft({ ...draft, title: 'Weekend', tripType: 'Trekking', destination: 'Ladakh' }, true) ?? '', /start and end date/);
  assert.match(validateTripDraft({ ...draft, startDate: '2026-05-10', endDate: '2026-05-09' }) ?? '', /end date/);
});
