// Copyright (c) 2026 Hamidreza Sadeghi
// SPDX-License-Identifier: MIT

import { AudioBuffer } from './buffer.js';

/**
 * Band-limited resampling by windowed-sinc interpolation.
 *
 * htdemucs only ever runs at 44.1 kHz, so this exists to get other files there. The filter is a
 * Blackman-windowed sinc, tabulated once and read with linear interpolation between entries --
 * fine enough that the interpolation error sits well below the quantisation floor, without a
 * transcendental per tap.
 */
export class SincResampler {
  #ratio;
  #cutoff;
  #support;
  #half;
  #steps;
  #table;

  /**
   * @param {number} ratio output rate divided by input rate
   * @param {number} [halfWidth] zero crossings on each side; 16 puts the stopband well below
   *   16-bit noise for music material
   * @param {number} [steps] table entries per zero crossing
   */
  constructor(ratio, halfWidth = 16, steps = 512) {
    this.#ratio = ratio;
    this.#half = halfWidth;
    this.#steps = steps;
    this.#cutoff = Math.min(1, ratio);
    this.#support = halfWidth / this.#cutoff;

    this.#table = new Float32Array(2 * halfWidth * steps + 1);
    for (let i = 0; i < this.#table.length; i++) {
      const x = i / steps - halfWidth;
      this.#table[i] = sinc(x) * blackman(x / halfWidth);
    }
  }

  outputFrames(inputFrames) {
    return Math.round(inputFrames * this.#ratio);
  }

  /**
   * @param {Float32Array} input one channel
   * @param {number} inputOffset first input sample
   * @param {number} inputFrames samples available
   * @param {Float32Array} output destination
   * @param {number} outputOffset first output sample
   * @param {number} outputFrames samples to produce
   */
  process(input, inputOffset, inputFrames, output, outputOffset, outputFrames) {
    for (let i = 0; i < outputFrames; i++) {
      const centre = i / this.#ratio;
      const first = Math.ceil(centre - this.#support);
      const last = Math.floor(centre + this.#support);

      let sum = 0;
      for (let j = first; j <= last; j++) {
        // Clamping to the edges is a cheap stand-in for zero-padding and avoids the click a
        // hard edge would put at the start and end of the file.
        const clamped = Math.max(0, Math.min(j, inputFrames - 1));
        sum += input[inputOffset + clamped] * this.#tap((centre - j) * this.#cutoff);
      }
      output[outputOffset + i] = sum * this.#cutoff;
    }
  }

  #tap(x) {
    const position = (x + this.#half) * this.#steps;
    if (position <= 0 || position >= this.#table.length - 1) {
      return 0;
    }
    const index = Math.floor(position);
    const fraction = position - index;
    return this.#table[index] * (1 - fraction) + this.#table[index + 1] * fraction;
  }
}

/**
 * Converts a whole buffer to `targetRate`, returning the input untouched if it is already there.
 *
 * @param {AudioBuffer} input
 * @param {number} targetRate
 * @returns {AudioBuffer}
 */
export function resample(input, targetRate) {
  if (input.sampleRate === targetRate || input.frames === 0) {
    return input;
  }

  const resampler = new SincResampler(targetRate / input.sampleRate);
  const frames = resampler.outputFrames(input.frames);
  const output = new AudioBuffer(input.channels, frames, targetRate);

  for (let c = 0; c < input.channels; c++) {
    resampler.process(
      input.samples,
      input.channelOffset(c),
      input.frames,
      output.samples,
      output.channelOffset(c),
      frames,
    );
  }
  return output;
}

function sinc(x) {
  if (Math.abs(x) < 1e-9) {
    return 1;
  }
  const t = Math.PI * x;
  return Math.sin(t) / t;
}

function blackman(t) {
  if (Math.abs(t) >= 1) {
    return 0;
  }
  const phase = Math.PI * (t + 1);
  return 0.42 - 0.5 * Math.cos(phase) + 0.08 * Math.cos(2 * phase);
}
