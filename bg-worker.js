// VexelBox Remove Background — parallel segmentation worker.
// Classic worker (so MediaPipe can load its WASM glue via importScripts) with a
// dynamic import of the ESM tasks-vision bundle. Runs Selfie Multiclass on CPU
// off the main thread and returns a compact 8-bit person-confidence mask for
// each frame. Several workers run in parallel so video frames are segmented
// across CPU cores while the main thread composites and encodes in order.
const MP = 'https://cdn.jsdelivr.net/npm/@mediapipe/tasks-vision@0.10.14/vision_bundle.mjs';
const MP_WASM = 'https://cdn.jsdelivr.net/npm/@mediapipe/tasks-vision@0.10.14/wasm';
let seg = null;
let readyPromise = null;

async function init(modelUrl, delegate) {
  if (seg) return;
  if (!readyPromise) {
    readyPromise = (async () => {
      const mp = await import(MP);
      const fileset = await mp.FilesetResolver.forVisionTasks(MP_WASM);
      const make = (delegate) => mp.ImageSegmenter.createFromOptions(fileset, {
        baseOptions: { modelAssetPath: modelUrl, delegate },
        runningMode: 'IMAGE',
        outputCategoryMask: false,
        outputConfidenceMasks: true,
      });
      if (delegate === 'GPU') {
        try {
          seg = await make('GPU');
        } catch (gpuErr) {
          seg = await make('CPU');
        }
      } else {
        seg = await make('CPU');
      }
    })();
    readyPromise.catch(() => { readyPromise = null; });
  }
  await readyPromise;
}

self.onmessage = async (event) => {
  const d = event.data || {};
  try {
    if (d.type === 'init') {
      await init(d.model, d.delegate);
      self.postMessage({ type: 'ready' });
      return;
    }
    if (d.type === 'frame') {
      const bmp = d.bitmap;
      if (!seg) throw new Error('Segmenter not ready');
      let res = null;
      try {
        res = seg.segment(bmp);
        const masks = res && res.confidenceMasks;
        if (!masks || !masks.length) throw new Error('No mask returned');
        const m0 = masks[0];
        const w = m0.width, h = m0.height;
        const bg = m0.getAsFloat32Array();
        // Selfie Multiclass: class 0 is background, classes 1..5 are person parts
        // (hair, body-skin, face-skin, clothes, others). Person = 1 - background.
        const out = new Uint8Array(w * h);
        for (let i = 0; i < out.length; i++) {
          const v = 1 - bg[i];
          out[i] = v <= 0 ? 0 : v >= 1 ? 255 : (v * 255 + 0.5) | 0;
        }
        if (bmp && bmp.close) { try { bmp.close(); } catch (e) {} }
        self.postMessage({ type: 'mask', id: d.id, w, h, mask: out.buffer }, [out.buffer]);
      } finally {
        if (res && res.close) { try { res.close(); } catch (e) {} }
      }
    }
  } catch (err) {
    try { if (d.bitmap && d.bitmap.close) d.bitmap.close(); } catch (e) {}
    self.postMessage({ type: 'error', id: d.id, message: String((err && err.message) || err) });
  }
};
