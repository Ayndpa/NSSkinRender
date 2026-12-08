//
//  SceneKitCharacterViewController+Convenience.swift
//  SkinRenderKit
//

import SceneKit

extension SceneKitCharacterViewController {

  public static func presentInNewWindow(
    playerModel: PlayerModel = .steve,
    backgroundColor: NSColor = .clear
  ) {
    let characterVC = SceneKitCharacterViewController(
      playerModel: playerModel,
      backgroundColor: backgroundColor
    )
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled, .closable, .resizable],
      backing: .buffered,
      defer: false
    )
    window.title = "SceneKit Minecraft Character - \(playerModel.displayName)"
    window.contentViewController = characterVC
    window.makeKeyAndOrderFront(nil)
  }
}

extension SceneKitCharacterViewController {

  /// Primary convenience initializer - shared setup
  private convenience init(
    skinTexturePath: String? = nil,
    skinImage: NSImage? = nil,
    capeTexturePath: String? = nil,
    capeImage: NSImage? = nil,
    playerModel: PlayerModel = .steve,
    backgroundColor: NSColor = .clear,
    debugMode: Bool = false
  ) {
    self.init()
    self.skinTexturePath = skinTexturePath
    self.skinImage = skinImage
    self.capeTexturePath = capeTexturePath
    self.capeImage = capeImage
    self.playerModel = playerModel
    self.backgroundColor = backgroundColor
    self.debugMode = debugMode

    if skinTexturePath != nil {
      loadTexture()
    }
    if let capeTexturePath = capeTexturePath {
      loadCapeTexture(from: capeTexturePath)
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
      skinTexturePath: texturePath,
      skinImage: nil,
      capeTexturePath: capeTexturePath,
      capeImage: nil,
      playerModel: playerModel,
      backgroundColor: backgroundColor,
      debugMode: debugMode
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
      skinTexturePath: nil,
      skinImage: skinImage,
      capeTexturePath: nil,
      capeImage: capeImage,
      playerModel: playerModel,
      backgroundColor: backgroundColor,
      debugMode: debugMode
    )
  }
}

