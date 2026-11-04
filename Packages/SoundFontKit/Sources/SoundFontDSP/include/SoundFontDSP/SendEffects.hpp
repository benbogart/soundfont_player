// MIT License
//
// Send-effects kernel (chorus + reverb) for the SoundFont player.
// The reverb follows Jezar's public-domain "Freeverb" design (8 parallel damped
// Schroeder combs + 4 series allpasses per channel, 23-sample stereo spread).
// The chorus is a two-tap sine-modulated delay with linear interpolation.
//
// Real-time rules: setup() allocates; everything else is allocation-free.
// Parameter setters may be called from any thread (relaxed atomic float access).

#pragma once

#include <array>
#include <vector>

namespace SoundFontDSP {

class SendEffects {
public:
  SendEffects() = default;

  /// Allocate all buffers. Not real-time safe. Call from allocateRenderResources.
  void setup(double sampleRate, int maxFrames);

  /// Clear all delay lines and LFO state.
  void reset();

  void setChorus(float rateHz, float depthMs, float mix);
  void setReverb(float roomSize, float damping, float width, float mix);

  bool isChorusEnabled() const { return load(chorusMix_) > 0.f; }
  bool isReverbEnabled() const { return load(reverbMix_) > 0.f; }
  bool isEnabled() const { return isChorusEnabled() || isReverbEnabled(); }

  /// Run the chorus send through the chorus and the reverb send through the
  /// reverb, ADDING the results into outL/outR (which hold the dry signal).
  void process(const float* chorusL, const float* chorusR,
               const float* reverbL, const float* reverbR,
               float* outL, float* outR, int frames);

private:
  static constexpr int kCombs = 8;
  static constexpr int kAllpasses = 4;

  struct Comb {
    std::vector<float> buf;
    int idx = 0;
    float store = 0.f;
  };
  struct Allpass {
    std::vector<float> buf;
    int idx = 0;
  };
  struct ReverbChannel {
    std::array<Comb, kCombs> combs;
    std::array<Allpass, kAllpasses> allpasses;
  };

  static float load(const float& v) {
    float r;
    __atomic_load(&v, &r, __ATOMIC_RELAXED);
    return r;
  }
  static void store(float& v, float x) { __atomic_store(&v, &x, __ATOMIC_RELAXED); }

  void processChorus(const float* inL, const float* inR, float* outL, float* outR,
                     int frames, float rate, float depthMs, float mix);
  void processReverb(const float* inL, const float* inR, float* outL, float* outR,
                     int frames, float room, float damp, float width, float mix);

  double sampleRate_ = 44100.0;
  bool ready_ = false;

  // Parameters (written by setters, read on the render thread).
  float chorusRate_ = 0.8f, chorusDepthMs_ = 4.f, chorusMix_ = 1.f;
  float reverbRoom_ = 0.7f, reverbDamp_ = 0.4f, reverbWidth_ = 1.f, reverbMix_ = 1.f;

  // Chorus state.
  std::array<std::vector<float>, 2> chorusLine_;
  int chorusWrite_ = 0;
  double chorusPhase_ = 0.0;

  // Reverb state.
  std::array<ReverbChannel, 2> reverb_;
};

} // namespace SoundFontDSP
