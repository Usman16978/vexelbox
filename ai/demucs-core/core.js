// Copyright (c) 2026 Hamidreza Sadeghi
// SPDX-License-Identifier: MIT

/**
 * The runtime-independent half of the library: everything that runs the same in Node and in a
 * browser, and nothing that reaches for `node:` modules or `onnxruntime-node`.
 *
 * Import this (`demucs-onnx/core`) when you already have an ONNX Runtime session -- from
 * `onnxruntime-web` on WebGPU, say -- and only want the DSP and the chunking around it:
 *
 * ```js
 * import * as ort from 'onnxruntime-web/webgpu';
 * import { ModelConfig, Separator } from 'demucs-onnx/core';
 *
 * const session = await ort.InferenceSession.create(url, { executionProviders: ['webgpu'] });
 * const config = ModelConfig.fromSession(session, { sidecar: await (await fetch(json)).json() });
 * const separator = new Separator({ ort, session, config, device: 'webgpu' }, { batch: 4 });
 * ```
 */

export { RealFft } from './fft.js';
export { Spectrogram, hannPeriodic, reflectPad } from './spectrogram.js';
export { OverlapAdd, transitionWeight } from './overlap.js';
export { ModelConfig, mixingMatrix } from './config.js';
export { Separator } from './separator.js';
export { AudioBuffer } from './audio/buffer.js';
export { SincResampler, resample } from './audio/resample.js';
