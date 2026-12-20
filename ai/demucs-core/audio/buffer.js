// Copyright (c) 2026 Hamidreza Sadeghi
// SPDX-License-Identifier: MIT

/**
 * Planar float32 audio: `samples` holds channel 0 in full, then channel 1, and so on. That is the
 * layout the model and the spectrogram want, so nothing downstream has to de-interleave.
 */
export class AudioBuffer {
  /**
   * @param {number} channels
   * @param {number} frames samples per channel
   * @param {number} sampleRate
   * @param {Float32Array} [samples] an existing planar buffer to adopt
   */
  constructor(channels, frames, sampleRate, samples) {
    this.channels = channels;
    this.frames = frames;
    this.sampleRate = sampleRate;
    this.samples = samples ?? new Float32Array(channels * frames);
  }

  get duration() {
    return this.sampleRate === 0 ? 0 : this.frames / this.sampleRate;
  }

  /** Index of the first sample of channel `index`. */
  channelOffset(index) {
    return index * this.frames;
  }

  /** A view of one channel. */
  channel(index) {
    return this.samples.subarray(index * this.frames, (index + 1) * this.frames);
  }

  /** Keeps only the first `count` samples of every channel. */
  truncate(count) {
    if (count >= this.frames) {
      return this;
    }
    const trimmed = new Float32Array(this.channels * count);
    for (let c = 0; c < this.channels; c++) {
      trimmed.set(this.samples.subarray(c * this.frames, c * this.frames + count), c * count);
    }
    this.samples = trimmed;
    this.frames = count;
    return this;
  }

  /** Folds or duplicates channels to reach exactly `target`. */
  remix(target) {
    if (this.channels === target) {
      return this;
    }

    const output = new AudioBuffer(target, this.frames, this.sampleRate);
    if (this.channels === 1) {
      for (let c = 0; c < target; c++) {
        output.samples.set(this.samples.subarray(0, this.frames), c * this.frames);
      }
    } else if (target === 1) {
      const scale = 1 / this.channels;
      for (let c = 0; c < this.channels; c++) {
        for (let i = 0; i < this.frames; i++) {
          output.samples[i] += this.samples[c * this.frames + i] * scale;
        }
      }
    } else {
      // More channels than we have: repeat the last one rather than inventing silence.
      for (let c = 0; c < target; c++) {
        const source = Math.min(c, this.channels - 1);
        output.samples.set(this.channel(source), c * this.frames);
      }
    }
    return output;
  }
}
