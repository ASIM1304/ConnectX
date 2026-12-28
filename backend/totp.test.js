import test from 'node:test';
import assert from 'node:assert/strict';
import { totp } from './totp.js';

test('matches the RFC 6238 example codes', () => {
  const secret = 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ';
  assert.equal(totp(secret, 1), '287082');
  assert.equal(totp(secret, Math.floor(1111111109 / 30)), '081804');
});
