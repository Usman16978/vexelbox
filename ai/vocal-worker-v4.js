/* VexelBox AI Vocal / Music Split worker (UVR-MDX-NET-Voc_FT).
 * Runs the self-hosted UVR MDX-Net ONNX model inside a dedicated worker so the page stays responsive.
 * Safe settings: one chunk at a time (batchSize=1), WebGPU fp16 model for speed, fp32 wasm fallback,
 * tensors disposed after every chunk, model cached in Cache Storage ("web-demix2-models") and reused.
 */
const MODEL_CACHE = 'web-demix2-models';
let activeSeparator = null;
let activeKey = '';
let chain = Promise.resolve();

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
            post({
              type: 'progress', stage: 'demixing',
              fraction: Math.max(0, Math.min(1, Number(p.fraction) || 0)),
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

function cleanAndNormalize(channels) {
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
  if (peak > 0.95) {
    const g = 0.95 / peak;
    for (let c = 0; c < channels.length; c++) {
      const a = channels[c];
      for (let i = 0; i < a.length; i++) a[i] *= g;
    }
  }
  return channels;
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

    post({ type: 'progress', stage: 'demixing-start', fraction: 0 });
    const raw = await separator.demix(mix);
    if (!raw || raw.length < 2) throw new Error('AI model did not return both stems.');

    const comp = Number(separator.compensate) || 1;
    const vocals = [new Float32Array(raw[0]), new Float32Array(raw[1])];
    const music = [new Float32Array(n), new Float32Array(n)];
    for (let c = 0; c < 2; c++) {
      const v = vocals[c], m = music[c], src = mix[c];
      for (let i = 0; i < n; i++) m[i] = src[i] - v[i] * comp;
      if (vocals[c].length !== n) {
        const fixed = new Float32Array(n);
        fixed.set(vocals[c].subarray(0, Math.min(n, vocals[c].length)));
        vocals[c] = fixed;
      }
    }
    cleanAndNormalize(vocals);
    cleanAndNormalize(music);

    const transfer = [vocals[0].buffer, vocals[1].buffer, music[0].buffer, music[1].buffer];
    post({
      type: 'result',
      sampleRate: 44100,
      frames: n,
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
