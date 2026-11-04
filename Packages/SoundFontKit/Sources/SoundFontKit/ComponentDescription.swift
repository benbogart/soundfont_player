import AudioToolbox
import Foundation

extension FourCharCode {
  /// Build a four-character code from a string like "aumu". Missing characters are space-padded.
  init(fourCharString s: String) {
    var code: FourCharCode = 0
    for scalar in s.unicodeScalars.prefix(4) { code = code << 8 | FourCharCode(scalar.value & 0xff) }
    for _ in s.unicodeScalars.count..<4 where s.unicodeScalars.count < 4 { code = code << 8 | 0x20 }
    self = code
  }

  var fourCharString: String {
    String(UnicodeScalar(UInt8(self >> 24 & 0xff)))
      + String(UnicodeScalar(UInt8(self >> 16 & 0xff)))
      + String(UnicodeScalar(UInt8(self >> 8 & 0xff)))
      + String(UnicodeScalar(UInt8(self & 0xff)))
  }
}

/// Build-time configuration read from the Info.plist keys that Config/Shared.xcconfig populates.
/// The app and the extension carry identical values so the app can host the same component in-process.
public struct AudioUnitConfiguration: Sendable {
  public let componentDescription: AudioComponentDescription
  /// Same unit, different subtype, for the container app to host in-process. Registering the
  /// Swift subclass under the extension's own description does not work: iOS prefers the
  /// installed extension and hands back an out-of-process proxy instead of our class.
  public let inProcessComponentDescription: AudioComponentDescription
  public let componentName: String
  public let componentVersion: UInt32
  public let appGroupIdentifier: String?
  public let voiceCount: UInt

  public static let shared = AudioUnitConfiguration(bundle: .main)

  public init(bundle: Bundle) {
    let info = bundle.infoDictionary ?? [:]
    func string(_ key: String, default fallback: String) -> String {
      (info[key] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? fallback
    }
    componentDescription = AudioComponentDescription(
      componentType: FourCharCode(fourCharString: string("AU_COMPONENT_TYPE", default: "aumu")),
      componentSubType: FourCharCode(fourCharString: string("AU_COMPONENT_SUBTYPE", default: "SFPl")),
      componentManufacturer: FourCharCode(fourCharString: string("AU_COMPONENT_MANUFACTURER", default: "BenB")),
      componentFlags: 0,
      componentFlagsMask: 0
    )
    var inProcess = componentDescription
    inProcess.componentSubType = FourCharCode(fourCharString: string("AU_COMPONENT_SUBTYPE", default: "SFPl").dropLast() + "i")
    inProcessComponentDescription = inProcess
    componentName = string("AU_COMPONENT_NAME", default: "BenB: SoundFont Player")
    componentVersion = UInt32(string("AU_COMPONENT_VERSION", default: "1")) ?? 1
    let group = string("APP_GROUP_IDENTIFIER", default: "")
    appGroupIdentifier = group.isEmpty ? nil : group
    voiceCount = UInt(string("SF2_VOICE_COUNT", default: "64")) ?? 64
  }
}
