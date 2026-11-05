import SwiftUI
import UniformTypeIdentifiers

/// The whole UI: font list, preset list, keyboard. Used standalone in the app and
/// inside GarageBand's plugin sheet, so it has to survive small frames.
public struct PlayerView: View {
  @ObservedObject var model: PlayerModel
  @State private var showingImporter = false
  @State private var showKeyboard: Bool
  @State private var showingFX = false

  /// `showsKeyboardInitially`: pass false when hosted (GarageBand shows its own keyboard).
  public init(model: PlayerModel, showsKeyboardInitially: Bool = true) {
    self.model = model
    _showKeyboard = State(initialValue: showsKeyboardInitially)
  }

  public var body: some View {
    VStack(spacing: 0) {
      header
      Divider()
      if model.fonts.isEmpty {
        emptyState
      } else {
        HStack(spacing: 0) {
          fontList.frame(minWidth: 160, idealWidth: 220, maxWidth: 280)
          Divider()
          presetList
        }
      }
      if showKeyboard {
        Divider()
        KeyboardView(model: model).frame(height: 120)
      }
    }
    .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.soundFont2, .data], allowsMultipleSelection: true) { result in
      if case .success(let urls) = result { model.importFonts(from: urls) }
    }
    .dropDestination(for: URL.self) { urls, _ in
      let sf2 = urls.filter { $0.pathExtension.lowercased() == "sf2" }
      guard !sf2.isEmpty else { return false }
      model.handleIncoming(sf2)
      return true
    }
    .alert("Something went wrong", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
      Button("OK", role: .cancel) {}
    } message: {
      Text(model.errorMessage ?? "")
    }
    .onAppear { model.refresh() }
  }

  private var header: some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 2) {
        Text(model.selectedPreset?.name ?? model.selection?.presetName ?? "No preset")
          .font(.headline).lineLimit(1)
        if let missing = model.missingSelection {
          Label("\(missing.fileName) is not in this library. Import it to restore.", systemImage: "exclamationmark.triangle")
            .font(.caption).foregroundStyle(.orange).lineLimit(2)
        } else if let font = model.selectedFont {
          Text(font.displayName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
      }
      Spacer()
      VStack(spacing: 0) {
        Text("\(model.activeVoices)")
          .font(.callout.monospacedDigit().weight(.semibold))
          .accessibilityLabel("Active voices")
          .accessibilityValue("\(model.activeVoices)")
          .accessibilityIdentifier("voiceCount")
        Text("voices").font(.caption2).foregroundStyle(.secondary)
          .accessibilityHidden(true)
      }
      .padding(.horizontal, 8).padding(.vertical, 2)
      .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
      Button { showKeyboard.toggle() } label: {
        Image(systemName: "pianokeys").symbolVariant(showKeyboard ? .fill : .none)
      }
      Button { showingFX.toggle() } label: { Label("FX", systemImage: "slider.horizontal.3") }
        .accessibilityIdentifier("fxButton")
        .popover(isPresented: $showingFX) {
          EffectsView(model: model).presentationCompactAdaptation(.popover)
        }
      Button { showingImporter = true } label: { Label("Import", systemImage: "plus") }
    }
    .padding(.horizontal, 12).padding(.vertical, 8)
  }

  private var emptyState: some View {
    ContentUnavailableView {
      Label("No SoundFonts", systemImage: "waveform")
    } description: {
      Text(model.library.isShared
           ? "Import an .sf2 file to get started."
           : "Import an .sf2 file to get started. Fonts imported here stay in this \(isExtension ? "plugin" : "app") until App Groups are enabled.")
    } actions: {
      Button("Import SoundFont") { showingImporter = true }.buttonStyle(.borderedProminent)
    }
  }

  private var isExtension: Bool { Bundle.main.bundleURL.pathExtension == "appex" }

  private var fontList: some View {
    List(selection: $model.selectedFontID) {
      ForEach(model.fonts) { font in
        VStack(alignment: .leading, spacing: 2) {
          Text(font.displayName).lineLimit(1)
          Text("\(font.presets.count) presets · \(ByteCountFormatter.string(fromByteCount: font.byteCount, countStyle: .file))")
            .font(.caption2).foregroundStyle(.secondary)
        }
        .tag(font.id)
        .contextMenu {
          Button(role: .destructive) { model.delete(font: font) } label: { Label("Delete", systemImage: "trash") }
        }
      }
    }
    .listStyle(.plain)
    .onChange(of: model.selectedFontID) { _, newID in
      // Clicking a font that is not the active one loads its first preset.
      if let font = model.fonts.first(where: { $0.id == newID }), model.selection?.fileName != font.fileName {
        model.select(font: font)
      }
    }
  }

  private var presetList: some View {
    ScrollViewReader { proxy in
      List {
        if let font = model.selectedFont {
          ForEach(font.presets) { preset in
            let active = model.selection?.fileName == font.fileName && model.selection?.presetIndex == preset.index
            Button {
              model.select(font: font, preset: preset)
            } label: {
              HStack {
                Text(String(format: "%03d:%03d", preset.bank, preset.program))
                  .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Text(preset.name).lineLimit(1)
                Spacer()
                if active { Image(systemName: "checkmark").foregroundStyle(.tint) }
              }
            }
            .id(preset.id)
            .listRowBackground(active ? Color.accentColor.opacity(0.12) : nil)
          }
        }
      }
      .listStyle(.plain)
      .onAppear {
        if let preset = model.selectedPreset { proxy.scrollTo(preset.id, anchor: .center) }
      }
    }
  }
}
