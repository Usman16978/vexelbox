# Local models

- `uvr-vocal-split.onnx` — UVR MDX-Net Voc_FT (fp16 weights, 33,401,864 bytes, primary WebGPU model).
  Used by the AI Vocal / Music Split worker (`ai/vocalSeparator.worker.js`) from `/models/uvr-vocal-split.onnx`.
  Self-hosted in this repository; no runtime Hugging Face / GitHub/CDN model fetch.
  Cached client-side in IndexedDB (`vexelbox-model-cache`) after a streaming 0–100% download.
- `uvr-vocal-split-fp32.onnx` — UVR MDX-Net Voc_FT (fp32, 66,762,490 bytes, CPU WASM fallback when WebGPU is unavailable/fails).
  Also self-hosted at `/models/uvr-vocal-split-fp32.onnx` and cached in the same IndexedDB store.
- `selfie_multiclass_256x256.tflite` — MediaPipe Selfie Multiclass 256×256 (Google, Apache-2.0).
  Used by the video background remover for 6-class person segmentation (hair, face, skin, clothes, other).
  Source: https://storage.googleapis.com/mediapipe-models/image_segmenter/selfie_multiclass_256x256/float32/latest/selfie_multiclass_256x256.tflite
