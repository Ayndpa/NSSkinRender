//
//  CharacterViewRepresentable.swift
//  SkinRenderKit
//
//  SwiftUI bridge for CharacterViewController
//

import AppKit
import SwiftUI

/// SwiftUI wrapper around `CharacterViewController`
public struct CharacterViewRepresentable: NSViewControllerRepresentable {

  let texturePath: String?
  let skinImage: NSImage?
  let capeImage: NSImage?
  let playerModel: PlayerModel
  let backgroundColor: NSColor
  let debugMode: Bool

  /// Initialize with an optional texture path for the skin
  public init(
    texturePath: String? = nil,
    capeImage: NSImage? = nil,
    playerModel: PlayerModel = .steve,
    backgroundColor: NSColor = .clear,
    debugMode: Bool = false
  ) {
    self.init(texturePath: texturePath, skinImage: nil, capeImage: capeImage,
              playerModel: playerModel, backgroundColor: backgroundColor, debugMode: debugMode)
  }

  /// Initialize with an in-memory skin
  public init(
    skinImage: NSImage,
    capeImage: NSImage? = nil,
    playerModel: PlayerModel = .steve,
    backgroundColor: NSColor = .clear,
    debugMode: Bool = false
  ) {
    self.init(texturePath: nil, skinImage: skinImage, capeImage: capeImage,
              playerModel: playerModel, backgroundColor: backgroundColor, debugMode: debugMode)
  }

  /// Either skin source; the image wins when both are given
  init(
    texturePath: String?,
    skinImage: NSImage?,
    capeImage: NSImage?,
    playerModel: PlayerModel,
    backgroundColor: NSColor,
    debugMode: Bool
  ) {
    self.texturePath = texturePath
    self.skinImage = skinImage
    self.capeImage = capeImage
    self.playerModel = playerModel
    self.backgroundColor = backgroundColor
    self.debugMode = debugMode
  }

  public func makeNSViewController(context: Context) -> CharacterViewController {
    let controller = CharacterViewController(texturePath: nil)
    updateNSViewController(controller, context: context)
    return controller
  }

  public func updateNSViewController(_ controller: CharacterViewController, context: Context) {
    controller.updatePlayerModel(playerModel)
    if let skinImage {
      controller.updateTexture(image: skinImage)
    } else if let texturePath {
      controller.updateTexture(path: texturePath)
    }
    if let capeImage {
      controller.updateCapeTexture(image: capeImage)
    } else {
      controller.removeCapeTexture()
    }
    controller.updateBackgroundColor(backgroundColor)
    controller.updateShowButtons(debugMode)
  }
}

@available(*, deprecated, renamed: "CharacterViewRepresentable")
public typealias SceneKitCharacterViewRepresentable = CharacterViewRepresentable
