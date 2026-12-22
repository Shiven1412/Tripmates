import assert from 'node:assert/strict';
import test from 'node:test';
import {
  calculateFeePaise,
  formatPaise,
  parsePercentToBasisPoints,
  parseRupeesToPaise,
  splitBudgetPaise,
} from './tripBudget.ts';

test('parses rupee values into exact paise and rejects invalid precision', () => {
  assert.equal(parseRupeesToPaise('9,000'), null);
  assert.equal(parseRupeesToPaise('9000.5'), 900050n);
  assert.equal(parseRupeesToPaise('0.01'), 1n);
  assert.equal(parseRupeesToPaise('0'), null);
  assert.equal(parseRupeesToPaise('1.001'), null);
});

test('parses percentages without floating-point values', () => {
  assert.equal(parsePercentToBasisPoints('5'), 500);
  assert.equal(parsePercentToBasisPoints('0.25'), 25);
  assert.equal(parsePercentToBasisPoints('100.01'), null);
});

test('calculates percentage and fixed fees in paise with configured bounds', () => {
  assert.equal(calculateFeePaise(900000n, 500), 45000n);
  assert.equal(calculateFeePaise(1n, 5000, 3n), 4n);
  assert.equal(calculateFeePaise(10000n, 100, 0n, 500n, 800n), 500n);
  assert.equal(calculateFeePaise(10000n, 1000, 0n, null, 800n), 800n);
});

test('splits exact totals deterministically and conserves every paise', () => {
  const allocations = splitBudgetPaise(945001n, ['organizer', 'member-a', 'member-b', 'member-c', 'member-d']);
  assert.deepEqual(allocations.map((item) => item.amountPaise), [189001n, 189000n, 189000n, 189000n, 189000n]);
  assert.equal(allocations.reduce((total, item) => total + item.amountPaise, 0n), 945001n);
  assert.equal(formatPaise(189001n), '₹1,890.01');
});
