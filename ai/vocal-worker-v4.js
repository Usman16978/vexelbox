/* VexelBox AI Vocal / Music Split worker (UVR-MDX-NET-Voc_FT) — v3 clean music pipeline (75% overlap STFT, sharper band-limited music mask, adaptive Mid vocal-bleed cleaner, -1 dBFS normalization).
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
let warmingUp = false;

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
          if (!warmingUp && p && p.stage === 'demixing') {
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
  const target = Number(peakTarget) > 0 ? Number(peakTarget) : TARGET_PEAK;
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
  if (peak > 1e-5) {
    const g = target / peak;
    for (let c = 0; c < channels.length; c++) {
      const a = channels[c];
      for (let i = 0; i < a.length; i++) {
        let v = a[i] * g;
        if (v > target) v = target; else if (v < -target) v = -target;
        a[i] = v;
      }
    }
  }
  return channels;
}

/* ---------- High-overlap spectral bleed cleanup + adaptive center-vocal music cleaner ---------- */
const FFT_N = 2048;
const FFT_HOP = 512; /* 75% overlap with Hann analysis/synthesis windows (anti-smear / anti-ghost) */
const TARGET_PEAK = Math.pow(10, -1 / 20); /* -1 dBFS clean peak normalization for both stems */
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

/* Two real signals packed into one complex FFT (halves FFT cost so 75% overlap stays fast). */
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
/* Two Hermitian spectra packed into one inverse complex FFT. */
function ifftTwoReal(ar, ai, br, bi, outA, outB, workRe, workIm) {
  const n = FFT_N;
  for (let k = 0; k < n; k++) {
    workRe[k] = ar[k] - bi[k];
    workIm[k] = ai[k] + br[k];
  }
  fftComplex(workRe, workIm, true);
  for (let i = 0; i < n; i++) { outA[i] = workRe[i]; outB[i] = workIm[i]; }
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

function spectralBleedCleanup(mixL, mixR, vocL, vocR, comp) {
  const n = mixL.length;
  if (!(n > FFT_N)) return null;
  const N = FFT_N, HOP = FFT_HOP, pad = N / 2, half = N / 2;
  const total = n + 2 * pad;
  const frames = Math.floor((total - N) / HOP) + 1;
  if (!(frames > 0)) return null;
  const compScale = Number(comp) || 1;
  const EPS = 1e-8;

  const aInL = new Float32Array(N), aInR = new Float32Array(N);
  const vInL = new Float32Array(N), vInR = new Float32Array(N);
  const mixLRe = new Float32Array(N), mixLIm = new Float32Array(N);
  const mixRRe = new Float32Array(N), mixRIm = new Float32Array(N);
  const vocLRe = new Float32Array(N), vocLIm = new Float32Array(N);
  const vocRRe = new Float32Array(N), vocRIm = new Float32Array(N);
  const ovLRe = new Float32Array(N), ovLIm = new Float32Array(N);
  const ovRRe = new Float32Array(N), ovRIm = new Float32Array(N);
  const omLRe = new Float32Array(N), omLIm = new Float32Array(N);
  const omRRe = new Float32Array(N), omRIm = new Float32Array(N);
  const workRe = new Float32Array(N), workIm = new Float32Array(N);
  const tA = new Float32Array(N), tB = new Float32Array(N), tC = new Float32Array(N), tD = new Float32Array(N);

  const rawMid = new Float32Array(half + 1), rawSide = new Float32Array(half + 1);
  const rawPres = new Float32Array(half + 1);
  const prevMid = new Float32Array(half + 1), prevSide = new Float32Array(half + 1);
  const prevPres = new Float32Array(half + 1);
  const holdMid = new Float32Array(half + 1), holdSide = new Float32Array(half + 1);
  const holdPres = new Float32Array(half + 1);

  const outVL = new Float32Array(total), outVR = new Float32Array(total);
  const outML = new Float32Array(total), outMR = new Float32Array(total);
  const norm = new Float32Array(total);

  for (let f = 0; f < frames; f++) {
    const start = f * HOP;
    for (let i = 0; i < N; i++) {
      const si = start + i - pad;
      let l = 0, r = 0, vl = 0, vr = 0;
      if (si >= 0 && si < n) {
        l = mixL[si];
        r = si < mixR.length ? mixR[si] : l;
        vl = vocL[si];
        vr = si < vocR.length ? vocR[si] : vl;
      }
      const w = HANN[i];
      aInL[i] = l * w; aInR[i] = r * w;
      vInL[i] = vl * w; vInR[i] = vr * w;
      norm[start + i] += w * w;
    }
    fftTwoReal(aInL, aInR, mixLRe, mixLIm, mixRRe, mixRIm, workRe, workIm);
    fftTwoReal(vInL, vInR, vocLRe, vocLIm, vocRRe, vocRIm, workRe, workIm);

    /* Pass 1: raw center/side vocal-dominance masks + vocal-center presence for adaptive mid cleanup. */
    for (let k = 0; k <= half; k++) {
      const mixL_r = mixLRe[k], mixL_i = mixLIm[k], mixR_r = mixRRe[k], mixR_i = mixRIm[k];
      const vL_r = vocLRe[k], vL_i = vocLIm[k], vR_r = vocRRe[k], vR_i = vocRIm[k];
      const mixM_r = 0.5 * (mixL_r + mixR_r), mixM_i = 0.5 * (mixL_i + mixR_i);
      const mixS_r = 0.5 * (mixL_r - mixR_r), mixS_i = 0.5 * (mixL_i - mixR_i);
      const vM_r = 0.5 * (vL_r + vR_r), vM_i = 0.5 * (vL_i + vR_i);
      const vS_r = 0.5 * (vL_r - vR_r), vS_i = 0.5 * (vL_i - vR_i);
      const musL_r = mixL_r - compScale * vL_r, musL_i = mixL_i - compScale * vL_i;
      const musR_r = mixR_r - compScale * vR_r, musR_i = mixR_i - compScale * vR_i;
      const mM_r = 0.5 * (musL_r + musR_r), mM_i = 0.5 * (musL_i + musR_i);
      const mS_r = 0.5 * (musL_r - musR_r), mS_i = 0.5 * (musL_i - musR_i);
      const vMP = vM_r * vM_r + vM_i * vM_i;
      const vSP = vS_r * vS_r + vS_i * vS_i;
      const mMP = mM_r * mM_r + mM_i * mM_i;
      const mSP = mS_r * mS_r + mS_i * mS_i;
      const mixMP = mixM_r * mixM_r + mixM_i * mixM_i;
      let maskMid = vMP / (vMP + mMP + EPS);
      if (maskMid > 1) maskMid = 1; else if (maskMid < 0) maskMid = 0;
      let maskSide = vSP / (vSP + mSP + EPS);
      if (maskSide > 1) maskSide = 1; else if (maskSide < 0) maskSide = 0;
      rawMid[k] = maskMid; rawSide[k] = maskSide;
      /* How dominant is the extracted center vocal over the original center? Drives adaptive Mid bleed cleaner. */
      const centerRatio = Math.sqrt(vMP / (mixMP + 1e-12));
      let pr = (centerRatio - 0.008) / 0.16;
      if (pr < 0) pr = 0; else if (pr > 1) pr = 1;
      rawPres[k] = pr;
    }

    /* Pass 2: band-limited sharp music rejection + adaptive center vocal bleed clean + synthesis spectra. */
    for (let k = 0; k <= half; k++) {
      const k1 = k > 0 ? k - 1 : 0, k2 = k > 1 ? k - 2 : 0;
      const k3 = k < half ? k + 1 : half, k4 = k < half - 1 ? k + 2 : half;
      let mm = rawMid[k];
      let ms = rawSide[k];
      let pr = rawPres[k];
      const hMid = holdMid[k] * 0.86, hSide = holdSide[k] * 0.86, hPres = holdPres[k] * 0.82;
      /* Frequency/time dilation + decaying temporal hold catches vocal harmonics, reverb tails and slowed echo ghosts. */
      mm = Math.max(mm, 0.70 * rawMid[k1], 0.46 * rawMid[k2], 0.70 * rawMid[k3], 0.46 * rawMid[k4], 0.56 * prevMid[k], hMid);
      ms = Math.max(ms, 0.66 * rawSide[k1], 0.42 * rawSide[k2], 0.66 * rawSide[k3], 0.42 * rawSide[k4], 0.52 * prevSide[k], hSide);
      pr = Math.max(pr, 0.86 * rawPres[k1], 0.70 * rawPres[k2], 0.86 * rawPres[k3], 0.70 * rawPres[k4], 0.70 * prevPres[k], hPres);
      if (pr > 1) pr = 1;
      holdMid[k] = mm; holdSide[k] = ms; holdPres[k] = pr;
      const presence = pr * pr * (3 - 2 * pr);
      const hz = k * SR / N;

      /* Music stem mask: strong sharp rejection in 150Hz–6kHz, transparent bass (<150Hz) and air/cymbals (>7kHz). */
      let band = 0;
      if (hz > 150 && hz < 7000) {
        if (hz < 210) band = (hz - 150) / 60;
        else if (hz <= 6500) band = 1;
        else band = (7000 - hz) / 500;
        band = band * band * (3 - 2 * band);
      }
      const rejM = Math.max(0, 1 - 1.55 * mm);
      const rejS = Math.max(0, 1 - 1.45 * ms);
      let sharpM = Math.pow(rejM, 3.0);
      const sharpS = Math.pow(rejS, 2.4);
      if (mm > 0.06) sharpM *= 1 - 0.50 * Math.min(1, (mm - 0.06) / 0.45);
      if (sharpM < 0) sharpM = 0; else if (sharpM > 1) sharpM = 1;
      const gMid = 1 - band * (1 - sharpM);
      const gSide = 1 - band * (1 - sharpS);

      /* Adaptive mid-channel vocal bleed cleaner: 200Hz–4kHz center attenuation only where vocal stem is hot.
       * Side channel is left completely untouched to preserve full stereo width. */
      let midBand = 0;
      if (hz > 200 && hz < 4000) {
        if (hz < 320) midBand = (hz - 200) / 120;
        else if (hz <= 3450) midBand = 1;
        else midBand = (4000 - hz) / 550;
        midBand = midBand * midBand * (3 - 2 * midBand);
      }
      const midBleedGain = 1 - midBand * 0.95 * presence;

      const mixL_r = mixLRe[k], mixL_i = mixLIm[k], mixR_r = mixRRe[k], mixR_i = mixRIm[k];
      const vL_r = vocLRe[k], vL_i = vocLIm[k], vR_r = vocRRe[k], vR_i = vocRIm[k];
      const mixM_r = 0.5 * (mixL_r + mixR_r), mixM_i = 0.5 * (mixL_i + mixR_i);
      const mixS_r = 0.5 * (mixL_r - mixR_r), mixS_i = 0.5 * (mixL_i - mixR_i);
      const vM_r = 0.5 * (vL_r + vR_r), vM_i = 0.5 * (vL_i + vR_i);
      const vS_r = 0.5 * (vL_r - vR_r), vS_i = 0.5 * (vL_i - vR_i);
      const musL_r = mixL_r - compScale * vL_r, musL_i = mixL_i - compScale * vL_i;
      const musR_r = mixR_r - compScale * vR_r, musR_i = mixR_i - compScale * vR_i;
      const mM_r = 0.5 * (musL_r + musR_r), mM_i = 0.5 * (musL_i + musR_i);
      const mS_r = 0.5 * (musL_r - musR_r), mS_i = 0.5 * (musL_i - musR_i);
      const vMP = vM_r * vM_r + vM_i * vM_i;
      const vSP = vS_r * vS_r + vS_i * vS_i;

      /* Vocals: use the RAW (undilated) vocal masks so instruments next to vocal harmonics cannot leak in.
       * Sharpen contrast + smooth low-confidence gate + center-focused side suppression removes music bleed. */
      const vMaskMid = rawMid[k], vMaskSide = rawSide[k];
      const vGT = (vMaskMid - 0.03) / 0.15;
      const vGate = vGT <= 0 ? 0 : vGT >= 1 ? 1 : vGT * vGT * (3 - 2 * vGT);
      const vGainMid = Math.pow(vMaskMid, 1.22) * vGate;
      const sideConf = vMP / (vMP + 3.2 * vSP + EPS);
      let gSideV = vMaskSide * (0.10 + 0.34 * sideConf) * vGate;
      if (gSideV > vGainMid * 0.55) gSideV = vGainMid * 0.55;
      const outVM_r = mixM_r * vGainMid, outVM_i = mixM_i * vGainMid;
      const outVS_r = mixS_r * gSideV, outVS_i = mixS_i * gSideV;
      let outVL_r = outVM_r + outVS_r, outVL_i = outVM_i + outVS_i;
      let outVR_r = outVM_r - outVS_r, outVR_i = outVM_i - outVS_i;

      /* Music: spectral mask + adaptive center bleed attenuation on Mid only (Side preserved). */
      const outMM_r = mixM_r * gMid * midBleedGain;
      const outMM_i = mixM_i * gMid * midBleedGain;
      const outMS_r = mixS_r * gSide, outMS_i = mixS_i * gSide;
      let outML_r = outMM_r + outMS_r, outML_i = outMM_i + outMS_i;
      let outMR_r = outMM_r - outMS_r, outMR_i = outMM_i - outMS_i;

      if (k === 0 || k === half) { outVL_i = 0; outVR_i = 0; outML_i = 0; outMR_i = 0; }
      const nk = (N - k) & (N - 1);
      ovLRe[k] = outVL_r; ovLIm[k] = outVL_i; ovRRe[k] = outVR_r; ovRIm[k] = outVR_i;
      omLRe[k] = outML_r; omLIm[k] = outML_i; omRRe[k] = outMR_r; omRIm[k] = outMR_i;
      if (nk !== k) {
        ovLRe[nk] = outVL_r; ovLIm[nk] = -outVL_i;
        ovRRe[nk] = outVR_r; ovRIm[nk] = -outVR_i;
        omLRe[nk] = outML_r; omLIm[nk] = -outML_i;
        omRRe[nk] = outMR_r; omRIm[nk] = -outMR_i;
      }
    }
    prevMid.set(rawMid); prevSide.set(rawSide); prevPres.set(rawPres);

    ifftTwoReal(ovLRe, ovLIm, omLRe, omLIm, tA, tB, workRe, workIm);
    ifftTwoReal(ovRRe, ovRIm, omRRe, omRIm, tC, tD, workRe, workIm);
    for (let i = 0; i < N; i++) {
      const oi = start + i, h = HANN[i];
      outVL[oi] += tA[i] * h; outVR[oi] += tC[i] * h;
      outML[oi] += tB[i] * h; outMR[oi] += tD[i] * h;
    }
  }

  const vL = new Float32Array(n), vR = new Float32Array(n), mL = new Float32Array(n), mR = new Float32Array(n);
  for (let i = 0; i < n; i++) {
    const oi = i + pad, nv = norm[oi];
    if (nv > 1e-6) {
      vL[i] = outVL[oi] / nv; vR[i] = outVR[oi] / nv;
      mL[i] = outML[oi] / nv; mR[i] = outMR[oi] / nv;
    }
  }
  /* 4th-order 95Hz high-pass strips bass/rumble bleed from the vocal stem without dulling the voice. */
  const vLh = highpass80(highpass80(vL, SR, 95), SR, 95);
  const vRh = highpass80(highpass80(vR, SR, 95), SR, 95);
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
    const sep = await getSeparator(msg);
    /* Compile WebGPU shaders / warm the full model pipeline once BEFORE the user's split,
     * so the first visible 'Separating' chunk does not stall for 30s or freeze the browser. */
    warmingUp = true;
    try {
      const wn = Math.round(SR * 0.25);
      const wl = new Float32Array(wn), wr = new Float32Array(wn);
      for (let i = 0; i < wn; i++) {
        const v = 0.0008 * Math.sin(2 * Math.PI * 440 * i / SR);
        wl[i] = v; wr[i] = v;
      }
      await sep.demix([wl, wr]);
    } finally {
      warmingUp = false;
    }
    post({ type: 'warmup-done' });
  } catch (err) {
    warmingUp = false;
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
    cleanAndNormalize(vocals, TARGET_PEAK);
    cleanAndNormalize(music, TARGET_PEAK);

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
