/* VexelBox fast local Vocal / Music split worker.
 * Pure in-browser spectral center separation — no model download, no WebGPU, no network.
 * Keeps the page responsive, uses small memory and finishes a normal song quickly.
 */
const N = 1024;
const HOP = 256;
const HALF = N >> 1;
const WINDOW = new Float32Array(N);
const BITREV = new Uint16Array(N);
const COS_T = new Float32Array(HALF);
const SIN_T = new Float32Array(HALF);
const OLA_NORM = 1.5; /* Hann window, hop = N/4: sum(window^2) = 1.5 */
let fftReady = false;

function initTables() {
  if (fftReady) return;
  fftReady = true;
  for (let i = 0; i < N; i++) WINDOW[i] = 0.5 * (1 - Math.cos(2 * Math.PI * i / N));
  let bits = 0;
  while ((1 << bits) < N) bits++;
  for (let i = 0; i < N; i++) {
    let x = i, r = 0;
    for (let b = 0; b < bits; b++) { r = (r << 1) | (x & 1); x >>= 1; }
    BITREV[i] = r;
  }
  for (let k = 0; k < HALF; k++) {
    const a = 2 * Math.PI * k / N;
    COS_T[k] = Math.cos(a);
    SIN_T[k] = Math.sin(a);
  }
}

function fft(re, im, inverse) {
  for (let i = 0; i < N; i++) {
    const j = BITREV[i];
    if (j > i) {
      const tr = re[i]; re[i] = re[j]; re[j] = tr;
      const ti = im[i]; im[i] = im[j]; im[j] = ti;
    }
  }
  const sign = inverse ? 1 : -1;
  for (let len = 2; len <= N; len <<= 1) {
    const halfLen = len >> 1;
    const step = N / len;
    for (let i = 0; i < N; i += len) {
      for (let j = 0; j < halfLen; j++) {
        const k = j * step;
        const wr = COS_T[k];
        const wi = sign * SIN_T[k];
        const a = i + j;
        const b = a + halfLen;
        const xr = re[b] * wr - im[b] * wi;
        const xi = re[b] * wi + im[b] * wr;
        re[b] = re[a] - xr;
        im[b] = im[a] - xi;
        re[a] += xr;
        im[a] += xi;
      }
    }
  }
  if (inverse) {
    const inv = 1 / N;
    for (let i = 0; i < N; i++) { re[i] *= inv; im[i] *= inv; }
  }
}

function vocalWeight(freq) {
  if (freq < 110) return 0;
  if (freq < 170) return 0.30 * (freq - 110) / 60;
  if (freq < 320) return 0.30 + 0.50 * (freq - 170) / 150;
  if (freq < 3600) return 1.0;
  if (freq < 7200) return 1.0 - 0.45 * (freq - 3600) / 3600;
  if (freq < 10500) return 0.55 * (1 - (freq - 7200) / 3300);
  return 0;
}

function normalizeChannel(arr, target) {
  let peak = 0;
  for (let i = 0; i < arr.length; i++) {
    let v = arr[i];
    if (!Number.isFinite(v)) { v = 0; arr[i] = 0; }
    const a = Math.abs(v);
    if (a > peak) peak = a;
  }
  if (peak > 0.0005) {
    const gain = Math.min(8, target / peak);
    if (Math.abs(gain - 1) > 0.001) {
      for (let i = 0; i < arr.length; i++) arr[i] *= gain;
    }
  }
  for (let i = 0; i < arr.length; i++) {
    if (arr[i] > 1) arr[i] = 1; else if (arr[i] < -1) arr[i] = -1;
  }
  return peak;
}

self.onmessage = function (ev) {
  const msg = ev.data || {};
  if (msg.type !== 'separate') return;
  try {
    const left = msg.channels && msg.channels[0];
    const right = msg.channels && msg.channels[1];
    const sampleRate = Number(msg.sampleRate) || 44100;
    if (!(left instanceof Float32Array) || !(right instanceof Float32Array) || !left.length) {
      throw new Error('Audio channels missing.');
    }
    initTables();
    const n = Math.min(left.length, right.length);
    let inputPeak = 0;
    for (let i = 0; i < n; i++) {
      const a = Math.abs(left[i]); if (a > inputPeak) inputPeak = a;
      const b = Math.abs(right[i]); if (b > inputPeak) inputPeak = b;
    }
    if (!(inputPeak > 0.00001)) throw new Error('The selected audio is silent.');

    const vocal = new Float32Array(n);
    const reL = new Float32Array(N), imL = new Float32Array(N);
    const reR = new Float32Array(N), imR = new Float32Array(N);
    const vRe = new Float32Array(N), vIm = new Float32Array(N);
    const totalFrames = Math.max(1, Math.ceil(n / HOP));
    const freqStep = sampleRate / N;
    let done = 0, lastPost = 0;
    self.postMessage({ type: 'progress', fraction: 0 });

    for (let start = 0; start < n; start += HOP) {
      for (let i = 0; i < N; i++) {
        const idx = start + i;
        const l = idx < n ? left[idx] : 0;
        const r = idx < n ? right[idx] : 0;
        const w = WINDOW[i];
        reL[i] = l * w; imL[i] = 0;
        reR[i] = r * w; imR[i] = 0;
      }
      fft(reL, imL, false);
      fft(reR, imR, false);

      for (let k = 0; k < N; k++) {
        const fk = k <= HALF ? k : N - k;
        const wv = vocalWeight(fk * freqStep);
        if (wv <= 0) { vRe[k] = 0; vIm[k] = 0; continue; }
        const mre = (reL[k] + reR[k]) * 0.5;
        const mim = (imL[k] + imR[k]) * 0.5;
        const lre = reL[k], lim = imL[k], rre = reR[k], rim = imR[k];
        const lmag = Math.sqrt(lre * lre + lim * lim);
        const rmag = Math.sqrt(rre * rre + rim * rim);
        const crossRe = lre * rre + lim * rim;
        const mmag = Math.sqrt(mre * mre + mim * mim);
        let gain = 0;
        if (mmag > 1e-12 && lmag > 1e-12 && rmag > 1e-12) {
          const coh = Math.max(0, crossRe / (lmag * rmag + 1e-12));
          const centerRatio = Math.sqrt(Math.max(0, crossRe)) / (mmag + 1e-12);
          gain = Math.min(1, 0.55 * centerRatio + 0.45 * Math.sqrt(coh));
          const balance = Math.min(lmag, rmag) / (Math.max(lmag, rmag) + 1e-12);
          gain *= Math.min(1, 0.35 + 0.65 * balance);
        }
        const g = gain * wv;
        vRe[k] = mre * g;
        vIm[k] = mim * g;
      }
      fft(vRe, vIm, true);
      const end = Math.min(N, n - start);
      for (let i = 0; i < end; i++) vocal[start + i] += vRe[i] * WINDOW[i];

      done++;
      if (done - lastPost >= Math.max(1, totalFrames >> 6)) {
        lastPost = done;
        self.postMessage({ type: 'progress', fraction: done / totalFrames });
      }
    }

    for (let i = 0; i < n; i++) {
      const v = vocal[i] / OLA_NORM;
      vocal[i] = v;
      left[i] -= v;
      right[i] -= v;
    }
    normalizeChannel(vocal, 0.92);
    normalizeChannel(left, 0.92);
    normalizeChannel(right, 0.92);

    const transfer = [vocal.buffer, left.buffer, right.buffer];
    self.postMessage({
      type: 'result', sampleRate: sampleRate, frames: n,
      vocals: vocal.buffer, musicLeft: left.buffer, musicRight: right.buffer
    }, transfer);
  } catch (err) {
    self.postMessage({ type: 'error', message: (err && err.message) ? err.message : String(err) });
  }
};
