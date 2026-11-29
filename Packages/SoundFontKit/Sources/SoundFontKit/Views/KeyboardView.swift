import SwiftUI
import UIKit

/// Geometry of the on-screen keyboard: which note is under a point. Shared by the drawing
/// code and the touch handling so they cannot disagree.
struct KeyboardLayout: Equatable {
  var baseNote: Int
  var octaves: Int = 2

  static let whiteOffsets = [0, 2, 4, 5, 7, 9, 11]
  /// Black keys: semitone -> position of the key's left white neighbour, in white-key units.
  static let blackOffsets: [Int: CGFloat] = [1: 0.5, 3: 1.5, 6: 3.5, 8: 4.5, 10: 5.5]
  static let blackWidthRatio: CGFloat = 0.6
  static let blackHeightRatio: CGFloat = 0.6

  var whiteCount: Int { 7 * octaves }

  func whiteNote(at index: Int) -> Int { baseNote + (index / 7) * 12 + Self.whiteOffsets[index % 7] }

  /// Frame of a black key, in the keyboard's coordinate space.
  func blackKeyFrame(octave: Int, semitone: Int, in size: CGSize) -> CGRect {
    let whiteWidth = size.width / CGFloat(whiteCount)
    let centre = (CGFloat(octave * 7) + Self.blackOffsets[semitone]! + 0.5) * whiteWidth
    let width = whiteWidth * Self.blackWidthRatio
    return CGRect(x: centre - width / 2, y: 0, width: width, height: size.height * Self.blackHeightRatio)
  }

  /// The MIDI note under `point`, or nil when the point is outside the keyboard.
  func note(at point: CGPoint, in size: CGSize) -> Int? {
    guard size.width > 0, size.height > 0,
          point.x >= 0, point.x < size.width, point.y >= 0, point.y < size.height else { return nil }
    for octave in 0..<octaves {
      for semitone in Self.blackOffsets.keys
      where blackKeyFrame(octave: octave, semitone: semitone, in: size).contains(point) {
        return baseNote + octave * 12 + semitone
      }
    }
    let index = min(whiteCount - 1, Int(point.x / (size.width / CGFloat(whiteCount))))
    return whiteNote(at: index)
  }
}

/// Two octaves of touch keys. Enough to audition a preset; MIDI controllers and the
/// host's own keyboard are the real input.
public struct KeyboardView: View {
  @ObservedObject var model: PlayerModel
  @State private var baseNote: Int = 48  // C3
  @State private var pressed: Set<Int> = []

  public init(model: PlayerModel) { self.model = model }

  public var body: some View {
    let layout = KeyboardLayout(baseNote: baseNote)
    return HStack(spacing: 4) {
      octaveButton(systemImage: "chevron.left") { baseNote = max(0, baseNote - 12) }
      GeometryReader { geo in
        let whiteWidth = geo.size.width / CGFloat(layout.whiteCount)
        ZStack(alignment: .topLeading) {
          HStack(spacing: 1) {
            ForEach(0..<layout.whiteCount, id: \.self) { i in
              key(note: layout.whiteNote(at: i), isBlack: false).frame(width: whiteWidth - 1)
            }
          }
          ForEach(0..<layout.octaves, id: \.self) { octave in
            ForEach(Array(KeyboardLayout.blackOffsets.keys.sorted()), id: \.self) { semitone in
              let frame = layout.blackKeyFrame(octave: octave, semitone: semitone, in: geo.size)
              key(note: baseNote + octave * 12 + semitone, isBlack: true)
                .frame(width: frame.width, height: frame.height)
                .offset(x: frame.minX)
            }
          }
          // All touches land here. Raw UIKit touches, not SwiftUI gestures: see KeyTouchView.
          KeyTouchSurface(layout: layout, onPress: press, onRelease: release)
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
      .accessibilityLabel("Key \(note)")
  }

  private func press(_ note: Int) {
    // Sound first, then the highlight: the note must not wait on a SwiftUI update.
    model.noteOn(UInt8(clamping: note))
    pressed.insert(note)
  }

  private func release(_ note: Int) {
    model.noteOff(UInt8(clamping: note))
    pressed.remove(note)
  }

  private func releaseAll() {
    for note in pressed { model.noteOff(UInt8(clamping: note)) }
    pressed.removeAll()
  }
}

/// Transparent surface over the keys that turns touches into note on/off.
private struct KeyTouchSurface: UIViewRepresentable {
  let layout: KeyboardLayout
  let onPress: (Int) -> Void
  let onRelease: (Int) -> Void

  func makeUIView(context: Context) -> KeyTouchView { KeyTouchView() }

  func updateUIView(_ view: KeyTouchView, context: Context) {
    view.layout = layout
    view.onPress = onPress
    view.onRelease = onRelease
  }
}

/// Handles `touchesBegan` and friends directly instead of using gesture recognizers.
///
/// The keyboard sits on the bottom screen edge. There iOS makes every gesture recognizer
/// (which is what a SwiftUI `DragGesture` is) wait for its swipe-home "system gesture gate":
/// 0.75 s measured in the simulator, and it felt like 2 s on an iPhone. `defersSystemGestures`
/// did not shorten it. Raw touches are delivered immediately. This also gives real multi-touch
/// (chords) and sliding from key to key.
final class KeyTouchView: UIView {
  var layout = KeyboardLayout(baseNote: 48) {
    didSet { if layout != oldValue { releaseAll() } }
  }
  var onPress: (Int) -> Void = { _ in }
  var onRelease: (Int) -> Void = { _ in }

  /// The note each finger is holding. Two fingers on one key sound it once.
  private var held: [ObjectIdentifier: Int] = [:]

  override init(frame: CGRect) {
    super.init(frame: frame)
    isMultipleTouchEnabled = true
    isExclusiveTouch = false
    backgroundColor = .clear
    isAccessibilityElement = false
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { track(touches) }
  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { track(touches) }
  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { lift(touches) }
  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { lift(touches) }

  private func track(_ touches: Set<UITouch>) {
    for touch in touches {
      let id = ObjectIdentifier(touch)
      let note = layout.note(at: touch.location(in: self), in: bounds.size)
      guard note != held[id] else { continue }
      let previous = held[id]
      held[id] = note
      if let note, !isHeld(note, excluding: id) { onPress(note) }
      if let previous, !held.values.contains(previous) { onRelease(previous) }
    }
  }

  private func lift(_ touches: Set<UITouch>) {
    for touch in touches {
      guard let note = held.removeValue(forKey: ObjectIdentifier(touch)) else { continue }
      if !held.values.contains(note) { onRelease(note) }
    }
  }

  private func isHeld(_ note: Int, excluding id: ObjectIdentifier) -> Bool {
    held.contains { $0.key != id && $0.value == note }
  }

  private func releaseAll() {
    let notes = Set(held.values)
    held.removeAll()
    notes.forEach(onRelease)
  }
}
