// MIT License. See SendEffects.hpp. Freeverb design by Jezar at Dreampoint (public domain).

#include "SoundFontDSP/SendEffects.hpp"

#include <algorithm>
#include <cmath>

namespace SoundFontDSP {

namespace {
// Freeverb tunings at 44.1 kHz.
constexpr int kCombTuning[8] = {1116, 1188, 1277, 1356, 1422, 1491, 1557, 1617};
constexpr int kAllpassTuning[4] = {556, 441, 341, 225};
constexpr int kStereoSpread = 23;
constexpr float kFixedGain = 0.015f;
constexpr float kScaleWet = 3.0f; // Freeverb stock
constexpr float kAllpassFeedback = 0.5f;
constexpr float kChorusBaseMs = 20.f;
constexpr float kChorusMaxDepthMs = 10.f;
constexpr double kTwoPi = 6.283185307179586;

inline float flushDenormal(float x) { return std::fabs(x) < 1e-20f ? 0.f : x; }
inline float clamp01(float x) { return std::min(1.f, std::max(0.f, x)); }
}

void SendEffects::setup(double sampleRate, int maxFrames) {
  (void)maxFrames; // processing is per-sample; no block-sized scratch needed
  sampleRate_ = sampleRate > 0 ? sampleRate : 44100.0;
  const double scale = sampleRate_ / 44100.0;

  for (int ch = 0; ch < 2; ++ch) {
    const int spread = ch * kStereoSpread;
    for (int i = 0; i < kCombs; ++i) {
      int n = std::max(1, int(std::lround((kCombTuning[i] + spread) * scale)));
      reverb_[ch].combs[i].buf.assign(n, 0.f);
    }
    for (int i = 0; i < kAllpasses; ++i) {
      int n = std::max(1, int(std::lround((kAllpassTuning[i] + spread) * scale)));
      reverb_[ch].allpasses[i].buf.assign(n, 0.f);
    }
    // Base delay + max depth + interpolation guard.
    int n = int(std::ceil((kChorusBaseMs + kChorusMaxDepthMs) * 0.001 * sampleRate_)) + 4;
    chorusLine_[ch].assign(n, 0.f);
  }
  ready_ = true;
  reset();
}

void SendEffects::reset() {
  for (auto& ch : reverb_) {
    for (auto& c : ch.combs) { std::fill(c.buf.begin(), c.buf.end(), 0.f); c.idx = 0; c.store = 0.f; }
    for (auto& a : ch.allpasses) { std::fill(a.buf.begin(), a.buf.end(), 0.f); a.idx = 0; }
  }
  for (auto& l : chorusLine_) std::fill(l.begin(), l.end(), 0.f);
  chorusWrite_ = 0;
  chorusPhase_ = 0.0;
}

void SendEffects::setChorus(float rateHz, float depthMs, float mix) {
  store(chorusRate_, std::min(10.f, std::max(0.05f, rateHz)));
  store(chorusDepthMs_, std::min(kChorusMaxDepthMs, std::max(0.f, depthMs)));
  store(chorusMix_, clamp01(mix));
}

void SendEffects::setReverb(float roomSize, float damping, float width, float mix) {
  store(reverbRoom_, clamp01(roomSize));
  store(reverbDamp_, clamp01(damping));
  store(reverbWidth_, clamp01(width));
  store(reverbMix_, clamp01(mix));
}

void SendEffects::process(const float* chorusL, const float* chorusR,
                          const float* reverbL, const float* reverbR,
                          float* outL, float* outR, int frames) {
  if (!ready_ || frames <= 0) return;
  const float cMix = load(chorusMix_);
  if (cMix > 0.f && chorusL && chorusR) {
    processChorus(chorusL, chorusR, outL, outR, frames,
                  load(chorusRate_), load(chorusDepthMs_), cMix);
  }
  const float rMix = load(reverbMix_);
  if (rMix > 0.f && reverbL && reverbR) {
    processReverb(reverbL, reverbR, outL, outR, frames,
                  load(reverbRoom_), load(reverbDamp_), load(reverbWidth_), rMix);
  }
}

void SendEffects::processChorus(const float* inL, const float* inR, float* outL, float* outR,
                                int frames, float rate, float depthMs, float mix) {
  const int size = int(chorusLine_[0].size());
  const double phaseInc = rate / sampleRate_;
  const float baseSamples = kChorusBaseMs * 0.001f * float(sampleRate_);
  const float depthSamples = depthMs * 0.001f * float(sampleRate_);
  constexpr float kTapGain = 0.70710678f;
  constexpr double kRightOffset = 0.08; // slight L/R LFO offset for width

  float* lines[2] = {chorusLine_[0].data(), chorusLine_[1].data()};
  const float* in[2] = {inL, inR};
  float* out[2] = {outL, outR};

  for (int i = 0; i < frames; ++i) {
    lines[0][chorusWrite_] = in[0][i];
    lines[1][chorusWrite_] = in[1][i];
    for (int ch = 0; ch < 2; ++ch) {
      const double p = chorusPhase_ + (ch ? kRightOffset : 0.0);
      float acc = 0.f;
      for (int tap = 0; tap < 2; ++tap) {   // taps 90 degrees apart
        double ph = p + tap * 0.25;
        ph -= std::floor(ph);
        float d = baseSamples + depthSamples * float(std::sin(kTwoPi * ph));
        float rp = float(chorusWrite_) - d;
        if (rp < 0.f) rp += float(size);
        int i0 = int(rp);
        float frac = rp - float(i0);
        if (i0 >= size) i0 -= size;
        int i1 = i0 + 1; if (i1 >= size) i1 = 0;
        acc += lines[ch][i0] + frac * (lines[ch][i1] - lines[ch][i0]);
      }
      out[ch][i] += mix * kTapGain * acc;
    }
    if (++chorusWrite_ >= size) chorusWrite_ = 0;
    chorusPhase_ += phaseInc;
    if (chorusPhase_ >= 1.0) chorusPhase_ -= 1.0;
  }
}

void SendEffects::processReverb(const float* inL, const float* inR, float* outL, float* outR,
                                int frames, float room, float damp, float width, float mix) {
  const float feedback = room * 0.28f + 0.7f;
  const float damp1 = damp * 0.4f;
  const float damp2 = 1.f - damp1;
  const float wet1 = mix * kScaleWet * (width * 0.5f + 0.5f);
  const float wet2 = mix * kScaleWet * ((1.f - width) * 0.5f);

  for (int i = 0; i < frames; ++i) {
    const float input = (inL[i] + inR[i]) * kFixedGain;
    float y[2] = {0.f, 0.f};
    for (int ch = 0; ch < 2; ++ch) {
      auto& rc = reverb_[ch];
      float sum = 0.f;
      for (auto& c : rc.combs) {
        float out = c.buf[c.idx];
        c.store = flushDenormal(out * damp2 + c.store * damp1);
        c.buf[c.idx] = input + c.store * feedback;
        if (++c.idx >= int(c.buf.size())) c.idx = 0;
        sum += out;
      }
      for (auto& a : rc.allpasses) {
        float bufout = a.buf[a.idx];
        float out = bufout - sum;
        a.buf[a.idx] = flushDenormal(sum + bufout * kAllpassFeedback);
        if (++a.idx >= int(a.buf.size())) a.idx = 0;
        sum = out;
      }
      y[ch] = sum;
    }
    outL[i] += y[0] * wet1 + y[1] * wet2;
    outR[i] += y[1] * wet1 + y[0] * wet2;
  }
}

} // namespace SoundFontDSP
