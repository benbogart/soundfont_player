import XCTest
import SoundFontDSP

final class SendEffectsTests: XCTestCase {
  let sr = 48000.0

  /// Runs `total` frames in 512-frame blocks. Returns (outL, outR).
  private func run(_ fx: inout SoundFontDSP.SendEffects, chorus: [Float], reverb: [Float],
                   dry: [Float]? = nil) -> ([Float], [Float]) {
    let total = chorus.count
    var outL = dry ?? [Float](repeating: 0, count: total)
    var outR = outL
    var pos = 0
    while pos < total {
      let n = min(512, total - pos)
      chorus.withUnsafeBufferPointer { c in
        reverb.withUnsafeBufferPointer { r in
          outL.withUnsafeMutableBufferPointer { l in
            outR.withUnsafeMutableBufferPointer { rr in
              fx.process(c.baseAddress! + pos, c.baseAddress! + pos,
                         r.baseAddress! + pos, r.baseAddress! + pos,
                         l.baseAddress! + pos, rr.baseAddress! + pos, Int32(n))
            }
          }
        }
      }
      pos += n
    }
    return (outL, outR)
  }

  private func rms(_ x: ArraySlice<Float>) -> Float {
    sqrt(x.reduce(0) { $0 + $1 * $1 } / Float(max(1, x.count)))
  }

  func testZeroSendsLeaveDryUnchanged() {
    var fx = SoundFontDSP.SendEffects()
    fx.setup(sr, 512)
    let zeros = [Float](repeating: 0, count: 4096)
    let dry = (0..<4096).map { Float(sin(Double($0) * 0.05)) }
    let (l, r) = run(&fx, chorus: zeros, reverb: zeros, dry: dry)
    XCTAssertEqual(l, dry)
    XCTAssertEqual(r, dry)
  }

  func testReverbTailDecays() {
    var fx = SoundFontDSP.SendEffects()
    fx.setup(sr, 512)
    fx.setChorus(0.8, 4, 0)
    fx.setReverb(0.7, 0.4, 1.0, 1.0)
    var impulse = [Float](repeating: 0, count: 48000)
    impulse[0] = 1
    let zeros = [Float](repeating: 0, count: 48000)
    let (l, _) = run(&fx, chorus: zeros, reverb: impulse)
    XCTAssertTrue(l.allSatisfy { $0.isFinite })
    // Energy present across at least 200 ms.
    let win = 4800
    var active = 0
    for w in 0..<10 where rms(l[(w * win)..<((w + 1) * win)]) > 1e-6 { active += 1 }
    XCTAssertGreaterThanOrEqual(active, 2)
    let first = rms(l[0..<win])
    let late = rms(l[(l.count - win)...])
    XCTAssertGreaterThan(first, 0)
    XCTAssertLessThan(late, first)
  }

  func testChorusModifiesAndMixZeroIsDry() {
    let n = 24000
    let sine = (0..<n).map { Float(sin(2 * Double.pi * 440 * Double($0) / 48000)) }
    let zeros = [Float](repeating: 0, count: n)

    var fx = SoundFontDSP.SendEffects()
    fx.setup(sr, 512)
    fx.setReverb(0.7, 0.4, 1, 0)
    fx.setChorus(0.8, 4, 1)
    let (l, _) = run(&fx, chorus: sine, reverb: zeros)
    XCTAssertTrue(l.allSatisfy { $0.isFinite })
    XCTAssertGreaterThan(rms(l[4000...]), 0.1)
    XCTAssertNotEqual(l, sine)

    fx.reset()
    fx.setChorus(0.8, 4, 0)
    let (l0, _) = run(&fx, chorus: sine, reverb: zeros)
    XCTAssertEqual(l0, zeros)
  }

  func testStabilityWithNoise() {
    var fx = SoundFontDSP.SendEffects()
    fx.setup(sr, 512)
    fx.setChorus(0.8, 4, 1)
    fx.setReverb(1.0, 0.0, 1.0, 1.0)
    let n = 480000
    let noise = (0..<n).map { _ in Float.random(in: -1...1) }
    let (l, r) = run(&fx, chorus: noise, reverb: noise)
    XCTAssertTrue(l.allSatisfy { $0.isFinite } && r.allSatisfy { $0.isFinite })
    let peak = max(l.map(abs).max()!, r.map(abs).max()!)
    XCTAssertLessThan(peak, 64.0)
  }
}
