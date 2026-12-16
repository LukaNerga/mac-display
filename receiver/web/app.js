import { ROUNDS, commitment, fingerprint, proof, randomHex, transcript } from './pairing.js';

const $ = id => document.getElementById(id);
const video = $('video');
const store = {
  get: k => { try { return localStorage.getItem(k); } catch { return null; } },
  set: (k, v) => { try { v === null ? localStorage.removeItem(k) : localStorage.setItem(k, v); } catch { /* private mode */ } },
};
let myID = store.get('id');
if (!/^[0-9a-f]{32}$/.test(myID ?? '')) { myID = randomHex(16); store.set('id', myID); }

let session = null, retryTimer = 0, showStats = false;

function say(text, { form = false, retry = false } = {}) {
  $('status').textContent = text;
  $('panel').hidden = false;
  $('controls').hidden = true;
  $('pair').hidden = !form;
  $('retry').hidden = !retry;
  if (form) $('code').focus();
}

function deviceName() {
  const ua = navigator.userAgent;
  const browser = /Edg\//.test(ua) ? 'Edge' : /OPR\//.test(ua) ? 'Opera' : /Firefox\//.test(ua) ? 'Firefox' : /Chrom/.test(ua) ? 'Chrome' : 'Safari';
  const os = /Windows/.test(ua) ? 'Windows' : /Android/.test(ua) ? 'Android' : /Mac OS/.test(ua) ? 'macOS' : /CrOS/.test(ua) ? 'ChromeOS' : 'Linux';
  return [`${browser} on ${os}`, `browser/${os}`];
}

/** Prefer High profile (sharper text at the same bitrate) when this browser can decode it. */
function bestProfile() {
  const codecs = RTCRtpReceiver.getCapabilities?.('video')?.codecs ?? [];
  return codecs.some(c => /h264/i.test(c.mimeType) && /profile-level-id=64/i.test(c.sdpFmtpLine ?? '')) ? 'high' : 'baseline';
}

class Session {
  constructor() {
    this.nonce = randomHex(16);
    this.frames = new Map();     // RTP timestamp -> host timing
    this.probes = [];            // clock offset samples
    this.network = [];           // recent one-way delays, for the queueing estimate
    this.reset();
    this.ws = new WebSocket(`ws://${location.hostname}:${Number(location.port || 80) + 1}/`);
    this.ws.onopen = () => {
      const [name, platform] = deviceName();
      this.signal({ t: 'hello', v: 1, id: myID, name, platform, nonce: this.nonce, profile: bestProfile() });
    };
    this.ws.onmessage = e => this.onSignal(JSON.parse(e.data)).catch(err => this.fail(String(err.message ?? err)));
    this.ws.onclose = () => { if (!this.authenticated) this.fail('The Mac is not answering.'); };
    this.heard = performance.now();
    this.timer = setInterval(() => this.tick(), 500);
  }

  reset() { this.n = { frames: 0, latency: [], decode: [], render: [], net: [] }; }
  signal(m) { if (this.ws.readyState === 1) this.ws.send(JSON.stringify(m)); }
  send(m) { if (this.control?.readyState === 'open') this.control.send(JSON.stringify(m)); }

  async onSignal(m) {
    if (m.t === 'hello') return this.offer(m);
    if (m.t === 'ok') return this.accepted(m);
    if (m.t === 'commit' || m.t === 'reveal') return this.pairStep(m);
    if (m.t === 'error') {
      if (m.code === 'not-trusted') { store.set(`token:${this.host?.id}`, null); return this.fail('Pair again to connect.', { now: true }); }
      if (m.code === 'bad-code') return this.fail(m.message, { now: true, note: m.message });
      return this.fail(m.message);
    }
  }

  async offer(m) {
    this.host = m;
    document.title = m.name;
    const pc = this.pc = new RTCPeerConnection({ iceServers: [] });
    pc.ontrack = e => {
      // Show frames as they arrive instead of buffering for smoothness.
      e.receiver.jitterBufferTarget = 0;
      if ('playoutDelayHint' in e.receiver) e.receiver.playoutDelayHint = 0;
      this.receiver = e.receiver;
      video.srcObject = new MediaStream([e.track]);
      video.play().catch(() => {});
    };
    pc.onconnectionstatechange = () => { if (['failed', 'closed'].includes(pc.connectionState)) this.fail('Connection lost.'); };
    pc.ondatachannel = ({ channel }) => {
      if (channel.label === 'control') {
        this.control = channel;
        channel.onopen = () => this.ready();
        channel.onmessage = e => this.onControl(JSON.parse(e.data));
        channel.onclose = () => this.fail('Connection lost.');
        if (channel.readyState === 'open') this.ready();
      } else {
        channel.onmessage = e => {
          const f = JSON.parse(e.data);
          this.frames.set(f.rtp, f);
          if (this.frames.size > 240) this.frames.delete(this.frames.keys().next().value);
        };
      }
    };
    await pc.setRemoteDescription({ type: 'offer', sdp: m.sdp });
    await pc.setLocalDescription(await pc.createAnswer());
    if (pc.iceGatheringState !== 'complete') {
      await new Promise(done => {
        pc.addEventListener('icegatheringstatechange', () => pc.iceGatheringState === 'complete' && done());
        setTimeout(done, 2000);
      });
    }
    const sdp = pc.localDescription.sdp, theirs = fingerprint(m.sdp), mine = fingerprint(sdp);
    if (!theirs || !mine) throw new Error('Could not verify the connection.');
    if (!/H264/i.test(sdp)) return this.fail('This browser cannot decode H.264. Try Chrome, Edge or Safari.', { stop: true });
    this.transcript = transcript(m.id, myID, theirs, mine, m.nonce, this.nonce);
    this.signal({ t: 'answer', sdp });
    this.token = store.get(`token:${m.id}`);
    if (m.known && this.token) {
      say(`Connecting to ${m.name}…`);
      this.signal({ t: 'auth', proof: proof(this.token, this.transcript, 'receiver') });
    } else {
      this.token = null;
      say(pairNote || `Connect to ${m.name}`, { form: true });
      pairNote = '';
    }
  }

  pair(code) {
    if (!this.transcript) return;
    this.code = code;
    say('Pairing…');
    this.commit(0);
  }

  commit(round) {
    this.round = round;
    this.secret = randomHex(16);
    this.theirs = null;
    this.signal({ t: 'commit', i: round, c: commitment(this.secret, this.transcript, 'receiver', round, this.code) });
  }

  pairStep(m) {
    if (this.code === undefined || m.i !== this.round) throw new Error('Pairing failed.');
    if (m.t === 'commit') {
      if (this.theirs) throw new Error('Pairing failed.');
      this.theirs = m.c;
      return this.signal({ t: 'reveal', i: m.i, n: this.secret });
    }
    // The Mac has to prove that it knows the code too.
    if (!this.theirs || commitment(m.n, this.transcript, 'host', m.i, this.code) !== this.theirs) throw new Error('This Mac could not prove its identity.');
    if (m.i + 1 < ROUNDS) this.commit(m.i + 1);
    else this.paired = true;
  }

  accepted(m) {
    const ok = this.token ? m.proof === proof(this.token, this.transcript, 'host') : this.paired;
    if (!ok) throw new Error('This Mac could not prove its identity.');
    this.authenticated = true;
    this.heard = performance.now();
    this.ready();
  }

  ready() {
    if (this.started || !this.authenticated || this.control?.readyState !== 'open') return;
    this.started = true;
    this.send({ t: 'ready' });
    this.probe();
    video.requestVideoFrameCallback?.((now, meta) => this.onFrame(now, meta));
    $('title').textContent = this.host.name;
    $('panel').hidden = true;
    $('controls').hidden = false;
    wake();
  }

  onControl(m) {
    this.heard = performance.now();
    if (m.t === 'token' && /^[0-9a-f]{64}$/.test(m.token)) store.set(`token:${this.host.id}`, m.token);
    else if (m.t === 'pong') {
      const rtt = this.heard - m.sent;
      this.probes.push({ rtt, offset: m.host / 1000 - (m.sent + this.heard) / 2 });
      if (this.probes.length > 30) this.probes.shift();
      // The fastest round trip gives the most accurate clock offset.
      this.clock = this.probes.reduce((a, b) => (b.rtt < a.rtt ? b : a));
      this.rtt = rtt;
    } else if (m.t === 'config') this.config = m;
    else if (m.t === 'stats') this.hostStats = m;
    else if (m.t === 'bye') {
      const text = { stopped: 'The Mac stopped sharing.', replaced: 'Another receiver took over.', disconnected: 'Disconnected by the Mac.', 'not-trusted': 'This device was removed on the Mac.' };
      this.fail(text[m.reason] ?? 'Disconnected.', { stop: m.reason !== 'stopped' });
    }
  }

  probe() { this.send({ t: 'ping', sent: performance.now() }); }

  onFrame(now, meta) {
    if (session !== this) return;
    video.requestVideoFrameCallback((n, m) => this.onFrame(n, m));
    this.n.frames++;
    const f = this.frames.get(meta.rtpTimestamp);
    if (meta.processingDuration) this.n.decode.push(meta.processingDuration * 1000);
    if (!f || !this.clock) return;
    const captured = f.cap / 1000 - this.clock.offset, encoded = f.enc1 / 1000 - this.clock.offset;
    this.n.latency.push(meta.expectedDisplayTime - captured);
    if (meta.receiveTime) {
      this.n.net.push(meta.receiveTime - encoded);
      this.n.render.push(meta.expectedDisplayTime - meta.receiveTime - (meta.processingDuration ?? 0) * 1000);
    }
  }

  async tick() {
    const now = performance.now();
    if (this.authenticated && now - this.heard > 4000) return this.fail('Connection lost.');
    if (!this.started) return;
    this.probe();
    if (this.ticking || now - (this.reported ?? 0) < 950) return;
    this.ticking = true;
    try {
      const seconds = (now - (this.reported ?? now - 1000)) / 1000;
      this.reported = now;
      let rtp = {};
      (await this.pc.getStats()).forEach(s => { if (s.type === 'inbound-rtp' && s.kind === 'video') rtp = s; });
      const last = this.rtp ?? rtp, d = k => Math.max(0, (rtp[k] ?? 0) - (last[k] ?? 0));
      this.rtp = rtp;
      const avg = a => (a.length ? a.reduce((x, y) => x + y, 0) / a.length : 0);
      const n = this.n, net = avg(n.net);
      if (n.net.length) { this.network.push(Math.min(...n.net)); if (this.network.length > 30) this.network.shift(); }
      const lost = d('packetsLost'), got = d('packetsReceived');
      const s = {
        t: 'stats', fps: (this.receiver && d('framesDecoded') || n.frames) / seconds, shown: n.frames / seconds, latency: avg(n.latency), decode: avg(n.decode),
        render: avg(n.render), network: net, rtt: this.rtt ?? 0, queue: n.net.length ? net - Math.min(...this.network) : 0,
        loss: got + lost ? lost / (got + lost) : 0, dropped: d('framesDropped'),
        backlog: Math.max(0, avg(n.render) - 40), // beyond normal compositor delay: the decoder is behind
      };
      this.reset();
      this.send(s);
      window.macdisplayStats = { ...s, mbps: (d('bytesReceived') * 8) / seconds / 1e6, width: video.videoWidth, height: video.videoHeight, decoder: rtp.decoderImplementation };
      this.draw(window.macdisplayStats);
    } finally { this.ticking = false; }
  }

  draw(s) {
    $('stats').hidden = !showStats;
    const f = (v, d = 1) => (v ?? 0).toFixed(d);
    $('stats').textContent = [
      `${s.width}x${s.height}  ${f(s.fps, 0)} fps  ${f(s.mbps)} Mbps`,
      `latency  ${f(s.latency)} ms (capture to screen)`,
      `encode   ${f(this.hostStats?.encode)} ms`, `network  ${f(s.network)} ms  (rtt ${f(s.rtt)} ms)`,
      `decode   ${f(s.decode)} ms`, `render   ${f(s.render)} ms`,
      `loss     ${f(s.loss * 100, 2)} %   dropped ${s.dropped}`,
    ].join('\n');
  }

  fail(text, { stop = false, now = false, note = '' } = {}) {
    if (this.dead) return;
    this.dead = true;
    clearInterval(this.timer);
    this.ws.onclose = null;
    this.ws.close();
    this.pc?.close();
    if (session !== this) return;
    session = null;
    pairNote = note;
    $('stats').hidden = true;
    say(stop ? text : `${text} Reconnecting…`, { retry: stop });
    if (!stop) retryTimer = setTimeout(connect, now ? 50 : 1500);
  }
}

let pairNote = '';
function connect() {
  clearTimeout(retryTimer);
  session?.fail('', { stop: true });
  session = new Session();
}

$('pair').onsubmit = e => { e.preventDefault(); const c = $('code').value; $('code').value = ''; session?.pair(Number(c)); };
$('retry').onclick = connect;
$('disconnect').onclick = () => { session?.send({ t: 'bye' }); const s = session; setTimeout(() => s?.fail('Disconnected.', { stop: true }), 50); };
$('toggle').onclick = () => { showStats = !showStats; $('stats').hidden = !showStats; };
const fullscreen = () => (document.fullscreenElement ? document.exitFullscreen() : document.documentElement.requestFullscreen({ navigationUI: 'hide' })).catch(e => console.warn('fullscreen:', e.message));
$('fullscreen').onclick = fullscreen;
video.ondblclick = fullscreen;
addEventListener('keydown', e => {
  if (e.target.tagName === 'INPUT' || e.ctrlKey || e.metaKey || e.altKey) return;
  if (e.key === 'f' || e.key === 'F11') { e.preventDefault(); fullscreen(); }
  if (e.key === 's') $('toggle').click();
});

let idleTimer = 0;
function wake() {
  document.body.classList.remove('idle');
  clearTimeout(idleTimer);
  idleTimer = setTimeout(() => { if (session?.started) document.body.classList.add('idle'); }, 2000);
}
addEventListener('pointermove', wake);
addEventListener('pagehide', () => session?.send({ t: 'bye' }));
window.macdisplayClock = () => session?.clock?.offset; // Used by tests/browser.mjs.
connect();
