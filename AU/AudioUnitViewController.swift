import CoreAudioKit
import SoundFontKit
import SwiftUI
import UIKit

/// Entry point for the extension. The host asks this factory for the audio unit and,
/// separately, for a view to show. Both end up here.
@objc(AudioUnitViewController)
public final class AudioUnitViewController: AUViewController, AUAudioUnitFactory {
  private var audioUnit: SoundFontAudioUnit?
  private var hosting: UIHostingController<PlayerView>?

  /// Hosts may call this off the main thread, so it is nonisolated and only hops to main
  /// to stash the unit and build the view.
  nonisolated public func createAudioUnit(with componentDescription: AudioComponentDescription) throws -> AUAudioUnit {
    let unit = try SoundFontAudioUnit(componentDescription: componentDescription)
    DispatchQueue.main.async { [weak self] in
      self?.audioUnit = unit
      self?.installViewIfReady()
    }
    return unit
  }

  public override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    installViewIfReady()
  }

  public override var preferredContentSize: CGSize {
    get { CGSize(width: 800, height: 480) }
    set {}
  }

  private func installViewIfReady() {
    guard isViewLoaded, let audioUnit, hosting == nil else { return }
    let model = PlayerModel(audioUnit: audioUnit)
    let host = UIHostingController(rootView: PlayerView(model: model, showsKeyboardInitially: false))
    addChild(host)
    host.view.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(host.view)
    NSLayoutConstraint.activate([
      host.view.topAnchor.constraint(equalTo: view.topAnchor),
      host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
    ])
    host.didMove(toParent: self)
    hosting = host
  }
}
