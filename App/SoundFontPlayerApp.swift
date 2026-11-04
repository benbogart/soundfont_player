import SoundFontKit
import SwiftUI

@main
struct SoundFontPlayerApp: App {
  @StateObject private var host = AudioHost()

  var body: some Scene {
    WindowGroup {
      Group {
        if let model = host.model {
          PlayerView(model: model)
        } else if let error = host.startupError {
          ContentUnavailableView("Audio failed to start", systemImage: "speaker.slash", description: Text(error))
        } else {
          ProgressView("Starting audio…")
        }
      }
      .task {
        #if DEBUG
        if ExtensionSelfTest.isRequested { await ExtensionSelfTest.run(); return }
        #endif
        await host.start()
      }
    }
  }
}
