import assert from 'node:assert/strict';
import {randomUUID} from 'node:crypto';
import test from 'node:test';
import {billingVerifySchema} from '../dist/billing/service.js';
import {fakeSignedTransactionInfo} from './billing-fixture.mjs';

test('a zero suffix preserves the full synthetic transaction ID accepted by billing verification', () => {
  const signedTransactionInfo = fakeSignedTransactionInfo(1_800_000_000_000, 0);
  assert.equal(signedTransactionInfo, '1800000000000000000');
  assert.equal(billingVerifySchema.safeParse({householdId: randomUUID(), signedTransactionInfo}).success, true);
});
