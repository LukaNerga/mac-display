// node receiver/web/test.mjs
import assert from 'node:assert/strict';
import { createHash, createHmac, randomBytes } from 'node:crypto';
import { commitment, fingerprint, hex, hmac, proof, sha256, transcript } from './pairing.js';

for (const n of [0, 1, 55, 56, 63, 64, 65, 119, 120, 1000]) {
  const data = randomBytes(n);
  assert.equal(hex(sha256(data)), createHash('sha256').update(data).digest('hex'), `sha256 of ${n} bytes`);
}
for (const key of ['k', 'x'.repeat(64), 'y'.repeat(200)]) {
  assert.equal(hmac(key, 'message'), createHmac('sha256', key).update('message').digest('hex'));
}
// Same vectors as PairingTests.swift and receiver/core/tests.cpp.
const t = transcript('h', 'r', 'f1', 'f2', 'n1', 'n2');
assert.equal(t, '4ee638709cd56d9d0474d6f3b80aed317312c1b1fc8aac0c58550206ddd1839a');
assert.equal(commitment('00ff', t, 'host', 3, 482731), '547ae202dee9ce75a9a9b072140afd2672a95e9404f3ae0bfbabf15dea338c16');
assert.equal(proof('abcd', t, 'receiver'), '4ec604b297fb0b3893438f4cc4ffdfe7ad660267f4e695878d7fe68878e46c8c');
const line = b => `a=fingerprint:sha-256 ${Array(32).fill(b).join(':')}`;
assert.equal(fingerprint(`v=0\r\n${line('AB')}\r\n${line('ab')}\r\n`), 'ab'.repeat(32));
assert.equal(fingerprint(`${line('AB')}\r\n${line('CD')}`), null);
console.log('web pairing tests passed');
