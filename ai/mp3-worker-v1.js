/* VexelBox local MP3 encoder worker (lamejs, self-hosted).
 * Receives { id, left, right, sampleRate, bitrate, mono } and returns MP3 bytes.
 * Runs off the main thread so the page stays responsive.
 */
importScripts('./lame.min.js');

function toInt16(src) {
  const out = new Int16Array(src.length);
  for (let i = 0; i < src.length; i++) {
    let s = src[i];
    if (!Number.isFinite(s)) s = 0;
    s = s < -1 ? -1 : s > 1 ? 1 : s;
    out[i] = s < 0 ? Math.round(s * 32768) : Math.round(s * 32767);
  }
  return out;
}

self.onmessage = function (ev) {
  const msg = ev.data || {};
  if (msg.type !== 'encode') return;
  const id = msg.id || 0;
  let worker = null;
  try {
    const sampleRate = Number(msg.sampleRate) || 44100;
    const bitrate = Math.max(64, Math.min(320, Number(msg.bitrate) || 192));
    const left = msg.left;
    const right = msg.right || msg.left;
    if (!left || !left.length) throw new Error('Audio missing.');
    const mono = !!msg.mono;
    const channels = mono ? 1 : 2;
    const L = toInt16(left);
    const R = mono ? null : (msg.right ? toInt16(right) : L);
    const encoder = new lamejs.Mp3Encoder(channels, sampleRate, bitrate);
    const block = 1152;
    const parts = [];
    let total = 0;
    let lastPct = -1;
    for (let i = 0; i < L.length; i += block) {
      const lc = L.subarray(i, Math.min(L.length, i + block));
      const buf = channels === 2
        ? encoder.encodeBuffer(lc, R.subarray(i, Math.min(R.length, i + block)))
        : encoder.encodeBuffer(lc);
      if (buf && buf.length) {
        parts.push(buf);
        total += buf.length;
      }
      const pct = Math.floor(i * 100 / L.length);
      if (pct !== lastPct && pct >= 0) {
        lastPct = pct;
        self.postMessage({ id: id, type: 'progress', fraction: pct / 100 });
      }
    }
    const tail = encoder.flush();
    if (tail && tail.length) {
      parts.push(tail);
      total += tail.length;
    }
    const out = new Uint8Array(total);
    let off = 0;
    for (let k = 0; k < parts.length; k++) {
      out.set(parts[k], off);
      off += parts[k].length;
    }
    self.postMessage({ id: id, type: 'done', buffer: out.buffer }, [out.buffer]);
  } catch (err) {
    self.postMessage({ id: id, type: 'error', message: (err && err.message) ? err.message : String(err) });
  }
};
