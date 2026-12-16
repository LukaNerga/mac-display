// Pairing math shared with the host (Pairing.swift) and the native receiver (pairing.cpp).
// SHA-256 is written out because browsers disable crypto.subtle on plain http:// pages.
const K = [], H0 = [];
for (let n = 2; K.length < 64; n++) {
  let prime = true;
  for (let d = 2; d * d <= n; d++) if (n % d === 0) prime = false;
  if (!prime) continue;
  const frac = x => ((x - Math.floor(x)) * 2 ** 32) | 0;
  if (H0.length < 8) H0.push(frac(Math.sqrt(n)));
  K.push(frac(Math.cbrt(n)));
}

export function sha256(bytes) {
  const h = H0.slice(), w = new Int32Array(64), length = bytes.length;
  const padded = new Uint8Array(((length + 72) >> 6) << 6);
  padded.set(bytes);
  padded[length] = 0x80;
  const view = new DataView(padded.buffer);
  view.setUint32(padded.length - 8, Math.floor(length / 2 ** 29));
  view.setUint32(padded.length - 4, length << 3);
  const rot = (x, n) => (x >>> n) | (x << (32 - n));
  for (let p = 0; p < padded.length; p += 64) {
    for (let i = 0; i < 64; i++) {
      if (i < 16) { w[i] = view.getInt32(p + i * 4); continue; }
      const a = w[i - 15], b = w[i - 2];
      w[i] = (w[i - 16] + (rot(a, 7) ^ rot(a, 18) ^ (a >>> 3)) + w[i - 7] + (rot(b, 17) ^ rot(b, 19) ^ (b >>> 10))) | 0;
    }
    let [a, b, c, d, e, f, g, k] = h;
    for (let i = 0; i < 64; i++) {
      const t1 = (k + (rot(e, 6) ^ rot(e, 11) ^ rot(e, 25)) + ((e & f) ^ (~e & g)) + K[i] + w[i]) | 0;
      const t2 = ((rot(a, 2) ^ rot(a, 13) ^ rot(a, 22)) + ((a & b) ^ (a & c) ^ (b & c))) | 0;
      k = g; g = f; f = e; e = (d + t1) | 0; d = c; c = b; b = a; a = (t1 + t2) | 0;
    }
    [a, b, c, d, e, f, g, k].forEach((v, i) => { h[i] = (h[i] + v) | 0; });
  }
  const out = new Uint8Array(32);
  h.forEach((v, i) => new DataView(out.buffer).setInt32(i * 4, v));
  return out;
}

const utf8 = s => new TextEncoder().encode(s);
export const hex = bytes => Array.from(bytes, b => b.toString(16).padStart(2, '0')).join('');

export function hmac(key, message) {
  let k = utf8(key);
  if (k.length > 64) k = sha256(k);
  const block = new Uint8Array(64);
  block.set(k);
  const join = (pad, data) => { const r = new Uint8Array(64 + data.length); r.set(block.map(b => b ^ pad)); r.set(data, 64); return r; };
  return hex(sha256(join(0x5c, sha256(join(0x36, utf8(message))))));
}

export const randomHex = n => hex(crypto.getRandomValues(new Uint8Array(n)));

/** DTLS certificate fingerprint; null when missing or ambiguous. */
export function fingerprint(sdp) {
  const found = new Set(sdp.split(/\r?\n/).filter(l => l.startsWith('a=fingerprint:')).map(l => l.trim().toLowerCase()));
  if (found.size !== 1) return null;
  const m = /^a=fingerprint:sha-256 ([0-9a-f:]{95})$/.exec([...found][0]);
  return m && m[1].replaceAll(':', '');
}

export const transcript = (hostID, receiverID, hostPrint, receiverPrint, hostNonce, receiverNonce) =>
  hex(sha256(utf8(['macdisplay/1', hostID, receiverID, hostPrint, receiverPrint, hostNonce, receiverNonce].join('\n'))));

export const ROUNDS = 20;
export const commitment = (nonce, script, role, round, code) => hmac(nonce, `${script}|${role}|${round}|${(code >> round) & 1}`);
export const proof = (token, script, role) => hmac(token, `${script}|${role}|proof`);
