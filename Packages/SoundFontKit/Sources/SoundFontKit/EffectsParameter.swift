import AudioToolbox
import CoreAudioKit
import Foundation

/// The send-effect parameters, exposed in the AU parameter tree at addresses >= `baseAddress`
/// (the engine's own parameters occupy the low addresses).
public enum EffectsParameter: UInt64, CaseIterable, Sendable {
  case reverbMix = 2000
  case reverbRoomSize
  case reverbDamping
  case chorusMix
  case chorusRate
  case chorusDepth

  public static let baseAddress: AUParameterAddress = 2000

  public var address: AUParameterAddress { rawValue }

  var identifier: String {
    switch self {
    case .reverbMix: "reverbMix"
    case .reverbRoomSize: "reverbRoomSize"
    case .reverbDamping: "reverbDamping"
    case .chorusMix: "chorusMix"
    case .chorusRate: "chorusRate"
    case .chorusDepth: "chorusDepth"
    }
  }

  var title: String {
    switch self {
    case .reverbMix: "Reverb Mix"
    case .reverbRoomSize: "Reverb Room Size"
    case .reverbDamping: "Reverb Damping"
    case .chorusMix: "Chorus Mix"
    case .chorusRate: "Chorus Rate"
    case .chorusDepth: "Chorus Depth"
    }
  }

  public var range: ClosedRange<Float> {
    switch self {
    case .chorusRate: 0.1...5
    case .chorusDepth: 0...10
    default: 0...1
    }
  }

  public var defaultValue: Float {
    switch self {
    case .reverbMix: 0.5
    case .reverbRoomSize: 0.7
    case .reverbDamping: 0.4
    case .chorusMix: 0.5
    case .chorusRate: 0.8
    case .chorusDepth: 4
    }
  }

  var unit: AudioUnitParameterUnit {
    switch self {
    case .chorusRate: .hertz
    case .chorusDepth: .milliseconds
    default: .generic
    }
  }

  func makeParameter() -> AUParameter {
    let p = AUParameterTree.createParameter(
      withIdentifier: identifier, name: title, address: address,
      min: range.lowerBound, max: range.upperBound, unit: unit, unitName: nil,
      flags: [.flag_IsReadable, .flag_IsWritable], valueStrings: nil, dependentParameters: nil)
    p.value = defaultValue
    return p
  }
}

/// Snapshot of the effect settings, for UI.
public struct EffectsSettings: Equatable, Sendable {
  public var reverbMix: Float = EffectsParameter.reverbMix.defaultValue
  public var reverbRoomSize: Float = EffectsParameter.reverbRoomSize.defaultValue
  public var reverbDamping: Float = EffectsParameter.reverbDamping.defaultValue
  public var chorusMix: Float = EffectsParameter.chorusMix.defaultValue
  public var chorusRate: Float = EffectsParameter.chorusRate.defaultValue
  public var chorusDepth: Float = EffectsParameter.chorusDepth.defaultValue
  public init() {}

  public subscript(_ p: EffectsParameter) -> Float {
    get {
      switch p {
      case .reverbMix: reverbMix
      case .reverbRoomSize: reverbRoomSize
      case .reverbDamping: reverbDamping
      case .chorusMix: chorusMix
      case .chorusRate: chorusRate
      case .chorusDepth: chorusDepth
      }
    }
    set {
      switch p {
      case .reverbMix: reverbMix = newValue
      case .reverbRoomSize: reverbRoomSize = newValue
      case .reverbDamping: reverbDamping = newValue
      case .chorusMix: chorusMix = newValue
      case .chorusRate: chorusRate = newValue
      case .chorusDepth: chorusDepth = newValue
      }
    }
  }
}
