// End-to-end browser test. Usage: node tests/browser.mjs [--host 127.0.0.1] [--code 482731] [--seconds 8] [--shot file.png]
// Starts a throwaway Chrome, pairs, then reports fps and the true latency read from the test pattern's pixels.
import { spawn } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const opt = (n, d) => { const i = process.argv.indexOf('--' + n); return i < 0 ? d : process.argv[i + 1]; };
const host = opt('host', '127.0.0.1'), code = opt('code', '482731'), seconds = Number(opt('seconds', 8)), port = opt('port', '47800');
const chrome = process.env.CHROME ?? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
const sleep = ms => new Promise(r => setTimeout(r, ms));
const profile = mkdtempSync(join(tmpdir(), 'md-chrome-'));
const args = [`--user-data-dir=${profile}`, '--remote-debugging-port=9377', '--no-first-run', '--no-default-browser-check', '--autoplay-policy=no-user-gesture-required', '--window-size=1920,1080', 'about:blank'];
if (!process.argv.includes('--window')) args.unshift('--headless=new');
if (process.env.CHROME_ARGS) args.unshift(...process.env.CHROME_ARGS.split(' '));
const proc = spawn(chrome, args, { stdio: 'ignore' });
let ok = true;
const check = (name, pass, detail = '') => { console.log(`${pass ? 'PASS' : 'FAIL'}  ${name} ${detail}`); ok &&= pass; };
try {
  let target;
  for (let i = 0; i < 60 && !target; i++) {
    await sleep(250);
    target = await fetch('http://127.0.0.1:9377/json').then(r => r.json()).then(l => l.find(t => t.type === 'page')).catch(() => null);
  }
  const ws = new WebSocket(target.webSocketDebuggerUrl);
  await new Promise(r => { ws.onopen = r; });
  let id = 0; const waiting = new Map();
  ws.onmessage = e => { const m = JSON.parse(e.data); if (process.env.VERBOSE && m.method) console.log(JSON.stringify(m).slice(0, 500)); if (m.id) { waiting.get(m.id)(m); waiting.delete(m.id); } else if (m.method === 'Runtime.exceptionThrown') check('no page errors', false, JSON.stringify(m.params.exceptionDetails).slice(0, 300)); };
  const cdp = (method, params = {}) => new Promise(r => { waiting.set(++id, r); ws.send(JSON.stringify({ id, method, params })); });
  const run = async (expression, userGesture = false) => { const r = await cdp('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true, userGesture }); if (r.result?.exceptionDetails) throw new Error(JSON.stringify(r.result.exceptionDetails).slice(0, 400)); return r.result?.result?.value; };
  const until = async (expr, ms = 8000) => { for (const end = Date.now() + ms; Date.now() < end; await sleep(50)) if (await run(expr)) return true; return false; };
  const enter = c => run(`document.getElementById('code').value='${c}'; document.getElementById('pair').requestSubmit()`);
  const formShown = `!document.getElementById('pair').hidden`, live = `document.getElementById('panel').hidden && document.getElementById('video').videoWidth > 0`;
  await cdp('Runtime.enable'); await cdp('Log.enable'); await cdp('Page.enable');
  await cdp('Page.navigate', { url: `http://${host}:${port}/` });
  check('asks for a pairing code', await until(formShown), await run(`document.getElementById('status').textContent`));
  check('insecure http context works', await run('!isSecureContext') || host === '127.0.0.1');
  await enter('000001');
  check('rejects a wrong code', await until(`document.getElementById('status').textContent.includes('Wrong')`));
  await until(formShown); await sleep(300);
  const t0 = Date.now();
  await enter(code);
  const shown = await until(live); check('pairs and shows video', shown, `(${Date.now() - t0} ms)`);
  if (!shown) throw new Error('no video: ' + await run(`JSON.stringify([window.macdisplayStats, document.getElementById('status').textContent])`));
  await sleep(1500);
  // Read the barcode out of decoded frames.
  const r = await run(`(async () => {
    const v = document.getElementById('video'), c = new OffscreenCanvas(640, 16), g = c.getContext('2d', { willReadFrequently: true });
    const delays = [], raw = []; let bad = 0, frames = 0; const samples = []; const end = performance.now() + ${seconds * 1000}; const stats = [];
    await new Promise(done => { const step = () => {
      frames++;
      g.drawImage(v, 0, 0, 640, 16, 0, 0, 640, 16);
      const now = performance.now(), px = g.getImageData(0, 8, 640, 1).data; let code = 0n;
      for (let i = 0; i < 40; i++) code = code << 1n | (px[(i * 16 + 8) * 4] > 127 ? 1n : 0n);
      const value = Number(code >> 8n), sum = Number(code & 255n);
      if ((((value ^ value >>> 8 ^ value >>> 16 ^ value >>> 24) & 255) ^ 0xA5) === sum) raw.push([now, value]); else { bad++; samples.push([frames, Array.from({ length: 40 }, (_, i) => px[(i * 16 + 8) * 4]).join(',')]); }
      if (now < end) v.requestVideoFrameCallback(step); else done();
    }; v.requestVideoFrameCallback(step); });
    return { frames, bad, samples, raw, stats: window.macdisplayStats, size: [v.videoWidth, v.videoHeight] };
  })()`);
  const offset = await run(`window.__offset ?? null`);
  // The mouse pointer is part of the video: moving it across the barcode hides a few frames.
  check('barcode readable', r.bad <= r.frames * 0.1, `(${r.bad} of ${r.frames} unreadable)`);
  for (const [n, values] of r.samples.slice(0, 6)) console.log(`      frame ${n}: ${values}`);
  console.log(`      ${r.size.join('x')} shown ${(r.frames / seconds).toFixed(1)} fps`);
  console.log('      page stats', JSON.stringify(Object.fromEntries(Object.entries(r.stats).map(([k, v]) => [k, typeof v === 'number' ? +v.toFixed(2) : v]))));
  const clock = await run(`window.macdisplayClock?.()`);
  if (clock != null) {
    const d = r.raw.map(([now, v]) => { const hostNow = (now + clock) * 10; return ((hostNow - v) % 2 ** 32) / 10; }).sort((a, b) => a - b);
    const q = p => d[Math.floor(d.length * p)].toFixed(1);
    console.log(`      draw -> decoded pixels in the page: median ${q(.5)} ms, p95 ${q(.95)} ms, max ${q(.999)} ms`);
  }
  if (opt('shot')) { const s = await cdp('Page.captureScreenshot', { format: 'png' }); writeFileSync(opt('shot'), Buffer.from(s.result.data, 'base64')); }
  // Headless Chrome has no real window to make fullscreen, so this part needs --window.
  if (process.argv.includes('--window')) {
    const mouse = (type, x, y) => cdp('Input.dispatchMouseEvent', { type, x, y, button: type === 'mouseMoved' ? 'none' : 'left', clickCount: type === 'mouseMoved' ? 0 : 1 });
    await cdp('Page.bringToFront');
    await mouse('mouseMoved', 300, 300); await sleep(300);
    const at = await run(`(() => { const r = document.getElementById('fullscreen').getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; })()`);
    await mouse('mouseMoved', ...at); await mouse('mousePressed', ...at); await mouse('mouseReleased', ...at);
    check('enters fullscreen', await until('!!document.fullscreenElement', 4000));
    const immersive = `innerWidth === screen.width && getComputedStyle(document.getElementById('controls')).opacity === '0' && getComputedStyle(document.body).cursor === 'none'`;
    check('fills the screen, hides controls and cursor', await until(immersive, 10000), await run('[innerWidth, innerHeight, screen.width, screen.height].join(" ")'));
    await run('document.exitFullscreen()');
  }
  await cdp('Page.reload');
  check('reconnects with the saved token', await until(live));
} catch (e) { check('completed', false, e.stack); } finally { proc.kill(); await sleep(500); rmSync(profile, { recursive: true, force: true, maxRetries: 5 }); }
process.exit(ok ? 0 : 1);
