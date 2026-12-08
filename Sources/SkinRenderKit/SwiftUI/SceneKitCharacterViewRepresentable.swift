//
//  SceneKitCharacterViewRepresentable.swift
//  SkinRenderKit
//
//  SwiftUI bridge for NSViewController-based character rendering
//

import AppKit
import SwiftUI

/// SwiftUI bridge for wrapping NSViewController to render Minecraft character skins
/// This representable allows integration of SceneKit-based character rendering into SwiftUI views
public struct SceneKitCharacterViewRepresentable: NSViewControllerRepresentable {
  
  // Note: NSViewControllerRepresentable doesn't require Equatable, but implementing it
  // helps SwiftUI detect changes more reliably, especially for Optional properties

  let texturePath: String?
  let skinImage: NSImage?
  let capeImage: NSImage?
  let playerModel: PlayerModel
  let backgroundColor: NSColor
  let debugMode: Bool

  /// Initialize with optional texture path for skin
  public init(
    texturePath: String? = nil,
    capeImage: NSImage? = nil,
    playerModel: PlayerModel = .steve,
    backgroundColor: NSColor = .clear,
    debugMode: Bool = false
  ) {
    self.texturePath = texturePath
    self.skinImage = nil
    self.capeImage = capeImage
    self.playerModel = playerModel
    self.backgroundColor = backgroundColor
    self.debugMode = debugMode
  }

  /// Initialize with direct NSImage textures
  public init(
    skinImage: NSImage,
    capeImage: NSImage? = nil,
    playerModel: PlayerModel = .steve,
    backgroundColor: NSColor = .clear,
    debugMode: Bool = false
  ) {
    self.texturePath = nil
    self.skinImage = skinImage
    self.capeImage = capeImage
    self.playerModel = playerModel
    self.backgroundColor = backgroundColor
    self.debugMode = debugMode
  }

  /// Initialize with mixed texture inputs (path for skin, image for cape)
  public init(
    texturePath: String? = nil,
    capeImage: NSImage,
    playerModel: PlayerModel = .steve,
    backgroundColor: NSColor = .clear,
    debugMode: Bool = false
  ) {
    self.texturePath = texturePath
    self.skinImage = nil
    self.capeImage = capeImage
    self.playerModel = playerModel
    self.backgroundColor = backgroundColor
    self.debugMode = debugMode
  }

  public func makeNSViewController(context: Context) -> SceneKitCharacterViewController {
    let controller: SceneKitCharacterViewController

    // Create controller based on available texture data
    if let skinImage = skinImage {
      controller = SceneKitCharacterViewController(
        skinImage: skinImage,
        capeImage: capeImage,
        playerModel: playerModel,
        backgroundColor: backgroundColor,
        debugMode: debugMode
      )
    } else if let texturePath = texturePath {
      controller = SceneKitCharacterViewController(
        texturePath: texturePath,
        capeTexturePath: nil,
        playerModel: playerModel,
        backgroundColor: backgroundColor,
        debugMode: debugMode
      )
    } else {
      controller = SceneKitCharacterViewController(
        playerModel: playerModel,
        backgroundColor: backgroundColor,
        debugMode: debugMode
      )
    }

    // If capeImage exists, set property directly (before view loads)
    controller.capeImage = capeImage
    controller.capeTexturePath = nil

    return controller
  }

  public func updateNSViewController(
    _ nsViewController: SceneKitCharacterViewController,
    context: Context
  ) {
    // Update player model
    nsViewController.updatePlayerModel(playerModel)

    // Update skin texture
    if let skinImage = skinImage {
      nsViewController.updateTexture(image: skinImage)
    } else if let texturePath = texturePath {
      nsViewController.updateTexture(path: texturePath)
    }

    // Update cape texture (only via image memory)
    if let capeImage = capeImage {
      nsViewController.updateCapeTexture(image: capeImage)
    } else {
      nsViewController.removeCapeTexture()
    }

    // Update background
    nsViewController.updateBackgroundColor(backgroundColor)
  }
  
  /// Called when SwiftUI view is removed, ensures resources are released
  public static func dismantleNSViewController(
    _ nsViewController: SceneKitCharacterViewController,
    coordinator: Void
  ) {
    // Ensure resources are cleaned up when view is removed
    // viewWillDisappear and viewDidDisappear are called automatically, but this is an additional safeguard
    nsViewController.cleanupResources()
  }
}
