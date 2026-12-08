//
//  CharacterMaterialFactory.swift
//  SkinRenderKit
//
//  Factory for creating SceneKit materials from Minecraft skin textures
//

import Metal
import SceneKit

/// Factory responsible for creating SCNMaterial arrays for character body parts
public final class CharacterMaterialFactory {

  /// Configuration for bottom face texture transformations
  public struct BottomFaceConfig {
    public var limbFlipMode: TextureProcessor.FlipMode
    public var limbRotate180: Bool
    public var headBodyFlipMode: TextureProcessor.FlipMode
    public var headBodyRotate180: Bool

    public init(
      limbFlipMode: TextureProcessor.FlipMode = .horizontal,
      limbRotate180: Bool = true,
      headBodyFlipMode: TextureProcessor.FlipMode = .horizontal,
      headBodyRotate180: Bool = true
    ) {
      self.limbFlipMode = limbFlipMode
      self.limbRotate180 = limbRotate180
      self.headBodyFlipMode = headBodyFlipMode
      self.headBodyRotate180 = headBodyRotate180
    }
  }

  /// Configuration for bottom face transforms
  public var bottomFaceConfig: BottomFaceConfig
  
  /// Texture cache: Used to cache crop results and transparency detection
  /// Internal access, allows CharacterNodeBuilder to share the same cache instance
  internal let textureCache: TextureCache
  
  /// Metal device used to back face textures with reusable `MTLTexture`s.
  ///
  /// When set (the view controller passes its `SCNView.device`), every face texture lives in
  /// one long-lived `MTLTexture` per face slot whose pixels are overwritten in place when the
  /// skin changes. Handing SceneKit a brand-new image object per face on every skin change
  /// makes it allocate new GPU textures without freeing the previous ones for as long as the
  /// renderer lives (~0.8 MB per skin switch). When `nil`, `CGImage`s are used as before.
  public var textureDevice: MTLDevice? {
    didSet {
      if textureDevice !== oldValue { faceTextures.removeAll() }
    }
  }

  /// Reusable face textures keyed by slot (layer + face index)
  private var faceTextures: [String: MTLTexture] = [:]

  /// Pre-created Phong lighting configuration (avoids recreating NSColor objects)
  private let basePhongAmbient = NSColor.white.withAlphaComponent(0.15)
  private let basePhongSpecular = NSColor.white.withAlphaComponent(0.2)
  private let outerPhongAmbient = NSColor.black.withAlphaComponent(0.2)
  private let outerPhongSpecular = NSColor.white.withAlphaComponent(0.1)

  public init(
    bottomFaceConfig: BottomFaceConfig = BottomFaceConfig(),
    textureCache: TextureCache? = nil
  ) {
    self.bottomFaceConfig = bottomFaceConfig
    self.textureCache = textureCache ?? TextureCache()
  }

  /// Create materials for the head (base or hat overlay)
  /// - Parameters:
  ///   - skinImage: The skin texture image
  ///   - isHat: Whether to create hat overlay materials
  /// - Returns: Array of 6 materials for each cube face
  public func createHeadMaterials(from skinImage: NSImage, isHat: Bool) -> [SCNMaterial] {
    let specs = isHat ? CubeFace.headHat : CubeFace.headBase
    return createMaterials(
      from: skinImage,
      specs: specs,
      layerName: isHat ? "hat" : "head",
      isOuter: isHat,
      isLimb: false
    )
  }

  /// Create materials for the body (base or jacket overlay)
  /// - Parameters:
  ///   - skinImage: The skin texture image
  ///   - isJacket: Whether to create jacket overlay materials
  /// - Returns: Array of 6 materials for each cube face
  public func createBodyMaterials(from skinImage: NSImage, isJacket: Bool) -> [SCNMaterial] {
    let specs = isJacket ? CubeFace.bodyJacket : CubeFace.bodyBase
    return createMaterials(
      from: skinImage,
      specs: specs,
      layerName: isJacket ? "jacket" : "body",
      isOuter: isJacket,
      isLimb: false
    )
  }

  /// Create materials for an arm (base or sleeve overlay)
  /// - Parameters:
  ///   - skinImage: The skin texture image
  ///   - isLeft: Whether this is the left arm
  ///   - isSleeve: Whether to create sleeve overlay materials
  ///   - playerModel: The player model type (affects arm width)
  /// - Returns: Array of 6 materials for each cube face
  public func createArmMaterials(
    from skinImage: NSImage,
    isLeft: Bool,
    isSleeve: Bool,
    playerModel: PlayerModel
  ) -> [SCNMaterial] {
    let armWidth = playerModel.armDimensions.width
    let specs = isSleeve
      ? CubeFace.armSleeve(isLeft: isLeft, armWidth: armWidth)
      : CubeFace.armBase(isLeft: isLeft, armWidth: armWidth)

    let layerName: String
    if isSleeve {
      layerName = isLeft ? "left_arm_sleeve" : "right_arm_sleeve"
    } else {
      layerName = isLeft ? "left_arm" : "right_arm"
    }

    return createMaterials(
      from: skinImage,
      specs: specs,
      layerName: layerName,
      isOuter: isSleeve,
      isLimb: true
    )
  }

  /// Create materials for a leg (base or sleeve overlay)
  /// - Parameters:
  ///   - skinImage: The skin texture image
  ///   - isLeft: Whether this is the left leg
  ///   - isSleeve: Whether to create sleeve overlay materials
  /// - Returns: Array of 6 materials for each cube face
  public func createLegMaterials(
    from skinImage: NSImage,
    isLeft: Bool,
    isSleeve: Bool
  ) -> [SCNMaterial] {
    let specs = isSleeve
      ? CubeFace.legSleeve(isLeft: isLeft)
      : CubeFace.legBase(isLeft: isLeft)

    let layerName: String
    if isSleeve {
      layerName = isLeft ? "left_leg_sleeve" : "right_leg_sleeve"
    } else {
      layerName = isLeft ? "left_leg" : "right_leg"
    }

    return createMaterials(
      from: skinImage,
      specs: specs,
      layerName: layerName,
      isOuter: isSleeve,
      isLimb: true
    )
  }

  /// Create materials for the cape
  /// - Parameter capeImage: The cape texture image
  /// - Returns: Array of 6 materials for each cube face
  public func createCapeMaterials(from capeImage: NSImage) -> [SCNMaterial] {
    var materials: [SCNMaterial] = []
    materials.reserveCapacity(6)  // Pre-allocate capacity

    for (index, spec) in CubeFace.cape.enumerated() {
      let material = SCNMaterial()

      // Optimization: Use texture cache to get crop results and transparency info
      let cropResult = textureCache.getOrCrop(
        image: capeImage,
        rect: spec.rect
      ) { image, rect in
        TextureProcessor.crop(image, rect: rect)
      }

      switch cropResult {
      case .success(let (croppedImage, _)):
        let finalImage: NSImage
        if spec.rotate180 {
          finalImage = (try? TextureProcessor.rotate(croppedImage, degrees: 180).get()) ?? croppedImage
        } else {
          finalImage = croppedImage
        }

        configureBaseMaterialProperties(material, image: finalImage, slot: "cape#\(index)")
        configureTransparency(material, transparency: 1.0, isDoubleSided: true)
        // Optimization: Use pre-created NSColor objects
        configurePhongLighting(
          material,
          shininess: 0.1,
          ambient: outerPhongAmbient,
          specular: outerPhongSpecular
        )

      case .failure:
        // Fallback material
        material.diffuse.contents = NSColor.red.withAlphaComponent(0.8)
        configureTransparency(material, transparency: 0.8, isDoubleSided: true)
        configurePhongLighting(material)
      }

      materials.append(material)
    }

    return materials
  }

  /// Create materials from texture specifications
  /// - Parameters:
  ///   - skinImage: The source texture image
  ///   - specs: Array of face specifications defining crop rectangles
  ///   - layerName: Name for debugging purposes
  ///   - isOuter: Whether this is an outer overlay layer
  ///   - isLimb: Whether this is a limb (affects bottom face transform)
  /// - Returns: Array of 6 materials for each cube face
  private func createMaterials(
    from skinImage: NSImage,
    specs: [CubeFace.Spec],
    layerName: String,
    isOuter: Bool,
    isLimb: Bool
  ) -> [SCNMaterial] {
    // Pre-allocate capacity to avoid array reallocation
    var materials: [SCNMaterial] = []
    materials.reserveCapacity(6)

    for (index, spec) in specs.enumerated() {
      let material = SCNMaterial()

      // Optimization: Use texture cache to get crop results and transparency info
      // Note: bottom face needs transform, transformed image won't be cached (or needs special handling)
      let needsTransform = index == 5  // bottom face
      
      let finalImage: NSImage
      let hasTransparency: Bool
      
      if needsTransform {
        // Bottom face needs transform, get crop result first
        let cropResult = textureCache.getOrCrop(
          image: skinImage,
          rect: spec.rect
        ) { image, rect in
          TextureProcessor.crop(image, rect: rect)
        }
        
        guard case .success(let (croppedImage, _)) = cropResult else {
          material.diffuse.contents = isOuter
            ? NSColor.blue.withAlphaComponent(0.5)
            : NSColor.red
          materials.append(material)
          continue
        }
        
        // Apply transform (transformed image doesn't use cache)
        let transformResult: Result<NSImage, TextureProcessor.Error>
        if isLimb {
          transformResult = TextureProcessor.applyBottomFaceTransform(
            croppedImage,
            flipMode: bottomFaceConfig.limbFlipMode,
            rotate180: bottomFaceConfig.limbRotate180
          )
        } else {
          transformResult = TextureProcessor.applyBottomFaceTransform(
            croppedImage,
            flipMode: bottomFaceConfig.headBodyFlipMode,
            rotate180: bottomFaceConfig.headBodyRotate180
          )
        }
        finalImage = (try? transformResult.get()) ?? croppedImage
        // After transform, need to re-detect transparency
        hasTransparency = TextureProcessor.hasTransparentPixels(finalImage)
      } else {
        // Other faces directly use cached results (including transparency info)
        let cropResult = textureCache.getOrCrop(
          image: skinImage,
          rect: spec.rect
        ) { image, rect in
          TextureProcessor.crop(image, rect: rect)
        }
        
        guard case .success(let (cropped, transparency)) = cropResult else {
          material.diffuse.contents = isOuter
            ? NSColor.blue.withAlphaComponent(0.5)
            : NSColor.red
          materials.append(material)
          continue
        }
        
        finalImage = cropped
        hasTransparency = transparency
      }

      configureBaseMaterialProperties(material, image: finalImage, slot: "\(layerName)#\(index)")

      // Set transparency for outer layers
      if isOuter {
        configureTransparency(
          material,
          transparency: hasTransparency ? 1.0 : 0.9,
          isDoubleSided: hasTransparency
        )
      }

      // Use Phong lighting model for enhanced depth and material quality
      // Optimization: Use pre-created NSColor objects, avoid recreating
      configurePhongLighting(
        material,
        shininess: 0.15,
        ambient: basePhongAmbient,
        specular: basePhongSpecular
      )

      materials.append(material)
    }

    return materials
  }

  /// Create material for elytra wing (plane-based rendering)
  /// - Parameters:
  ///   - elytraImage: The elytra texture image (64x32)
  ///   - isLeft: Whether this is the left wing
  /// - Returns: SCNMaterial for the wing plane
  public func createElytraWingMaterial(from elytraImage: NSImage, isLeft: Bool) -> SCNMaterial {
    let material = SCNMaterial()

    let spec = isLeft ? CubeFace.elytraLeftWing : CubeFace.elytraRightWing

    switch TextureProcessor.crop(elytraImage, rect: spec.rect) {
    case .success(let croppedImage):
      configureBaseMaterialProperties(material, image: croppedImage, slot: isLeft ? "elytra_left" : "elytra_right")
      configureTransparency(material, transparency: 1.0, isDoubleSided: true)
      // Optimization: Use pre-created NSColor objects
      configurePhongLighting(
        material,
        shininess: 0.2,
        ambient: outerPhongAmbient,
        specular: NSColor.white.withAlphaComponent(0.15)
      )

    case .failure:
      // Fallback material
      material.diffuse.contents = NSColor.purple.withAlphaComponent(0.8)
      configureTransparency(material, transparency: 0.8, isDoubleSided: true)
      configurePhongLighting(material)
    }

    return material
  }

  /// Configure base material properties for texture rendering
  /// - Parameters:
  ///   - material: The material to configure
  ///   - image: The texture image to apply
  private func configureBaseMaterialProperties(_ material: SCNMaterial, image: NSImage, slot: String) {
    material.diffuse.contents = textureContents(for: image, slot: slot)
    material.diffuse.magnificationFilter = .nearest
    material.diffuse.minificationFilter = .nearest
    material.diffuse.wrapS = .clamp
    material.diffuse.wrapT = .clamp
  }

  /// Contents for a face texture: a reused `MTLTexture` when a device is available,
  /// otherwise the image's backing `CGImage`.
  private func textureContents(for image: NSImage, slot: String) -> Any {
    guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
      return image
    }
    // Prefer the backing CGImage over NSImage: SceneKit uploads it as-is, whereas an NSImage
    // may be re-rasterized at screen scale and keeps extra cached representations alive.
    guard let device = textureDevice,
          let texture = updatedTexture(slot: slot, with: cgImage, device: device)
    else {
      return cgImage
    }
    return texture
  }

  /// Write `image` into the slot's texture, (re)creating it only when the size changes.
  private func updatedTexture(slot: String, with image: CGImage, device: MTLDevice) -> MTLTexture? {
    let width = image.width
    let height = image.height
    guard width > 0, height > 0,
          let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
    else {
      return nil
    }

    // Decode to premultiplied RGBA8 in sRGB, the same encoding SceneKit uses for images
    let bytesPerRow = width * 4
    var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
    let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
      guard let context = CGContext(
        data: buffer.baseAddress,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: bytesPerRow,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      ) else {
        return false
      }
      context.interpolationQuality = .none
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    guard drawn else { return nil }

    var texture = faceTextures[slot]
    if let existing = texture, existing.width != width || existing.height != height {
      texture = nil
    }
    if texture == nil {
      let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .rgba8Unorm_srgb,
        width: width,
        height: height,
        mipmapped: false
      )
      descriptor.usage = .shaderRead
      descriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
      guard let created = device.makeTexture(descriptor: descriptor) else { return nil }
      created.label = "SkinRenderKit.\(slot)"
      faceTextures[slot] = created
      texture = created
    }
    guard let texture else { return nil }

    // The SCNView may be drawing on its render thread; don't rewrite texels mid-frame
    SCNTransaction.lock()
    texture.replace(
      region: MTLRegionMake2D(0, 0, width, height),
      mipmapLevel: 0,
      withBytes: pixels,
      bytesPerRow: bytesPerRow
    )
    SCNTransaction.unlock()
    return texture
  }

  /// Drop all reusable face textures (e.g. when the view goes away)
  public func releaseTextures() {
    faceTextures.removeAll()
  }

  /// Configure Phong lighting model with specular highlights
  /// - Parameters:
  ///   - material: The material to configure
  ///   - shininess: Material shininess (0.0-1.0)
  ///   - ambient: Ambient color intensity
  ///   - specular: Specular highlight intensity
  private func configurePhongLighting(
    _ material: SCNMaterial,
    shininess: CGFloat = 0.1,
    ambient: NSColor = NSColor.black.withAlphaComponent(0.2),
    specular: NSColor = NSColor.white.withAlphaComponent(0.1)
  ) {
    material.lightingModel = .phong
    material.shininess = shininess
    material.ambient.contents = ambient
    material.specular.contents = specular
  }

  /// Configure transparency and blending for materials
  /// - Parameters:
  ///   - material: The material to configure
  ///   - transparency: Transparency value (0.0-1.0, where 1.0 is fully opaque)
  ///   - isDoubleSided: Whether the material should be double-sided
  private func configureTransparency(
    _ material: SCNMaterial,
    transparency: CGFloat = 1.0,
    isDoubleSided: Bool = false
  ) {
    material.transparency = transparency
    material.blendMode = .alpha
    if isDoubleSided {
      material.isDoubleSided = true
    }
  }
}
