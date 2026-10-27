import assert from 'node:assert/strict';
import test from 'node:test';
import { filterTripsByTab } from './tripFilters.ts';

const trips = [
  { id: 'draft', status: 'DRAFT', end_date: null },
  { id: 'upcoming', status: 'OPEN', end_date: '2026-11-02' },
  { id: 'full', status: 'FULL', end_date: '2026-10-27' },
  { id: 'ended', status: 'OPEN', end_date: '2026-10-26' },
  { id: 'archived', status: 'ARCHIVED', end_date: '2026-11-20' },
];

test('drafts stay separate from public and upcoming trips', () => {
  assert.deepEqual(filterTripsByTab(trips, 'Drafts', '2026-10-27').map((trip) => trip.id), ['draft']);
  assert.deepEqual(filterTripsByTab(trips, 'Upcoming', '2026-10-27').map((trip) => trip.id), ['upcoming', 'full']);
});

test('past includes archived and trips whose end date has passed', () => {
  assert.deepEqual(filterTripsByTab(trips, 'Past', '2026-10-27').map((trip) => trip.id), ['ended', 'archived']);
});

test('all trips preserves the owner inventory', () => {
  assert.equal(filterTripsByTab(trips, 'All trips', '2026-10-27').length, trips.length);
});
