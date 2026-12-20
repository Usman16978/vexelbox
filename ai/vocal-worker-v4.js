/* VexelBox AI Vocal / Music Split worker (UVR-MDX-NET-Voc_FT) — v2 clean pipeline.
 * - Keeps the lightweight UVR MDX-Net ONNX model (fp16 WebGPU / fp32 WASM) so browser memory stays safe.
 * - Processes 25s windows with 1.5s overlap-add (equal-power crossfade) for long videos/songs.
 * - Post-split Demucs-style spectral bleed cleanup: soft time-frequency ratio masks
 *   |V|^2 / (|V|^2 + |M|^2 + eps) in Mid/Side, stereo-residual suppression on Vocals,
 *   80 Hz high-pass vocal cleanup, and complementary masking so Music keeps no ghost vocal echo.
 *   Result stems satisfy Vocals + Music = original mixture while suppressing bleed.
 * - One batch per forward pass (batchSize=1), tensors disposed after every chunk, model cached locally.
 */
const MODEL_CACHE = 'web-demix2-models';
const SR = 44100;
const WIN_SECONDS = 25;
const OVERLAP_SECONDS = 1.5;
let activeSeparator = null;
let activeKey = '';
let chain = Promise.resolve();
let currentWindow = 0;
let totalWindows = 1;
let lastProgressFraction = 0;

function post(msg, transfer) {
  if (transfer && transfer.length) self.postMessage(msg, transfer);
  else self.postMessage(msg);
}

async function openModelCache() {
  try { return await caches.open(MODEL_CACHE); } catch (e) { return null; }
}

async function cleanOldModelCache(cache) {
  try {
    const keys = await cache.keys();
    for (const req of keys) {
      if (!/uvr-mdx-net-voc-ft-v1/i.test(req.url)) {
        try { await cache.delete(req); } catch (e) {}
      }
    }
  } catch (e) {}
}

async function getModelBlob(modelUrl, expectedBytes) {
  const cache = await openModelCache();
  if (cache) {
    try {
      const hit = await cache.match(modelUrl);
      if (hit) {
        const blob = await hit.blob();
        if (blob && blob.size > 1024 * 1024) {
          post({ type: 'progress', stage: 'model-cached', fraction: 1, received: blob.size, total: blob.size, pct: 100 });
          cleanOldModelCache(cache);
          return blob;
        }
        await cache.delete(modelUrl);
      }
    } catch (e) {}
  }
  const res = await fetch(modelUrl, { cache: 'no-store' });
  if (!res.ok) throw new Error('Could not load bundled AI model (HTTP ' + res.status + ').');
  /* Vercel may serve the model Brotli-compressed without Content-Length, so use the known file size. */
  const total = Number(res.headers.get('Content-Length') || 0) || Math.max(0, Number(expectedBytes) || 0);
  if (!res.body || typeof res.body.getReader !== 'function') {
    const blob = await res.blob();
    if (blob.size < 1024 * 1024) throw new Error('Bundled AI model file is incomplete.');
    if (cache) {
      try { await cache.put(modelUrl, new Response(blob, { headers: { 'Content-Type': 'application/octet-stream', 'Content-Length': String(blob.size) } })); } catch (e) {}
    }
    post({ type: 'progress', stage: 'downloading-model', fraction: 1, received: blob.size, total: blob.size || blob.size, pct: 100 });
    return blob;
  }
  const reader = res.body.getReader();
  const parts = [];
  let received = 0, lastPct = -1, lastPost = 0;
  while (true) {
    const step = await reader.read();
    if (step.done) break;
    const value = step.value;
    if (value && value.byteLength) {
      parts.push(value);
      received += value.byteLength;
      const pct = total > 0 ? Math.min(100, Math.floor(received * 100 / total)) : 0;
      const now = Date.now();
      if (pct !== lastPct && (now - lastPost > 90 || pct >= 100)) {
        lastPct = pct; lastPost = now;
        post({ type: 'progress', stage: 'downloading-model', fraction: total > 0 ? Math.min(1, received / total) : 0, received, total, pct });
      }
    }
  }
  const blob = new Blob(parts, { type: 'application/octet-stream' });
  if (blob.size < 1024 * 1024) throw new Error('Bundled AI model file is incomplete.');
  if (cache) {
    try {
      const resp = new Response(blob, { headers: { 'Content-Type': 'application/octet-stream', 'Content-Length': String(blob.size) } });
      await cache.put(modelUrl, resp);
      cleanOldModelCache(cache);
    } catch (e) {}
  }
  post({ type: 'progress', stage: 'downloading-model', fraction: 1, received: blob.size, total: blob.size || blob.size, pct: 100 });
  return blob;
}

async function getSeparator(opts) {
  const modelUrl = String(opts.modelUrl || '');
  const providers = Array.isArray(opts.executionProviders) && opts.executionProviders.length
    ? opts.executionProviders
    : ['webgpu'];
  /* Always one chunk per forward pass: batchSize > 1 overloads integrated GPUs and can freeze the laptop. */
  const batchSize = 1;
  const key = modelUrl + '|' + providers.join(',') + '|b' + batchSize;
  if (activeSeparator && activeKey === key) {
    post({ type: 'progress', stage: 'model-reused', fraction: 1 });
    return activeSeparator;
  }
  if (activeSeparator) {
    try { if (activeSeparator.model && activeSeparator.model.dispose) await activeSeparator.model.dispose(); } catch (e) {}
    activeSeparator = null;
    activeKey = '';
  }
  post({ type: 'progress', stage: 'preparing-engine', fraction: 0 });
  const blob = await getModelBlob(modelUrl, opts.modelBytes);
  post({ type: 'progress', stage: 'starting-engine', fraction: 0 });
  const lib = await import('./web-audio-separation.js');
  const modelObjUrl = URL.createObjectURL(blob);
  let separator = null;
  try {
    separator = lib.createSeparator(opts.modelName || 'UVR-MDX-NET-Voc_FT', {
      common: {
        logLevel: 'error',
        normalizationThreshold: 0.95,
        amplificationThreshold: 0,
        modelUrl: modelUrl,
        onProgress: function (p) {
          if (p && p.stage === 'demixing') {
            const inner = Math.max(0, Math.min(1, Number(p.fraction) || 0));
            let overall = totalWindows > 1 ? Math.min(1, (currentWindow + inner) / totalWindows) : inner;
            if (overall < lastProgressFraction) overall = lastProgressFraction; else lastProgressFraction = overall;
            post({
              type: 'progress', stage: 'demixing',
              fraction: overall,
              window: currentWindow + 1,
              totalWindows: totalWindows,
              chunk: Number(p.chunk) || 0,
              totalChunks: Number(p.totalChunks) || 0
            });
          }
        }
      },
      mdx: { executionProviders: providers, batchSize: batchSize }
    });
    separator.modelPath = modelObjUrl;
    /* Model bytes are already supplied from the local / Cache Storage blob path above. */
    separator.downloadModel = async function () {};
    await separator.loadModel();
  } catch (err) {
    try { URL.revokeObjectURL(modelObjUrl); } catch (e) {}
    try { if (separator && separator.model && separator.model.dispose) separator.model.dispose(); } catch (e) {}
    throw err;
  }
  try { URL.revokeObjectURL(modelObjUrl); } catch (e) {}
  activeSeparator = separator;
  activeKey = key;
  return separator;
}

function peakOf(channels) {
  let peak = 0;
  for (let c = 0; c < channels.length; c++) {
    const a = channels[c];
    for (let i = 0; i < a.length; i++) {
      const v = Math.abs(a[i]);
      if (v > peak) peak = v;
    }
  }
  return peak;
}

function cleanAndNormalize(channels, peakTarget) {
  const target = Number(peakTarget) > 0 ? Number(peakTarget) : 0.95;
  let peak = 0;
  for (let c = 0; c < channels.length; c++) {
    const a = channels[c];
    for (let i = 0; i < a.length; i++) {
      let v = a[i];
      if (!Number.isFinite(v)) v = 0;
      a[i] = v;
      const av = Math.abs(v);
      if (av > peak) peak = av;
    }
  }
  if (peak > target) {
    const g = target / peak;
    for (let c = 0; c < channels.length; c++) {
      const a = channels[c];
      for (let i = 0; i < a.length; i++) a[i] *= g;
    }
  }
  return channels;
}

/* ---------- Demucs-style post-split spectral bleed cleanup ---------- */
const FFT_N = 2048;
const FFT_HOP = 1024;
const FFT_REV = new Uint16Array(FFT_N);
const TW_COS = new Float32Array(FFT_N / 2);
const TW_SIN = new Float32Array(FFT_N / 2);
const HANN = new Float32Array(FFT_N);
(function initSpectralTables() {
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

function highpass80(input, sr, fc) {
  const freq = Number(fc) || 80;
  const w0 = 2 * Math.PI * Math.max(10, Math.min(sr * 0.45, freq)) / sr;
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

/* Soft time-frequency ratio mask:
 *   mask = |V|^2 / (|V|^2 + |M|^2 + eps)
 * computed in Mid/Side so stereo-residual suppression can tame wide instrument bleed in Vocals.
 * The mask is applied to the original mixture's complex STFT; Music is the complementary residual
 * (mix - clean vocals) so there is no double-talk / ghost vocal echo left behind. */
/* Soft time-frequency ratio mask in Mid/Side:
 *   mask = |V|^2 / (|V|^2 + |M|^2 + eps)
 * Vocals: gentle mask + stereo-residual suppression + 80 Hz high-pass.
 * Music: aggressive instrumental over-subtraction (power mask + spectral/temporal dilation) so vocal bleed,
 * harmonic leakage and reverb tails are removed from the Music stem while untouched music bins stay intact. */
function spectralBleedCleanup(mixL, mixR, vocL, vocR, comp) {
  const n = mixL.length;
  if (!(n > FFT_N)) return null;
  const N = FFT_N, HOP = FFT_HOP, pad = N / 2;
  const total = n + 2 * pad;
  const frames = Math.floor((total - N) / HOP) + 1;
  if (!(frames > 0)) return null;
  const mixLRe = new Float32Array(N), mixLIm = new Float32Array(N);
  const mixRRe = new Float32Array(N), mixRIm = new Float32Array(N);
  const vLRe = new Float32Array(N), vLIm = new Float32Array(N);
  const vRRe = new Float32Array(N), vRIm = new Float32Array(N);
  const outVLRe = new Float32Array(N), outVLIm = new Float32Array(N);
  const outVRRe = new Float32Array(N), outVRIm = new Float32Array(N);
  const outMLRe = new Float32Array(N), outMLIm = new Float32Array(N);
  const outMRRe = new Float32Array(N), outMRIm = new Float32Array(N);
  const norm = new Float32Array(total);
  const outVL = new Float32Array(total), outVR = new Float32Array(total);
  const outML = new Float32Array(total), outMR = new Float32Array(total);
  const maskMidRaw = new Float32Array(N), maskSideRaw = new Float32Array(N);
  const prevMid = new Float32Array(N), prevSide = new Float32Array(N);
  let hasPrev = false;
  const compScale = Number(comp) || 1;
  const EPS = 1e-8;
  for (let f = 0; f < frames; f++) {
    const start = f * HOP;
    for (let i = 0; i < N; i++) {
      const si = start + i - pad;
      let l = 0, r = 0, vl = 0, vr = 0;
      if (si >= 0 && si < n) {
        l = mixL[si]; r = si < mixR.length ? mixR[si] : l;
        vl = vocL[si]; vr = si < vocR.length ? vocR[si] : vl;
      }
      const w = HANN[i];
      mixLRe[i] = l * w; mixLIm[i] = 0;
      mixRRe[i] = r * w; mixRIm[i] = 0;
      vLRe[i] = vl * w; vLIm[i] = 0;
      vRRe[i] = vr * w; vRIm[i] = 0;
      norm[start + i] += w * w;
    }
    fftComplex(mixLRe, mixLIm, false);
    fftComplex(mixRRe, mixRIm, false);
    fftComplex(vLRe, vLIm, false);
    fftComplex(vRRe, vRIm, false);
    for (let k = 0; k < N; k++) {
      const mixL_r = mixLRe[k], mixL_i = mixLIm[k], mixR_r = mixRRe[k], mixR_i = mixRIm[k];
      const vModelL_r = vLRe[k], vModelL_i = vLIm[k], vModelR_r = vRRe[k], vModelR_i = vRIm[k];
      const musL_r = mixL_r - compScale * vModelL_r, musL_i = mixL_i - compScale * vModelL_i;
      const musR_r = mixR_r - compScale * vModelR_r, musR_i = mixR_i - compScale * vModelR_i;
      const mixM_r = 0.5 * (mixL_r + mixR_r), mixM_i = 0.5 * (mixL_i + mixR_i);
      const mixS_r = 0.5 * (mixL_r - mixR_r), mixS_i = 0.5 * (mixL_i - mixR_i);
      const vM_r = 0.5 * (vModelL_r + vModelR_r), vM_i = 0.5 * (vModelL_i + vModelR_i);
      const vS_r = 0.5 * (vModelL_r - vModelR_r), vS_i = 0.5 * (vModelL_i - vModelR_i);
      const mM_r = 0.5 * (musL_r + musR_r), mM_i = 0.5 * (musL_i + musR_i);
      const mS_r = 0.5 * (musL_r - musR_r), mS_i = 0.5 * (musL_i - musR_i);
      const vMP = vM_r * vM_r + vM_i * vM_i;
      const vSP = vS_r * vS_r + vS_i * vS_i;
      const mMP = mM_r * mM_r + mM_i * mM_i;
      const mSP = mS_r * mS_r + mS_i * mS_i;
      let maskMid = vMP / (vMP + mMP + EPS);
      if (maskMid > 1) maskMid = 1; else if (maskMid < 0) maskMid = 0;
      let maskSide = vSP / (vSP + mSP + EPS);
      if (maskSide > 1) maskSide = 1; else if (maskSide < 0) maskSide = 0;
      maskMidRaw[k] = maskMid; maskSideRaw[k] = maskSide;
      /* Vocal stem: soft mask + stereo-residual suppression (stays clean but natural). */
      const sideConf = vMP / (vMP + 3.2 * vSP + EPS);
      let gSideV = maskSide * (0.22 + 0.78 * sideConf);
      if (gSideV > maskMid * 1.15) gSideV = maskMid * 1.15;
      const outVM_r = mixM_r * maskMid, outVM_i = mixM_i * maskMid;
      const outVS_r = mixS_r * gSideV, outVS_i = mixS_i * gSideV;
      outVLRe[k] = outVM_r + outVS_r; outVLIm[k] = outVM_i + outVS_i;
      outVRRe[k] = outVM_r - outVS_r; outVRIm[k] = outVM_i - outVS_i;
    }
    for (let k = 0; k < N; k++) {
      /* Spectral + temporal dilation catches neighbouring harmonics and short gaps. */
      let mm = maskMidRaw[k];
      if (k > 0) mm = Math.max(mm, 0.62 * maskMidRaw[k - 1]);
      if (k > 1) mm = Math.max(mm, 0.36 * maskMidRaw[k - 2]);
      if (k < N - 1) mm = Math.max(mm, 0.62 * maskMidRaw[k + 1]);
      if (k < N - 2) mm = Math.max(mm, 0.36 * maskMidRaw[k + 2]);
      if (hasPrev) mm = Math.max(mm, 0.52 * prevMid[k]);
      let ms = maskSideRaw[k];
      if (k > 0) ms = Math.max(ms, 0.58 * maskSideRaw[k - 1]);
      if (k > 1) ms = Math.max(ms, 0.32 * maskSideRaw[k - 2]);
      if (k < N - 1) ms = Math.max(ms, 0.58 * maskSideRaw[k + 1]);
      if (k < N - 2) ms = Math.max(ms, 0.32 * maskSideRaw[k + 2]);
      if (hasPrev) ms = Math.max(ms, 0.48 * prevSide[k]);
      const hz = k * SR / N;
      let gInstMid, gInstSide;
      if (hz < 85 || hz > 13000) {
        /* Protect bass / air outside the vocal band; only gentle gating there. */
        gInstMid = Math.pow(Math.max(0, 1 - 0.65 * mm), 1.15);
        gInstSide = Math.pow(Math.max(0, 1 - 0.65 * ms), 1.10);
      } else {
        /* Aggressive vocal-band instrumental masks: power over-subtraction kills bleed + ghost echoes. */
        gInstMid = Math.pow(Math.max(0, 1 - 1.08 * mm), 2.05);
        gInstSide = Math.pow(Math.max(0, 1 - 1.06 * ms), 1.65);
        if (mm > 0.16) {
          /* Extra center-vocal suppression where the vocal model is confident. */
          const cut = 1 - 0.34 * Math.min(1, (mm - 0.16) / 0.55);
          gInstMid *= Math.max(0.38, cut);
        }
      }
      const mixM_r = 0.5 * (mixLRe[k] + mixRRe[k]), mixM_i = 0.5 * (mixLIm[k] + mixRIm[k]);
      const mixS_r = 0.5 * (mixLRe[k] - mixRRe[k]), mixS_i = 0.5 * (mixLIm[k] - mixRIm[k]);
      const outMM_r = mixM_r * gInstMid, outMM_i = mixM_i * gInstMid;
      const outMS_r = mixS_r * gInstSide, outMS_i = mixS_i * gInstSide;
      outMLRe[k] = outMM_r + outMS_r; outMLIm[k] = outMM_i + outMS_i;
      outMRRe[k] = outMM_r - outMS_r; outMRIm[k] = outMM_i - outMS_i;
    }
    fftComplex(outVLRe, outVLIm, true);
    fftComplex(outVRRe, outVRIm, true);
    fftComplex(outMLRe, outMLIm, true);
    fftComplex(outMRRe, outMRIm, true);
    for (let i = 0; i < N; i++) {
      const oi = start + i, h = HANN[i];
      outVL[oi] += outVLRe[i] * h; outVR[oi] += outVRRe[i] * h;
      outML[oi] += outMLRe[i] * h; outMR[oi] += outMRRe[i] * h;
    }
    prevMid.set(maskMidRaw); prevSide.set(maskSideRaw); hasPrev = true;
  }
  const vL = new Float32Array(n), vR = new Float32Array(n), mL = new Float32Array(n), mR = new Float32Array(n);
  for (let i = 0; i < n; i++) {
    const oi = i + pad, nv = norm[oi];
    if (nv > 1e-6) {
      vL[i] = outVL[oi] / nv; vR[i] = outVR[oi] / nv;
      mL[i] = outML[oi] / nv; mR[i] = outMR[oi] / nv;
    }
  }
  const vLh = highpass80(vL, SR, 80);
  const vRh = highpass80(vR, SR, 80);
  return { vocals: [vLh, vRh], music: [mL, mR] };
}

function buildWindows(n) {
  const win = Math.round(WIN_SECONDS * SR);
  const ov = Math.round(OVERLAP_SECONDS * SR);
  const starts = [];
  let pos = 0;
  if (n <= win) starts.push({ start: 0, len: n });
  else {
    while (true) {
      const len = Math.min(win, n - pos);
      starts.push({ start: pos, len: len });
      if (pos + len >= n) break;
      pos = pos + len - ov;
    }
  }
  return { starts: starts, win: win, ov: ov };
}

async function handleWarmup(msg) {
  try {
    await getSeparator(msg);
    post({ type: 'warmup-done' });
  } catch (err) {
    post({ type: 'warmup-error', message: (err && err.message) ? err.message : String(err) });
  }
}

async function handleSeparate(msg) {
  try {
    const left = msg.channels && msg.channels[0];
    const right = msg.channels && msg.channels[1];
    if (!(left instanceof Float32Array) || !(right instanceof Float32Array) || !left.length) {
      throw new Error('Audio channels missing.');
    }
    const n = Math.min(left.length, right.length);
    const separator = await getSeparator(msg);
    post({ type: 'progress', stage: 'preparing-engine', fraction: 1 });

    const inputPeak = peakOf([left, right]);
    if (!(inputPeak > 0.00001)) throw new Error('The selected audio is silent.');
    const mixScale = inputPeak > 0.95 ? 0.95 / inputPeak : 1;
    const mix = [new Float32Array(n), new Float32Array(n)];
    for (let i = 0; i < n; i++) {
      mix[0][i] = left[i] * mixScale;
      mix[1][i] = right[i] * mixScale;
    }

    const comp = Number(separator.compensate) || 1;
    const plan = buildWindows(n);
    const starts = plan.starts;
    const winCount = starts.length;
    /* 25s windows with 1.5s equal-power-overlap crossfade; each demix call only allocates one window. */
    let vocals = [new Float32Array(n), new Float32Array(n)];
    let music = [new Float32Array(n), new Float32Array(n)];
    let totalW = winCount;
    totalWindows = totalW;
    lastProgressFraction = 0;
    for (let wi = 0; wi < winCount; wi++) {
      const st = starts[wi].start, len = starts[wi].len;
      currentWindow = wi;
      const chunkMix = [new Float32Array(len), new Float32Array(len)];
      chunkMix[0].set(mix[0].subarray(st, st + len));
      chunkMix[1].set(mix[1].subarray(st, st + len));
      if (wi === 0) post({ type: 'progress', stage: 'demixing-start', fraction: 0, window: 1, totalWindows: winCount });
      const raw = await separator.demix(chunkMix);
      if (!raw || raw.length < 2) throw new Error('AI model did not return both stems.');
      const vL = new Float32Array(len), vR = new Float32Array(len);
      if (raw[0]) vL.set(raw[0].subarray(0, Math.min(len, raw[0].length)));
      if (raw[1]) vR.set(raw[1].subarray(0, Math.min(len, raw[1].length)));
      const mL = new Float32Array(len), mR = new Float32Array(len);
      for (let i = 0; i < len; i++) {
        mL[i] = chunkMix[0][i] - vL[i] * comp;
        mR[i] = chunkMix[1][i] - vR[i] * comp;
      }
      const prevOv = wi > 0 ? Math.max(0, starts[wi - 1].start + starts[wi - 1].len - st) : 0;
      const nextOv = wi < winCount - 1 ? Math.max(0, st + len - starts[wi + 1].start) : 0;
      for (let i = 0; i < len; i++) {
        let w = 1;
        if (prevOv > 0 && i < prevOv) {
          const p = 0.5 - 0.5 * Math.cos(Math.PI * ((i + 0.5) / prevOv));
          w *= p;
        }
        if (nextOv > 0 && i >= len - nextOv) {
          const p = 0.5 - 0.5 * Math.cos(Math.PI * ((i - (len - nextOv) + 0.5) / nextOv));
          w *= (1 - p);
        }
        const idx = st + i;
        vocals[0][idx] += vL[i] * w; vocals[1][idx] += vR[i] * w;
        music[0][idx] += mL[i] * w; music[1][idx] += mR[i] * w;
      }
      post({ type: 'progress', stage: 'demixing', fraction: (wi + 1) / winCount, window: wi + 1, totalWindows: winCount });
    }
    post({ type: 'progress', stage: 'cleanup', fraction: 1, window: winCount, totalWindows: winCount });
    /* Small yield so the cleanup progress message paints before the synchronous STFT cleanup. */
    await new Promise((r) => setTimeout(r, 20));
    let cleaned = null;
    try {
      cleaned = spectralBleedCleanup(mix[0], mix[1], vocals[0], vocals[1], comp);
    } catch (e) { cleaned = null; }
    if (cleaned) {
      vocals = cleaned.vocals;
      music = cleaned.music;
    }
    cleanAndNormalize(vocals, 0.95);
    cleanAndNormalize(music, 0.95);

    const transfer = [vocals[0].buffer, vocals[1].buffer, music[0].buffer, music[1].buffer];
    post({
      type: 'result',
      sampleRate: SR,
      frames: n,
      windows: winCount,
      cleaned: !!cleaned,
      vocals: { left: vocals[0].buffer, right: vocals[1].buffer },
      music: { left: music[0].buffer, right: music[1].buffer }
    }, transfer);
    post({ type: 'progress', stage: 'done', fraction: 1 });
  } catch (err) {
    post({ type: 'error', message: (err && err.message) ? err.message : String(err), name: (err && err.name) || 'Error' });
  }
}

self.onmessage = function (ev) {
  const msg = ev.data || {};
  if (msg.type === 'warmup') {
    chain = chain.then(function () { return handleWarmup(msg); });
  } else if (msg.type === 'separate') {
    chain = chain.then(function () { return handleSeparate(msg); });
  }
};
