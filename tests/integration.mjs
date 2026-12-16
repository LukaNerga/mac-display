// Real host (virtual display, capture, encoder) against the real native receiver, on this Mac.
// Run: node tests/integration.mjs     Needs: scripts/build-host.sh and build/receiver-macos
import { spawn, execFileSync } from 'node:child_process';
import { mkdtempSync, rmSync, readFileSync, statSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import net from 'node:net';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const tool = join(root, 'host-macos/.build/release/mdtool'), receiver = join(root, 'build/receiver-macos/macdisplay-receiver');
const dir = mkdtempSync(join(tmpdir(), 'md-test-')), PORT = 47900, CODE = '482731';
const sleep = ms => new Promise(r => setTimeout(r, ms));
let failed = 0;
const check = (name, ok, detail = '') => { console.log(`${ok ? 'PASS' : 'FAIL'}  ${name}${detail ? '  ' + detail : ''}`); if (!ok) failed++; };
const running = new Set();

function start(cmd, args) {
  const p = spawn(cmd, args, { env: { ...process.env, MACDISPLAY_DEBUG: '1' } });
  p.text = ''; running.add(p);
  for (const s of [p.stdout, p.stderr]) s.on('data', d => { p.text += d; });
  p.done = new Promise(r => p.on('exit', code => { running.delete(p); r(code); }));
  p.until = async (pattern, ms = 10000, from = 0) => { for (const end = Date.now() + ms; Date.now() < end; await sleep(20)) if (pattern.test(p.text.slice(from))) return true; return false; };
  return p;
}
const host = async (...extra) => { const h = start(tool, ['serve', '--port', PORT, '--code', CODE, '--pattern', '--trust', join(dir, 'trust.json'), ...extra]); if (!await h.until(/ready: http/)) throw new Error('host did not start:\n' + h.text); return h; };
const client = (config, ...extra) => start(receiver, ['--host', '127.0.0.1', '--port', PORT, '--headless', '--config', join(dir, config), ...extra]);
const displays = () => execFileSync(tool, ['displays']).toString();
const open = async () => { const ws = new WebSocket(`ws://127.0.0.1:${PORT + 1}/`); ws.got = []; ws.onmessage = e => ws.got.push(JSON.parse(e.data)); ws.closed = new Promise(r => { ws.onclose = r; }); await new Promise((r, j) => { ws.onopen = r; ws.onerror = j; }); return ws; };
const hello = { t: 'hello', v: 1, id: 'ab'.repeat(16), nonce: 'cd'.repeat(16), name: 'test', platform: 'test', profile: 'high' };
const until = async (f, ms = 5000) => { for (const end = Date.now() + ms; Date.now() < end; await sleep(20)) if (f()) return true; return false; };

try {
  const before = displays();
  const mainLine = t => t.split('\n').find(l => l.includes('main=1'));
  let h = await host();
  const during = displays();
  check('virtual display is extended, not main, not mirrored', /Mac Display main=0 mirrored=0/.test(during));
  check('main display is unchanged', mainLine(during) === mainLine(before));
  check('host starts no video without a receiver', !/\[capture\] started/.test(h.text));

  // Malformed and hostile input.
  for (const [name, text] of [['not JSON', 'hello'], ['JSON but not an object', '[1]'], ['unknown type', '{"t":"x"}'], ['auth before hello', '{"t":"auth","proof":"00"}'], ['bad id', JSON.stringify({ ...hello, id: '../../x' })], ['wrong version', JSON.stringify({ ...hello, v: 9 })]]) {
    const ws = await open(); ws.send(text);
    check(`rejects ${name}`, await until(() => ws.got.some(m => m.t === 'error')) && await Promise.race([ws.closed.then(() => true), sleep(3000)]) === true);
  }
  {
    const ws = await open(); ws.send(JSON.stringify(hello)); await until(() => ws.got.length);
    check('unknown device is not trusted', ws.got[0].known === false);
    ws.send(JSON.stringify({ t: 'answer', sdp: 'garbage' }));
    check('rejects a garbage answer', await until(() => ws.got.some(m => m.t === 'error')));
  }
  {
    const s = net.connect(PORT, '127.0.0.1'); let reply = ''; s.on('data', d => { reply += d; }); s.on('error', () => {});
    s.write('GET /../../../../etc/passwd HTTP/1.1\r\n\r\n'); await sleep(300);
    check('web server does not leave its folder', reply.startsWith('HTTP/1.1 404'));
    const big = net.connect(PORT, '127.0.0.1'); big.on('error', () => {}); big.write('A'.repeat(100000)); await sleep(300); big.destroy();
  }

  // Pairing.
  let c = client('a', '--code', '111111', '--seconds', '3');
  check('wrong code gets no video', await c.done === 1 && /Wrong pairing code/.test(c.text));
  c = client('a', '--code', CODE, '--seconds', '5');
  check('right code pairs and streams', await c.done === 0, c.text.match(/received .*/)?.[0]);
  check('latency pattern readable', /, 0 unreadable/.test(c.text), c.text.match(/pattern: .*/)?.[0]);
  check('capture stops when the receiver leaves', await h.until(/receiver disconnected[^]*\[capture\] stopped/));
  check('virtual display stays for the next connection', /Mac Display/.test(displays()));
  check('secrets are private to the user', (statSync(join(dir, 'trust.json')).mode & 0o77) === 0 && (statSync(join(dir, 'a/receiver.json')).mode & 0o77) === 0);
  const token = JSON.parse(readFileSync(join(dir, 'a/receiver.json'))).tokens;
  check('token never appears in logs', !Object.values(token).some(t => h.text.includes(t) || c.text.includes(t)));
  {
    // Someone who knows a trusted device's id but not its token.
    const ws = await open(); ws.send(JSON.stringify({ ...hello, id: JSON.parse(readFileSync(join(dir, 'a/receiver.json'))).id }));
    await until(() => ws.got.length);
    const print = Array(32).fill('AB').join(':'), offer = ws.got[0].sdp;
    const answer = offer.replace(/a=fingerprint:.*/g, `a=fingerprint:sha-256 ${print}`).replace(/a=setup:.*/g, 'a=setup:active').replaceAll('a=sendonly', 'a=recvonly');
    ws.send(JSON.stringify({ t: 'answer', sdp: answer })); ws.send(JSON.stringify({ t: 'auth', proof: '00'.repeat(32) }));
    check('stolen device id without the token is refused', await until(() => ws.got.some(m => m.code === 'not-trusted')), JSON.stringify(ws.got.slice(1)));
  }

  // Long-running receiver through failures. No code given: every reconnect must use the token.
  c = client('a', '--seconds', '60');
  check('trusted receiver reconnects without a code', await c.until(/\[stats\] (5|6)\d fps/));
  let mark = h.text.length, cmark = c.text.length;
  h.stdin.write('mode 1280x720@30\n');
  check('live change to 720p30', await h.until(/started on display \d+ at 1280x720@30/, 8000, mark) && await c.until(/\[stats\] (29|3\d) fps/, 6000, cmark));
  mark = h.text.length; cmark = c.text.length;
  h.stdin.write('mode 2560x1440@60\n');
  check('live change to 1440p60', await h.until(/started on display \d+ at 2560x1440@60/, 8000, mark) && await c.until(/\[stats\] (5|6)\d fps/, 8000, cmark), c.text.slice(cmark).match(/\[stats\] (5|6)\d fps.*/)?.[0]);
  check('no decode errors on resolution changes', !/could not decode/.test(c.text));

  cmark = c.text.length;
  h.kill('SIGKILL'); await h.done; await sleep(500);
  check('a killed host leaves no virtual display behind', !/Mac Display/.test(displays()) && mainLine(displays()) === mainLine(before));
  check('receiver notices the host is gone', await c.until(/Connection lost/, 8000, cmark));
  h = await host();
  check('receiver reconnects after a host restart', await c.until(/\[stats\] (5|6)\d fps/, 12000, cmark));

  const second = client('b', '--code', CODE, '--seconds', '4');
  check('a second receiver takes over', await second.done === 0);
  check('the first one is told and stays away', await c.until(/Another receiver took over/) && await c.done === 0);

  // A receiver that vanishes without saying goodbye.
  c = client('a'); await c.until(/\[stats\] (5|6)\d fps/); mark = h.text.length;
  c.kill('SIGKILL');
  check('host notices a vanished receiver', await h.until(/ended: (timed out|connection lost)[^]*\[capture\] stopped/, 15000, mark));
  // Suspended, as in sleep, then resumed.
  c = client('a'); await c.until(/\[stats\] (5|6)\d fps/); cmark = c.text.length;
  c.kill('SIGSTOP'); await sleep(10000); c.kill('SIGCONT');
  check('receiver recovers after being suspended', await c.until(/\[stats\] (5|6)\d fps/, 12000, cmark));
  c.kill('SIGTERM'); await c.done;

  mark = h.text.length;
  h.kill('SIGTERM');
  check('clean shutdown', await h.done === 0 && !/Mac Display/.test(displays()));
  check('display arrangement restored', displays() === before);
} catch (e) { check('suite completed', false, e.stack); } finally { for (const p of running) p.kill('SIGKILL'); rmSync(dir, { recursive: true, force: true }); }
console.log(failed ? `${failed} FAILED` : 'all integration tests passed');
process.exit(failed ? 1 : 0);
