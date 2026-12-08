//
//  SceneKitCharacterViewController+Updates.swift
//  SkinRenderKit
//

import SceneKit

extension SceneKitCharacterViewController {

  private func applySkinUpdate(path: String? = nil, image: NSImage? = nil) {
    if let path = path {
      // Skip if path unchanged
      guard skinTexturePath != path else { return }
      self.skinTexturePath = path
      skinFingerprint = nil
      loadTexture()
      if skinImage != nil {
        updateSkinGeometry()
      }
      return
    }

    if let image = image {
      // No longer short-circuit only through instance equality; allow external code to reuse the same NSImage instance but update its content
      // SwiftUI calls this on every view update: skip bitmaps identical to the current one
      let fingerprint = Self.fingerprint(of: image)
      if fingerprint != nil, fingerprint == skinFingerprint, skinImage != nil, skinTexturePath == nil { return }
      skinFingerprint = fingerprint
      self.skinImage = image
      self.skinTexturePath = nil
      updateSkinGeometry()
    }
  }

  private func applyCapeUpdate(path: String? = nil, image: NSImage? = nil) {
    if let path = path {
      // Return directly if path unchanged to avoid invalid refresh
      guard capeTexturePath != path else {
        return
      }
      self.capeTexturePath = path
      capeFingerprint = nil
      loadCapeTexture(from: path)
      // Update cape geometry only when image is successfully loaded
      if capeImage != nil {
        updateCapeGeometry()
      }
      return
    }

    if let image = image {
      // Allow the same instance to be passed again to support in-place modification of NSImage content
      // Skip bitmaps identical to the current one
      let fingerprint = Self.fingerprint(of: image)
      if fingerprint != nil, fingerprint == capeFingerprint, capeImage != nil, capeTexturePath == nil { return }
      capeFingerprint = fingerprint
      self.capeImage = image
      self.capeTexturePath = nil
      updateCapeGeometry()
    }
  }

  public func updateTexture(path: String) {
    applySkinUpdate(path: path)
  }

  public func updateTexture(image: NSImage) {
    applySkinUpdate(image: image)
  }

  public func updateBackgroundColor(_ color: NSColor) {
    // Skip if color unchanged
    guard backgroundColor != color else { return }
    self.backgroundColor = color
    layerView?.backgroundColor = color
  }

  public func updateCapeTexture(path: String) {
    applyCapeUpdate(path: path)
  }

  public func updateCapeTexture(image: NSImage) {
    applyCapeUpdate(image: image)
  }

  public func removeCapeTexture() {
    // Skip if already no cape
    guard capeImage != nil || capeTexturePath != nil else {
      return
    }
    self.capeImage = nil
    self.capeTexturePath = nil
    capeFingerprint = nil
    removeCapeGeometry()
  }

  public func updatePlayerModel(_ model: PlayerModel) {
    // Skip if model unchanged
    guard playerModel != model else { return }
    self.playerModel = model
    rebuildCharacter()
  }

  public func updateShowButtons(_ show: Bool) {
    guard self.debugMode != show else { return }
    self.debugMode = show

    if !show {
      allDebugButtons.forEach { $0.removeFromSuperview() }
    } else {
      setupUI()
    }
  }

  public func toggleCapeAnimation(_ enabled: Bool) {
    animationController.toggleCapeAnimation(enabled)
    refreshAnimations()
  }

  /// Update or create cape geometry based on current `capeImage` without rebuilding the entire character
  private func updateCapeGeometry() {
    guard let nodes = characterNodes else {
      return
    }
    guard let image = capeImage else {
      return
    }

    if let capeNode = nodes.cape, let geometry = capeNode.geometry {
      // Clean up old materials
      geometry.clearMaterialContents()
      geometry.materials = materialFactory.createCapeMaterials(from: image)
    } else {
      let capeNodes = nodeBuilder.buildCape(capeImage: image, parent: nodes.root)
      nodes.setCape(pivot: capeNodes.pivot, cape: capeNodes.cape)
      nodes.setCapeHidden(!showCape)
      // If cape animation is enabled, refresh the animation once
      animationController.refreshCapeSwayAnimation()
    }
    refreshLayers()
  }

  /// Remove cape geometry without rebuilding the entire character
  private func removeCapeGeometry() {
    guard let nodes = characterNodes else {
      return
    }

    if let pivot = nodes.capePivot {
      pivot.removeAllActions()
      pivot.removeFromParentNode()
    }

    // Clear node references to prevent animation controller from holding old nodes
    nodes.clearCape()
    animationController.toggleCapeAnimation(false)
    refreshLayers()
  }

  /// Only refresh materials based on current `skinImage` without rebuilding the entire character node
  private func updateSkinGeometry() {
    guard let nodes = characterNodes else {
      return
    }
    guard let image = skinImage else {
      return
    }
    
    // Clear texture cache to avoid using old skin cache results
    // This ensures new crop results are used each time the skin updates
    materialFactory.textureCache.clear()

    // Base geometry (SCNBox): clean up old materials then regenerate materials
    let baseNodes: [(node: SCNNode, materials: () -> [SCNMaterial])] = [
      (nodes.head, { self.materialFactory.createHeadMaterials(from: image, isHat: false) }),
      (nodes.body, { self.materialFactory.createBodyMaterials(from: image, isJacket: false) }),
      (nodes.rightArm, {
        self.materialFactory.createArmMaterials(from: image, isLeft: false, isSleeve: false, playerModel: self.playerModel)
      }),
      (nodes.leftArm, {
        self.materialFactory.createArmMaterials(from: image, isLeft: true, isSleeve: false, playerModel: self.playerModel)
      }),
      (nodes.rightLeg, { self.materialFactory.createLegMaterials(from: image, isLeft: false, isSleeve: false) }),
      (nodes.leftLeg, { self.materialFactory.createLegMaterials(from: image, isLeft: true, isSleeve: false) })
    ]
    for item in baseNodes {
      if let geometry = item.node.geometry {
        geometry.clearMaterialContents()
        geometry.materials = item.materials()
      }
    }

    // 2. Outer layer voxels (Hat / Jacket / Sleeves) completely rebuilt based on new skin texture
    nodeBuilder.rebuildOuterLayerVoxels(
      nodes,
      skinImage: image,
      playerModel: playerModel
    )
    refreshLayers()
  }

  /// FNV-1a over the image's bitmap (8 bytes at a time), nil if it cannot be read
  static func fingerprint(of image: NSImage) -> UInt64? {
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
}
