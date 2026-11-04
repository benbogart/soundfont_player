import SwiftUI

/// Compact reverb + chorus controls, shown in a popover from the player header.
struct EffectsView: View {
  @ObservedObject var model: PlayerModel

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Reverb").font(.headline)
      slider(.reverbMix, "Mix") { String(format: "%.2f", $0) }
      slider(.reverbRoomSize, "Room size") { String(format: "%.2f", $0) }
      slider(.reverbDamping, "Damping") { String(format: "%.2f", $0) }
      Divider()
      Text("Chorus").font(.headline)
      slider(.chorusMix, "Mix") { String(format: "%.2f", $0) }
      slider(.chorusRate, "Rate") { String(format: "%.1f Hz", $0) }
      slider(.chorusDepth, "Depth") { String(format: "%.1f ms", $0) }
    }
    .padding(16)
    .frame(width: 340)
  }

  private func slider(_ p: EffectsParameter, _ label: String, format: @escaping (Float) -> String) -> some View {
    HStack {
      Text(label).frame(width: 80, alignment: .leading)
      Slider(value: Binding(get: { model.effects[p] }, set: { model.set(p, to: $0) }), in: p.range)
        .accessibilityIdentifier("fx.\(p.identifier)")
      Text(format(model.effects[p])).font(.callout.monospacedDigit())
        .frame(width: 64, alignment: .trailing)
    }
  }
}
