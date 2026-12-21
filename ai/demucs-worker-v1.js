/* VexelBox Ultra Clean vocal/music split worker — Demucs HTDemucs (4-stem ONNX) in the browser.
 * - Model: HRSadeghi/demucs-onnx htdemucs_int8.onnx (pinned revision, ~84 MB, static Hugging Face model repo — no GPU quota).
 * - Downloaded ONCE, stored in Cache Storage ("vx-demucs-model-v1") under the immutable URL, then reused offline from cache.
 * - Runs locally with ONNX Runtime Web: WebGPU if available, otherwise CPU via WASM. No server upload, no HF Space quota.
 * - Outputs: Vocals stem + Music stem (drums + bass + other summed = pure instrumental, no vocals channel).
 */
import * as ort from './ort/ort.bundle.min.mjs';
import { ModelConfig, Separator } from './demucs-core/core.js';

const MODEL_CACHE = 'vx-demucs-model-v1';
const DEFAULT_MODEL_URL = 'https://huggingface.co/HRSadeghi/demucs-onnx/resolve/9128f6ee0f1b8e333b5b8d12613aefb3bebc249a/htdemucs_int8.onnx';
const MODEL_BYTES = 84108789;
const SIDECAR = {
  name: 'htdemucs_int8',
  sources: ['drums', 'bass', 'other', 'vocals'],
  samplerate: 44100,
  audio_channels: 2,
  segment_samples: 343980,
  nfft: 4096,
  hop: 1024,
  freq_bins: 2048,
  frames: 336,
  dynamic_batch: true
};
const SOURCES = ['drums', 'bass', 'other', 'vocals'];

try {
  ort.env.wasm.wasmPaths = new URL('./ort/', import.meta.url).href;
  ort.env.logLevel = 'error';
} catch (e) {}
try {
  ort.env.webgpu.powerPreference = 'high-performance';
} catch (e) {}
try {
  if (typeof crossOriginIsolated !== 'undefined' && crossOriginIsolated) {
    ort.env.wasm.numThreads = Math.min((typeof navigator !== 'undefined' && navigator.hardwareConcurrency) || 1, 4);
  }
} catch (e) {}

let activeSeparator = null;
let activeSession = null;
let activeKey = '';
let activeDevice = 'wasm';
let activeModelUrl = '';
let activeModelBytes = 0;
let cachedBuffer = null;
let cachedUrl = '';
let forceCpuOnly = false;
let chain = Promise.resolve();

function post(msg, transfer) {
  if (transfer && transfer.length) self.postMessage(msg, transfer);
  else self.postMessage(msg);
}
function sleep(ms) { return new Promise((r) => setTimeout(r, ms)); }

async function openModelCache() {
  try { return await caches.open(MODEL_CACHE); } catch (e) { return null; }
}
async function readCachedModel(cache, url) {
  if (!cache) return null;
  try {
    const hit = await cache.match(url);
    if (!hit) return null;
    const blob = await hit.blob();
    if (!blob || blob.size < 20 * 1024 * 1024) { try { await cache.delete(url); } catch (e) {} return null; }
    return blob;
  } catch (e) { return null; }
}
async function getModelBuffer(url, expectedBytes) {
  const u = url || DEFAULT_MODEL_URL;
  const exp = Number(expectedBytes) || MODEL_BYTES;
  if (cachedBuffer && cachedUrl === u) {
    post({ type: 'progress', stage: 'model-cached', fraction: 1, pct: 100, received: cachedBuffer.byteLength, total: cachedBuffer.byteLength });
    return cachedBuffer;
  }
  const cache = await openModelCache();
  const cachedBlob = await readCachedModel(cache, u);
  if (cachedBlob) {
    post({ type: 'progress', stage: 'model-cached', fraction: 1, pct: 100, received: cachedBlob.size, total: cachedBlob.size });
    const ab = await cachedBlob.arrayBuffer();
    cachedBuffer = ab; cachedUrl = u;
    return ab;
  }
  post({ type: 'progress', stage: 'model-download', fraction: 0, pct: 0, received: 0, total: exp });
  let resp;
  try { resp = await fetch(u, { cache: 'no-store', redirect: 'follow' }); }
  catch (e) { throw new Error('Could not download the Ultra Clean model. Check your connection and try again.'); }
  if (!resp.ok) throw new Error('Could not download the Ultra Clean model (HTTP ' + resp.status + ').');
  const headerTotal = Number(resp.headers.get('Content-Length') || 0);
  const total = headerTotal > 0 ? headerTotal : exp;
  let blob;
  if (resp.body && typeof resp.body.getReader === 'function') {
    const reader = resp.body.getReader();
    const parts = [];
    let received = 0, lastPct = -1, lastPost = 0;
    while (true) {
      const step = await reader.read();
      if (step.done) break;
      if (step.value && step.value.byteLength) {
        parts.push(step.value);
        received += step.value.byteLength;
        const pct = total > 0 ? Math.min(100, Math.floor(received * 100 / total)) : 0;
        const now = Date.now();
        if (pct !== lastPct && (now - lastPost > 120 || pct >= 100)) {
          lastPct = pct; lastPost = now;
          post({ type: 'progress', stage: 'model-download', fraction: total > 0 ? Math.min(1, received / total) : 0, pct, received, total });
        }
      }
    }
    blob = new Blob(parts, { type: 'application/octet-stream' });
  } else {
    blob = await resp.blob();
  }
  if (!blob || blob.size < 20 * 1024 * 1024) throw new Error('The Ultra Clean model download was incomplete. Please try again.');
  if (cache) {
    try {
      await cache.put(u, new Response(blob, { headers: { 'Content-Type': 'application/octet-stream', 'Content-Length': String(blob.size) } }));
    } catch (e) {}
  }
  const ab = await blob.arrayBuffer();
  cachedBuffer = ab; cachedUrl = u;
  post({ type: 'progress', stage: 'model-download', fraction: 1, pct: 100, received: blob.size, total: blob.size });
  return ab;
}

async function releasePipeline() {
  try { if (activeSession && typeof activeSession.release === 'function') await activeSession.release(); } catch (e) {}
  activeSeparator = null; activeSession = null; activeKey = '';
}
function hasWebGPU() {
  try { return typeof navigator !== 'undefined' && !!navigator.gpu && !forceCpuOnly; } catch (e) { return false; }
}
async function createOrtPipeline(buffer, device) {
  const sessionOpts = {
    executionProviders: [device === 'webgpu' ? 'webgpu' : 'wasm'],
    graphOptimizationLevel: 'all',
    logSeverityLevel: 3
  };
  if (device === 'wasm') {
    try { sessionOpts.enableCpuMemArena = false; sessionOpts.enableMemPattern = false; } catch (e) {}
  }
  const session = await ort.InferenceSession.create(buffer, sessionOpts);
  const inputNames = Array.from(session.inputNames || []);
  const outputNames = Array.from(session.outputNames || []);
  if (inputNames.length !== 2 || outputNames.length !== 2) throw new Error('Unexpected Demucs model signature.');
  const config = new ModelConfig({
    name: 'htdemucs_int8', sources: SIDECAR.sources.slice(), sampleRate: SIDECAR.samplerate, channels: SIDECAR.audio_channels,
    segment: SIDECAR.segment_samples, nfft: SIDECAR.nfft, hop: SIDECAR.hop, freqBins: SIDECAR.freq_bins, frames: SIDECAR.frames,
    dynamicBatch: true, inputNames, outputNames, extra: SIDECAR
  });
  const separator = new Separator({ ort, session, config, device }, { batch: device === 'webgpu' ? 2 : 1 });
  return { separator, session, device };
}
async function getSeparator(modelUrl, modelBytes) {
  const u = modelUrl || DEFAULT_MODEL_URL;
  const bytes = Number(modelBytes) || MODEL_BYTES;
  const wantDevice = hasWebGPU() ? 'webgpu' : 'wasm';
  if (activeSeparator && activeKey === u && activeDevice === wantDevice) {
    post({ type: 'progress', stage: 'model-reused', fraction: 1 });
    return activeSeparator;
  }
  const buffer = await getModelBuffer(u, bytes);
  if (activeSeparator && activeKey === u && activeDevice === wantDevice) {
    post({ type: 'progress', stage: 'model-reused', fraction: 1 });
    return activeSeparator;
  }
  await releasePipeline();
  post({ type: 'progress', stage: 'loading-model', fraction: 0, device: wantDevice });
  let made = null;
  if (wantDevice === 'webgpu') {
    try {
      made = await createOrtPipeline(buffer, 'webgpu');
    } catch (e) {
      post({ type: 'progress', stage: 'fallback-cpu', fraction: 0, message: 'WebGPU unavailable — using CPU.' });
      made = null;
    }
  }
  if (!made) {
    post({ type: 'progress', stage: 'loading-model', fraction: 0, device: 'wasm' });
    made = await createOrtPipeline(buffer, 'wasm');
  }
  activeSeparator = made.separator; activeSession = made.session; activeDevice = made.device;
  activeKey = u; activeModelUrl = u; activeModelBytes = bytes;
  post({ type: 'progress', stage: 'model-ready', fraction: 1, device: activeDevice });
  return activeSeparator;
}
function cleanStemPair(left, right) {
  /* Clean non-finite values and peak-normalize the stereo stem to -1 dBFS. */
  const target = Math.pow(10, -1 / 20);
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

async function runSeparator(separator, left, right, frames) {
  const mix = new Float32Array(frames * 2);
  mix.set(left.subarray(0, frames), 0);
  mix.set(right.subarray(0, frames), frames);
  const planes = SOURCES.length * 2; // 4 stems x L/R
  const output = new Float32Array(planes * frames);
  let lastFrac = 0;
  post({ type: 'progress', stage: 'separating', fraction: 0 });
  await separator.separate(
    mix, frames,
    (offset, count, block) => {
      for (let plane = 0; plane < planes; plane++) {
        output.set(block.subarray(plane * count, (plane + 1) * count), plane * frames + offset);
      }
    },
    (done, total) => {
      let frac = total > 0 ? Math.min(1, Number(done) / Number(total)) : 0;
      if (!Number.isFinite(frac)) frac = 0;
      if (frac < lastFrac) frac = lastFrac; else lastFrac = frac;
      post({ type: 'progress', stage: 'separating', fraction: frac });
    }
  );
  const vocalsIdx = SOURCES.indexOf('vocals');
  const vocalL = new Float32Array(frames), vocalR = new Float32Array(frames);
  const musicL = new Float32Array(frames), musicR = new Float32Array(frames);
  for (let i = 0; i < frames; i++) {
    const vl = vocalsIdx >= 0 ? output[(vocalsIdx * 2) * frames + i] : 0;
    const vr = vocalsIdx >= 0 ? output[(vocalsIdx * 2 + 1) * frames + i] : 0;
    vocalL[i] = vl; vocalR[i] = vr;
  }
  for (let s = 0; s < SOURCES.length; s++) {
    if (s === vocalsIdx) continue;
    const baseL = (s * 2) * frames, baseR = baseL + frames;
    for (let i = 0; i < frames; i++) {
      musicL[i] += output[baseL + i];
      musicR[i] += output[baseR + i];
    }
  }
  cleanStemPair(vocalL, vocalR);
  cleanStemPair(musicL, musicR);
  return { vocals: { left: vocalL, right: vocalR }, music: { left: musicL, right: musicR } };
}

async function handleSeparate(msg) {
  try {
    const leftIn = msg.channels && msg.channels[0];
    const rightIn = msg.channels && msg.channels[1];
    if (!(leftIn instanceof Float32Array) || !(rightIn instanceof Float32Array) || !leftIn.length) throw new Error('Audio channels missing.');
    const frames = Math.min(leftIn.length, rightIn.length);
    const left = new Float32Array(frames), right = new Float32Array(frames);
    left.set(leftIn.subarray(0, frames)); right.set(rightIn.subarray(0, frames));
    const modelUrl = String(msg.modelUrl || DEFAULT_MODEL_URL);
    const modelBytes = Number(msg.modelBytes) || MODEL_BYTES;
    let separator = await getSeparator(modelUrl, modelBytes);
    let result;
    try {
      result = await runSeparator(separator, left, right, frames);
    } catch (firstErr) {
      if (activeDevice === 'webgpu') {
        post({ type: 'progress', stage: 'fallback-cpu', fraction: 0, message: 'WebGPU run failed — retrying on CPU.' });
        forceCpuOnly = true;
        await releasePipeline();
        separator = await getSeparator(modelUrl, modelBytes);
        result = await runSeparator(separator, left, right, frames);
      } else {
        throw firstErr;
      }
    }
    post({ type: 'progress', stage: 'done', fraction: 1 });
    const transfer = [result.vocals.left.buffer, result.vocals.right.buffer, result.music.left.buffer, result.music.right.buffer];
    post({
      type: 'result', sampleRate: 44100, frames: frames, engine: 'demucs', device: activeDevice,
      cached: !!(cachedBuffer || (caches && true)),
      vocals: { left: result.vocals.left.buffer, right: result.vocals.right.buffer },
      music: { left: result.music.left.buffer, right: result.music.right.buffer }
    }, transfer);
  } catch (err) {
    const msgText = (err && err.message) ? err.message : String(err);
    post({ type: 'error', message: msgText, name: (err && err.name) || 'Error' });
  }
}

self.onmessage = (ev) => {
  const msg = ev.data || {};
  if (msg.type === 'separate') {
    chain = chain.then(() => handleSeparate(msg));
  } else if (msg.type === 'ping') {
    post({ type: 'pong' });
  }
};
