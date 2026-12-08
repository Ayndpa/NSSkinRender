//
//  CharacterViewController.swift
//  SkinRenderKit
//
//  View controller that shows a Minecraft character, drawn with Core Animation
//

import AppKit

public final class CharacterViewController: NSViewController {

  private let layerView = CharacterLayerView(frame: .zero)

  private var skinImage: NSImage?
  private var capeImage: NSImage?
  /// Paths of the textures last loaded from disk, so repeated updates skip re-reading the file
  private var skinTexturePath: String?
  private var capeTexturePath: String?
  /// Fingerprints of the shown skin / cape bitmaps, so repeated SwiftUI updates skip rebuilding
  private var skinFingerprint: UInt64?
  private var capeFingerprint: UInt64?

  private var playerModel: PlayerModel = .steve
  private var backgroundColor: NSColor = .clear
  private var debugMode = false

  private var showOuterLayers = true
  private var showCape = true
  private var idleEnabled = true
  private var capeSwayEnabled = true

  // MARK: Init

  private init(
    skinImage: NSImage?,
    skinTexturePath: String?,
    capeImage: NSImage?,
    capeTexturePath: String?,
    playerModel: PlayerModel,
    backgroundColor: NSColor,
    debugMode: Bool
  ) {
    super.init(nibName: nil, bundle: nil)
    self.playerModel = playerModel
    self.backgroundColor = backgroundColor
    self.debugMode = debugMode
    if let skinImage {
      updateTexture(image: skinImage)
    } else if let skinTexturePath {
      updateTexture(path: skinTexturePath)
    }
    if let capeImage {
      updateCapeTexture(image: capeImage)
    } else if let capeTexturePath {
      updateCapeTexture(path: capeTexturePath)
    }
  }

  /// Init with texture paths (cape optional)
  public convenience init(
    texturePath: String? = nil,
    capeTexturePath: String? = nil,
    playerModel: PlayerModel = .steve,
    backgroundColor: NSColor = .clear,
    debugMode: Bool = false
  ) {
    self.init(
      skinImage: nil, skinTexturePath: texturePath, capeImage: nil, capeTexturePath: capeTexturePath,
      playerModel: playerModel, backgroundColor: backgroundColor, debugMode: debugMode
    )
  }

  /// Init with in-memory images (cape optional)
  public convenience init(
    skinImage: NSImage,
    capeImage: NSImage? = nil,
    playerModel: PlayerModel = .steve,
    backgroundColor: NSColor = .clear,
    debugMode: Bool = false
  ) {
    self.init(
      skinImage: skinImage, skinTexturePath: nil, capeImage: capeImage, capeTexturePath: nil,
      playerModel: playerModel, backgroundColor: backgroundColor, debugMode: debugMode
    )
  }

  public required init?(coder: NSCoder) {
    super.init(coder: coder)
  }

  public static func presentInNewWindow(
    playerModel: PlayerModel = .steve,
    backgroundColor: NSColor = .clear
  ) {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled, .closable, .resizable],
      backing: .buffered,
      defer: false
    )
    window.title = "Minecraft Character - \(playerModel.displayName)"
    window.contentViewController = CharacterViewController(playerModel: playerModel, backgroundColor: backgroundColor)
    window.makeKeyAndOrderFront(nil)
  }

  // MARK: View

  public override func loadView() {
    let container = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    layerView.frame = container.bounds
    layerView.autoresizingMask = [.width, .height]
    layerView.backgroundColor = backgroundColor
    container.addSubview(layerView)
    view = container
  }

  public override func viewDidLoad() {
    super.viewDidLoad()
    updateDebugButtons()
    rebuild()
  }

  /// Build the character from the current textures and options and show it
  private func rebuild() {
    guard isViewLoaded else { return }
    let model = skinImage.flatMap {
      SkinLayerModelBuilder.build(
        skin: $0, cape: capeImage, playerModel: playerModel,
        showOuterLayers: showOuterLayers, showCape: showCape
      )
    }
    layerView.display(model: model, state: animationState)
  }

  private var animationState: SkinAnimationState {
    SkinAnimationState(idle: idleEnabled, capeSway: capeSwayEnabled && showCape && capeImage != nil)
  }

  private func refreshAnimations() {
    guard isViewLoaded else { return }
    layerView.update(state: animationState)
  }

  // MARK: Updates

  public func updateTexture(path: String) {
    guard path != skinTexturePath else { return }
    skinTexturePath = path
    if let image = NSImage(contentsOfFile: path) { setSkin(image) }
  }

  public func updateTexture(image: NSImage) {
    skinTexturePath = nil
    setSkin(image)
  }

  public func updateCapeTexture(path: String) {
    guard path != capeTexturePath else { return }
    capeTexturePath = path
    if let image = NSImage(contentsOfFile: path) { setCape(image) }
  }

  public func updateCapeTexture(image: NSImage) {
    capeTexturePath = nil
    setCape(image)
  }

  public func removeCapeTexture() {
    guard capeImage != nil || capeTexturePath != nil else { return }
    capeImage = nil
    capeTexturePath = nil
    capeFingerprint = nil
    rebuild()
  }

  public func updatePlayerModel(_ model: PlayerModel) {
    guard playerModel != model else { return }
    playerModel = model
    updateDebugButtons()
    rebuild()
  }

  public func updateBackgroundColor(_ color: NSColor) {
    guard backgroundColor != color else { return }
    backgroundColor = color
    layerView.backgroundColor = color
  }

  public func updateShowButtons(_ show: Bool) {
    guard debugMode != show else { return }
    debugMode = show
    updateDebugButtons()
  }

  public func toggleCapeAnimation(_ enabled: Bool) {
    capeSwayEnabled = enabled
    updateDebugButtons()
    refreshAnimations()
  }

  private func setSkin(_ image: NSImage) {
    let fingerprint = Self.fingerprint(of: image)
    guard fingerprint == nil || fingerprint != skinFingerprint else { return }
    skinFingerprint = fingerprint
    skinImage = image
    rebuild()
  }

  private func setCape(_ image: NSImage) {
    let fingerprint = Self.fingerprint(of: image)
    guard fingerprint == nil || fingerprint != capeFingerprint else { return }
    capeFingerprint = fingerprint
    capeImage = image
    rebuild()
  }

  /// FNV-1a over the image's bitmap (8 bytes at a time), nil if it cannot be read
  private static func fingerprint(of image: NSImage) -> UInt64? {
    guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
          let data = cg.dataProvider?.data,
          let bytes = CFDataGetBytePtr(data)
    else { return nil }
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    hash = (hash ^ UInt64(cg.width)) &* 0x100_0000_01b3
    hash = (hash ^ UInt64(cg.height)) &* 0x100_0000_01b3
    let count = CFDataGetLength(data)
    let raw = UnsafeRawPointer(bytes)
    var i = 0
    while i + 8 <= count {
      hash = (hash ^ raw.loadUnaligned(fromByteOffset: i, as: UInt64.self)) &* 0x100_0000_01b3
      i += 8
    }
    while i < count {
      hash = (hash ^ UInt64(bytes[i])) &* 0x100_0000_01b3
      i += 1
    }
    return hash
  }

  // MARK: Debug buttons

  private lazy var debugButtons: [NSButton] = [
    makeDebugButton(y: 20, action: #selector(toggleOuterLayers)),
    makeDebugButton(y: 60, action: #selector(switchModelType)),
    makeDebugButton(y: 100, action: #selector(toggleCape)),
    makeDebugButton(y: 140, action: #selector(toggleCapeAnimationAction)),
    makeDebugButton(y: 180, action: #selector(toggleIdleAnimationAction)),
  ]

  private func makeDebugButton(y: CGFloat, action: Selector) -> NSButton {
    let button = NSButton(frame: NSRect(x: 20, y: y, width: 130, height: 30))
    button.bezelStyle = .rounded
    button.target = self
    button.action = action
    button.autoresizingMask = [.maxXMargin, .maxYMargin]
    return button
  }

  /// Show or hide the debug buttons and keep their titles in step with the options
  private func updateDebugButtons() {
    guard isViewLoaded else { return }
    let titles = [
      showOuterLayers ? "Hide Outer Layers" : "Show Outer Layers",
      "Switch to \(playerModel == .steve ? "Alex" : "Steve")",
      showCape ? "Hide Cape" : "Show Cape",
      capeSwayEnabled ? "Disable Animation" : "Enable Animation",
      idleEnabled ? "Stop Idle" : "Start Idle",
    ]
    for (button, title) in zip(debugButtons, titles) {
      button.title = title
      if debugMode, button.superview == nil {
        view.addSubview(button)
      } else if !debugMode {
        button.removeFromSuperview()
      }
    }
  }

  @objc private func toggleOuterLayers() {
    showOuterLayers.toggle()
    updateDebugButtons()
    rebuild()
  }

  @objc private func switchModelType() {
    updatePlayerModel(playerModel == .steve ? .alex : .steve)
  }

  @objc private func toggleCape() {
    showCape.toggle()
    updateDebugButtons()
    rebuild()
  }

  @objc private func toggleCapeAnimationAction() {
    toggleCapeAnimation(!capeSwayEnabled)
  }

  @objc private func toggleIdleAnimationAction() {
    idleEnabled.toggle()
    updateDebugButtons()
    refreshAnimations()
  }
}

@available(*, deprecated, renamed: "CharacterViewController")
public typealias SceneKitCharacterViewController = CharacterViewController
