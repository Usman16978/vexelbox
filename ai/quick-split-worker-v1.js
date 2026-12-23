/* VexelBox Quick Clean vocal/music split worker (fast local DSP, no model download, no GPU, no network).
 * - 50% overlap Hann STFT (N=1024, hop=512) with packed real FFT for speed without GPU/model stalls.
 * - Center-focused vocal extraction with stereo coherence + balance, vocal-band weighting (150Hz-6kHz),
 *   spectral harmonic dilation and decaying temporal hold to remove vocal tails/reverb from music.
 * - Music = original stereo - extracted center vocal (mid only); full Side stereo width, bass (<120Hz)
 *   and cymbals/air (>9kHz) are preserved. Both stems peak-normalized to -1 dBFS.
 */
const SR = 44100;
const FFT_N = 1024;
const FFT_HOP = 512; /* 50% overlap Hann, fast + smear-free */
const FFT_REV = new Uint16Array(FFT_N);
const TW_COS = new Float32Array(FFT_N / 2);
const TW_SIN = new Float32Array(FFT_N / 2);
const HANN = new Float32Array(FFT_N);
const TARGET_PEAK = Math.pow(10, -1 / 20);
(function init() {
  const bits = Math.log2(FFT_N);
  for (let i = 0; i < FFT_N; i++) {
    let r = 0;
    for (let b = 0; b < bits; b++) if (i & (1 << b)) r |= 1 << (bits - 1 - b);
    FFT_REV[i] = r;
    HANN[i] = 0.5 - 0.5 * Math.cos(2 * Math.PI * i / (FFT_N - 1));
  }
  for (let k = 0; k < FFT_N / 2; k++) {
    TW_COS[k] = Math.cos(2 * Math.PI * k / FFT_N);
    TW_SIN[k] = Math.sin(2 * Math.PI * k / FFT_N);
  }
})();

function post(msg, transfer) {
  if (transfer && transfer.length) self.postMessage(msg, transfer);
  else self.postMessage(msg);
}

function fftComplex(re, im, inverse) {
  const n = FFT_N;
  for (let i = 0; i < n; i++) {
    const j = FFT_REV[i];
    if (j > i) {
      const tr = re[i]; re[i] = re[j]; re[j] = tr;
      const ti = im[i]; im[i] = im[j]; im[j] = ti;
    }
  }
  for (let size = 2; size <= n; size <<= 1) {
    const half = size >> 1, step = n / size;
    for (let i = 0; i < n; i += size) {
      let tw = 0;
      for (let j = 0; j < half; j++, tw += step) {
        const wr = TW_COS[tw];
        const wi = inverse ? TW_SIN[tw] : -TW_SIN[tw];
        const a = i + j, b = a + half;
        const br = re[b], bi = im[b];
        const tr = wr * br - wi * bi;
        const ti = wr * bi + wi * br;
        re[b] = re[a] - tr; im[b] = im[a] - ti;
        re[a] += tr; im[a] += ti;
      }
    }
  }
  if (inverse) {
    const inv = 1 / n;
    for (let i = 0; i < n; i++) { re[i] *= inv; im[i] *= inv; }
  }
}

function fftTwoReal(a, b, ar, ai, br, bi, workRe, workIm) {
  const n = FFT_N;
  for (let i = 0; i < n; i++) { workRe[i] = a[i]; workIm[i] = b[i]; }
  fftComplex(workRe, workIm, false);
  for (let k = 0; k < n; k++) {
    const nk = (n - k) & (n - 1);
    const zr = workRe[k], zi = workIm[k], cr = workRe[nk], ci = -workIm[nk];
    ar[k] = 0.5 * (zr + cr); ai[k] = 0.5 * (zi + ci);
    br[k] = 0.5 * (zi - ci); bi[k] = -0.5 * (zr - cr);
  }
}

function highpass(input, sr, fc) {
  const w0 = 2 * Math.PI * Math.max(10, Math.min(sr * 0.45, Number(fc) || 95)) / sr;
  const cs = Math.cos(w0), sn = Math.sin(w0);
  const alpha = sn / (2 * 0.70710678);
  const b0 = (1 + cs) / 2 / (1 + alpha);
  const b1 = -(1 + cs) / (1 + alpha);
  const b2 = (1 + cs) / 2 / (1 + alpha);
  const a1 = -2 * cs / (1 + alpha);
  const a2 = (1 - alpha) / (1 + alpha);
  const out = new Float32Array(input.length);
  let z1 = 0, z2 = 0;
  for (let i = 0; i < input.length; i++) {
    const x = input[i];
    const y = b0 * x + z1;
    z1 = b1 * x - a1 * y + z2;
    z2 = b2 * x - a2 * y;
    out[i] = Number.isFinite(y) ? y : 0;
  }
  return out;
}

function vocalWeight(freq) {
  if (freq < 120) return 0;
  if (freq < 190) return (freq - 120) / 70;
  if (freq <= 6000) return 1;
  if (freq < 9000) return (9000 - freq) / 3000;
  return 0;
}

function cleanNormalize(left, right, peakTarget) {
  const target = Number(peakTarget) > 0 ? Number(peakTarget) : TARGET_PEAK;
  let peak = 0;
  for (let i = 0; i < left.length; i++) {
    let a = left[i], b = right[i];
    if (!Number.isFinite(a)) a = 0; if (!Number.isFinite(b)) b = 0;
    left[i] = a; right[i] = b;
    const av = Math.abs(a), bv = Math.abs(b);
    if (av > peak) peak = av; if (bv > peak) peak = bv;
  }
  if (peak > 1e-5) {
    const g = target / peak;
    for (let i = 0; i < left.length; i++) {
      let a = left[i] * g, b = right[i] * g;
      if (a > target) a = target; else if (a < -target) a = -target;
      if (b > target) b = target; else if (b < -target) b = -target;
      left[i] = a; right[i] = b;
    }
  }
}

function handleSeparate(msg) {
  const leftIn = msg.channels && msg.channels[0];
  const rightIn = msg.channels && msg.channels[1];
  if (!(leftIn instanceof Float32Array) || !(rightIn instanceof Float32Array) || !leftIn.length) {
    post({ type: 'error', message: 'Audio channels missing.' });
    return;
  }
  const n = Math.min(leftIn.length, rightIn.length);
  const L = new Float32Array(n), R = new Float32Array(n);
  L.set(leftIn.subarray(0, n)); R.set(rightIn.subarray(0, n));
  const N = FFT_N, HOP = FFT_HOP, pad = N / 2, half = N / 2;
  const total = n + 2 * pad;
  const frames = Math.floor((total - N) / HOP) + 1;
  const win = new Float32Array(N), norm = new Float32Array(total);
  for (let i = 0; i < N; i++) win[i] = HANN[i];
  const outV = new Float32Array(total), outNorm = new Float32Array(total);
  const aInL = new Float32Array(N), aInR = new Float32Array(N);
  const LRe = new Float32Array(N), LIm = new Float32Array(N), RRe = new Float32Array(N), RIm = new Float32Array(N);
  const VRe = new Float32Array(N), VIm = new Float32Array(N);
  const workRe = new Float32Array(N), workIm = new Float32Array(N);
  const rawGain = new Float32Array(half + 1);
  const holdGain = new Float32Array(half + 1), prevGain = new Float32Array(half + 1);
  post({ type: 'progress', stage: 'preparing-engine', fraction: 0 });
  post({ type: 'progress', stage: 'demixing-start', fraction: 0 });
  let lastPostFrame = -1;
  for (let f = 0; f < frames; f++) {
    const start = f * HOP;
    for (let i = 0; i < N; i++) {
      const si = start + i - pad;
      const w = HANN[i];
      const l = si >= 0 && si < n ? L[si] : 0;
      const r = si >= 0 && si < n ? R[si] : 0;
      aInL[i] = l * w; aInR[i] = r * w;
      norm[start + i] += w * w;
    }
    fftTwoReal(aInL, aInR, LRe, LIm, RRe, RIm, workRe, workIm);
    for (let k = 0; k <= half; k++) {
      const lr = LRe[k], li = LIm[k], rr = RRe[k], ri = RIm[k];
      const lm = Math.sqrt(lr * lr + li * li), rm = Math.sqrt(rr * rr + ri * ri);
      const mr = 0.5 * (lr + rr), mi = 0.5 * (li + ri);
      const mmag = Math.sqrt(mr * mr + mi * mi);
      const crossRe = lr * rr + li * ri;
      const centerRatio = mmag > 1e-9 ? Math.sqrt(Math.max(0, crossRe)) / (mmag + 1e-9) : 0;
      const coh = crossRe > 0 ? Math.min(1, crossRe / (lm * rm + 1e-9)) : 0;
      const bal = Math.min(lm, rm) / (Math.max(lm, rm) + 1e-9);
      const conf = Math.min(1, 0.82 * centerRatio + 0.18 * Math.sqrt(coh)) * Math.min(1, 0.18 + 0.82 * bal);
      const hz = k * SR / N;
      rawGain[k] = Math.max(0, Math.min(1, conf * vocalWeight(hz)));
    }
    for (let k = 0; k <= half; k++) {
      const k1 = k > 0 ? k - 1 : 0, k2 = k > 1 ? k - 2 : 0;
      const k3 = k < half ? k + 1 : half, k4 = k < half - 1 ? k + 2 : half;
      let g = rawGain[k];
      g = Math.max(g, 0.68 * rawGain[k1], 0.42 * rawGain[k2], 0.68 * rawGain[k3], 0.42 * rawGain[k4], 0.55 * prevGain[k], 0.84 * holdGain[k]);
      if (g > 1) g = 1;
      holdGain[k] = g; prevGain[k] = rawGain[k];
      const gain = Math.min(1, Math.pow(g, 0.90) * 1.06);
      const lr = LRe[k], li = LIm[k], rr = RRe[k], ri = RIm[k];
      const mr = 0.5 * (lr + rr), mi = 0.5 * (li + ri);
      let vr = mr * gain, vi = mi * gain;
      if (k === 0 || k === half) vi = 0;
      VRe[k] = vr; VIm[k] = vi;
      const nk = (N - k) & (N - 1);
      if (nk !== k) { VRe[nk] = vr; VIm[nk] = -vi; }
    }
    fftComplex(VRe, VIm, true);
    for (let i = 0; i < N; i++) {
      const oi = start + i;
      const h = HANN[i];
      outV[oi] += VRe[i] * h;
      outNorm[oi] += h * h;
    }
    const pctStep = Math.max(1, frames >> 5);
    if (lastPostFrame < 0 || f - lastPostFrame >= pctStep || f === frames - 1) {
      lastPostFrame = f;
      post({ type: 'progress', stage: 'demixing', fraction: (f + 1) / frames });
    }
  }
  const vocal = new Float32Array(n);
  for (let i = 0; i < n; i++) {
    const oi = i + pad, nv = outNorm[oi];
    vocal[i] = nv > 1e-6 ? outV[oi] / nv : 0;
  }
  post({ type: 'progress', stage: 'cleanup', fraction: 1 });
  /* Clean vocal: 4th-order 95Hz high-pass removes rumble/bass bleed. */
  const vox = highpass(highpass(vocal, SR, 95), SR, 95);
  /* Music = original mix - extracted center vocal (phase-exact, BEFORE the vocal-stem high-pass);
   * Side stereo width, bass and air/cymbals stay intact. */
  const mL = new Float32Array(n), mR = new Float32Array(n);
  for (let i = 0; i < n; i++) {
    let v = vocal[i];
    if (!Number.isFinite(v)) v = 0;
    let l = L[i] - v, r = R[i] - v;
    if (!Number.isFinite(l)) l = 0; if (!Number.isFinite(r)) r = 0;
    mL[i] = l; mR[i] = r;
  }
  const vL = vox.slice(), vR = vox.slice();
  cleanNormalize(vL, vR, TARGET_PEAK);
  cleanNormalize(mL, mR, TARGET_PEAK);
  const transfer = [vL.buffer, vR.buffer, mL.buffer, mR.buffer];
  post({
    type: 'result', sampleRate: SR, frames: n, engine: 'quick',
    vocals: { left: vL.buffer, right: vR.buffer },
    music: { left: mL.buffer, right: mR.buffer }
  }, transfer);
  post({ type: 'progress', stage: 'done', fraction: 1 });
}

let chain = Promise.resolve();
self.onmessage = function (ev) {
  const msg = ev.data || {};
  if (msg.type === 'warmup') post({ type: 'warmup-done' });
  else if (msg.type === 'separate') chain = chain.then(function () { try { handleSeparate(msg); } catch (e) { post({ type: 'error', message: e && e.message ? e.message : String(e) }); } });
  else if (msg.type === 'ping') post({ type: 'pong' });
};
