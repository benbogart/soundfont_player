import SwiftUI

/// Two octaves of touch keys. Enough to audition a preset; MIDI controllers and the
/// host's own keyboard are the real input.
public struct KeyboardView: View {
  @ObservedObject var model: PlayerModel
  @State private var baseNote: Int = 48  // C3
  @State private var pressed: Set<Int> = []

  public init(model: PlayerModel) { self.model = model }

  private static let whiteOffsets = [0, 2, 4, 5, 7, 9, 11]
  private static let blackOffsets: [Int: CGFloat] = [1: 0.5, 3: 1.5, 6: 3.5, 8: 4.5, 10: 5.5]  // position in white-key units

  public var body: some View {
    HStack(spacing: 4) {
      octaveButton(systemImage: "chevron.left") { baseNote = max(0, baseNote - 12) }
      GeometryReader { geo in
        let octaves = 2
        let whiteCount = CGFloat(7 * octaves)
        let whiteWidth = geo.size.width / whiteCount
        ZStack(alignment: .topLeading) {
          HStack(spacing: 1) {
            ForEach(0..<(7 * octaves), id: \.self) { i in
              let note = baseNote + (i / 7) * 12 + Self.whiteOffsets[i % 7]
              key(note: note, isBlack: false).frame(width: whiteWidth - 1)
            }
          }
          ForEach(0..<octaves, id: \.self) { octave in
            ForEach(Array(Self.blackOffsets.keys.sorted()), id: \.self) { semitone in
              let note = baseNote + octave * 12 + semitone
              let x = (CGFloat(octave * 7) + Self.blackOffsets[semitone]! + 0.5) * whiteWidth
              key(note: note, isBlack: true)
                .frame(width: whiteWidth * 0.6, height: geo.size.height * 0.6)
                .offset(x: x - whiteWidth * 0.3)
            }
          }
        }
      }
      octaveButton(systemImage: "chevron.right") { baseNote = min(96, baseNote + 12) }
    }
    .padding(8)
    .onDisappear { releaseAll() }
  }

  private func octaveButton(systemImage: String, action: @escaping () -> Void) -> some View {
    Button(action: { releaseAll(); action() }) {
      Image(systemName: systemImage).frame(maxHeight: .infinity).padding(.horizontal, 6)
    }
    .buttonStyle(.bordered)
  }

  private func key(note: Int, isBlack: Bool) -> some View {
    let down = pressed.contains(note)
    return RoundedRectangle(cornerRadius: 4)
      .fill(isBlack ? (down ? Color.gray : Color.black) : (down ? Color.accentColor.opacity(0.5) : Color.white))
      .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.gray.opacity(0.5), lineWidth: 1))
      .overlay(alignment: .bottom) {
        if !isBlack, note % 12 == 0 {
          Text("C\(note / 12 - 1)").font(.caption2).foregroundStyle(.gray).padding(.bottom, 4)
        }
      }
      .gesture(
        DragGesture(minimumDistance: 0)
          .onChanged { _ in if !pressed.contains(note) { press(note) } }
          .onEnded { _ in release(note) }
      )
      .accessibilityLabel("Key \(note)")
  }

  private func press(_ note: Int) {
    pressed.insert(note)
    model.noteOn(UInt8(clamping: note))
  }

  private func release(_ note: Int) {
    pressed.remove(note)
    model.noteOff(UInt8(clamping: note))
  }

  private func releaseAll() {
    for note in pressed { model.noteOff(UInt8(clamping: note)) }
    pressed.removeAll()
  }
}
