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
      .onOpenURL { host.receive([$0]) }
      .task {
        #if DEBUG
        if ExtensionSelfTest.isRequested { await ExtensionSelfTest.run(); return }
        #endif
        #if DEBUG
        if let i = CommandLine.arguments.firstIndex(of: "--open-file"), i + 1 < CommandLine.arguments.count {
          host.receive([URL(fileURLWithPath: NSString(string: CommandLine.arguments[i + 1]).expandingTildeInPath)])
        }
        #endif
        await host.start()
      }
    }
  }
}
