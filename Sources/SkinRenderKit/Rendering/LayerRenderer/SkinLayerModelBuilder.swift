//
//  SkinLayerModelBuilder.swift
//  SkinRenderKit
//
//  Builds the layer model straight from the skin and cape pixels: one textured box per body
//  part, plus the outer layer as voxels (each visible pixel a small box, runs of same-colored
//  pixels merged) to give it depth.
//

import AppKit
import simd

/// A skin or cape decoded once to premultiplied sRGB RGBA8, row 0 = top of the image
struct SkinBitmap {
  let width: Int
  let height: Int
  private let pixels: [UInt8]

  init?(_ image: NSImage) {
    guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
          cgImage.width > 0, cgImage.height > 0,
          let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
    else { return nil }
    let w = cgImage.width, h = cgImage.height
    var pixels = [UInt8](repeating: 0, count: w * h * 4)
    let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
      guard let context = CGContext(
        data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
        space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      ) else { return false }
      context.interpolationQuality = .none
      context.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
      return true
    }
    guard drawn else { return nil }
    self.width = w
    self.height = h
    self.pixels = pixels
  }

  func contains(_ rect: CGRect) -> Bool {
    rect.width > 0 && rect.height > 0 && CGRect(x: 0, y: 0, width: width, height: height).contains(rect)
  }

  /// Premultiplied RGBA of one pixel
  func rgba(_ x: Int, _ y: Int) -> SIMD4<UInt8> {
    let i = (y * width + x) * 4
    return SIMD4(pixels[i], pixels[i + 1], pixels[i + 2], pixels[i + 3])
  }

  /// Linear albedo and coverage of a region, optionally mirrored; nil if it lies outside
  func faceTexture(_ rect: CGRect, mirrorX: Bool = false, mirrorY: Bool = false) -> SkinFaceTexture? {
    guard contains(rect) else { return nil }
    let x0 = Int(rect.minX), y0 = Int(rect.minY), w = Int(rect.width), h = Int(rect.height)
    var albedo = [SIMD3<Float>](repeating: .zero, count: w * h)
    var alpha = [Float](repeating: 0, count: w * h)
    var sum = SIMD3<Float>(repeating: 0), covered: Float = 0
    var opaque = true
    for row in 0..<h {
      for col in 0..<w {
        let p = rgba(x0 + (mirrorX ? w - 1 - col : col), y0 + (mirrorY ? h - 1 - row : row))
        let i = row * w + col
        let a = Float(p.w) / 255
        alpha[i] = a
        if a < 0.999 { opaque = false }
        guard a > 0 else { continue }
        // Un-premultiply, then linearize
        func channel(_ v: UInt8) -> Float { SkinColor.srgbToLinear(min(1, Float(v) / 255 / a)) }
        let c = SIMD3(channel(p.x), channel(p.y), channel(p.z))
        albedo[i] = c
        sum += c * a
        covered += a
      }
    }
    return SkinFaceTexture(
      width: w, height: h, albedo: albedo, alpha: alpha, isOpaque: opaque,
      mean: covered > 0 ? sum / covered : SIMD3(repeating: 0.5)
    )
  }
}

enum SkinLayerModelBuilder {

  /// Build the character in its rest pose. Returns nil when the skin cannot be decoded.
  static func build(
    skin: NSImage,
    cape: NSImage?,
    playerModel: PlayerModel,
    showOuterLayers: Bool,
    showCape: Bool
  ) -> SkinLayerModel? {
    guard let skinBitmap = SkinBitmap(skin) else { return nil }
    let capeBitmap = showCape ? cape.flatMap(SkinBitmap.init) : nil

    var rig = SkinRig(rootPlacement:
      SkinPose.translation(SIMD3(0, CharacterDimensions.globalYOffset, 0))
      * simd_float4x4(diagonal: SIMD4(SIMD3(repeating: CharacterDimensions.globalScale), 1))
    )
    var faces: [SkinFace] = []
    for part in parts(playerModel: playerModel, hasCape: capeBitmap != nil) {
      guard let bitmap = part.isCape ? capeBitmap : skinBitmap else { continue }
      rig.restPosition[part.bone] = part.position
      rig.restEuler[part.bone] = part.euler

      var boneFaces = (0..<6).map { side in
        texturedFace(part, side: side, bitmap: bitmap)
      }
      if showOuterLayers, let overlay = part.overlay {
        boneFaces += voxelFaces(part.bone, overlay: overlay, bitmap: skinBitmap)
      }
      faces += cullHidden(boneFaces, baseBox: (part.center, part.size / 2))
    }

    return SkinLayerModel(
      faces: faces,
      rig: rig,
      lights: lights,
      camera: SkinCamera(
        position: CharacterDimensions.cameraPosition,
        target: CharacterDimensions.cameraTarget,
        fieldOfView: .pi / 3
      ),
      bones: Set(rig.restPosition.keys)
    )
  }

  // MARK: Parts

  /// One bone: a solid textured box and, optionally, its voxelized outer layer
  private struct Part {
    let bone: SkinBone
    /// Pivot in the character root's space
    let position: SIMD3<Float>
    var euler = SIMD3<Float>(repeating: 0)
    /// Box center and size in the bone's space
    let center: SIMD3<Float>
    let size: SIMD3<Float>
    let specs: [CubeFace.Spec]
    /// Phong material of the box: the cape is a bit less shiny and drawn from both sides
    var isCape = false
    var overlay: Overlay?
  }

  private struct Overlay {
    let center: SIMD3<Float>
    let size: SIMD3<Float>
    /// Size of the solid box underneath
    let baseSize: SIMD3<Float>
    let thickness: Float
    let specs: [CubeFace.Spec]
  }

  private static func parts(playerModel: PlayerModel, hasCape: Bool) -> [Part] {
    let head = CharacterDimensions.headSize
    var parts = [
      Part(
        bone: .head, position: SIMD3(0, CharacterDimensions.headY, 0),
        center: .zero, size: SIMD3(repeating: head), specs: CubeFace.headBase,
        overlay: Overlay(center: .zero, size: SIMD3(repeating: CharacterDimensions.hatSize),
                         baseSize: SIMD3(repeating: head), thickness: 0.5, specs: CubeFace.headHat)
      ),
      Part(
        bone: .body, position: SIMD3(0, CharacterDimensions.bodyY, 0),
        center: .zero, size: CharacterDimensions.bodySize, specs: CubeFace.bodyBase,
        overlay: Overlay(center: .zero, size: CharacterDimensions.jacketSize,
                         baseSize: CharacterDimensions.bodySize, thickness: 0.25, specs: CubeFace.bodyJacket)
      ),
    ]

    let armWidth = CGFloat(playerModel.armSize.x)
    let arms = playerModel.armPositions, legs = playerModel.legPositions
    for (bone, attach, isArm, isLeft) in [
      (SkinBone.rightArm, arms.right, true, false), (SkinBone.leftArm, arms.left, true, true),
      (SkinBone.rightLeg, legs.right, false, false), (SkinBone.leftLeg, legs.left, false, true),
    ] {
      let size = isArm ? playerModel.armSize : playerModel.legSize
      // Limbs hang from the shoulder / hip. Left and right limbs sit a hair apart so faces that
      // would otherwise share a plane (legs side by side) don't fight over the same depth.
      let side: Float = isLeft ? 1 : -1
      let center = SIMD3<Float>(-0.01 * side, -size.y / 2, 0.01 * side)
      parts.append(Part(
        bone: bone,
        position: attach + SIMD3(0, isArm ? size.y / 2 : 0, 0),
        center: center,
        size: size,
        specs: isArm ? CubeFace.armBase(isLeft: isLeft, armWidth: armWidth) : CubeFace.legBase(isLeft: isLeft),
        overlay: Overlay(
          center: center + SIMD3(0, 0, 0.01 * side),
          size: isArm ? playerModel.armSleeveSize : playerModel.legSleeveSize,
          baseSize: size,
          thickness: 0.25,
          specs: isArm ? CubeFace.armSleeve(isLeft: isLeft, armWidth: armWidth) : CubeFace.legSleeve(isLeft: isLeft)
        )
      ))
    }

    if hasCape {
      parts.append(Part(
        bone: .cape, position: CharacterDimensions.capePivot,
        euler: SIMD3(CharacterDimensions.capeBaseAngle, 0, 0),
        center: SIMD3(0, CharacterDimensions.capeYOffset, 0), size: CharacterDimensions.capeSize,
        specs: CubeFace.cape, isCape: true
      ))
    }
    return parts
  }

  // MARK: Boxes

  /// Box sides in `CubeFace` order (front, right, back, left, top, bottom): outward normal and
  /// the directions of the face image's right (u) and up (v) edges, as seen from outside
  private static let sides: [(normal: SIMD3<Float>, u: SIMD3<Float>, v: SIMD3<Float>)] = [
    (SIMD3(0, 0, 1), SIMD3(1, 0, 0), SIMD3(0, 1, 0)),
    (SIMD3(1, 0, 0), SIMD3(0, 0, -1), SIMD3(0, 1, 0)),
    (SIMD3(0, 0, -1), SIMD3(-1, 0, 0), SIMD3(0, 1, 0)),
    (SIMD3(-1, 0, 0), SIMD3(0, 0, 1), SIMD3(0, 1, 0)),
    (SIMD3(0, 1, 0), SIMD3(1, 0, 0), SIMD3(0, 0, -1)),
    (SIMD3(0, -1, 0), SIMD3(1, 0, 0), SIMD3(0, 0, 1)),
  ]

  /// Phong highlight strength of the solid boxes
  private static let specular: Float = 0.8

  private static func texturedFace(_ part: Part, side: Int, bitmap: SkinBitmap) -> SkinFace {
    let s = sides[side]
    let spec = part.specs[side]
    let u = s.u * part.size, v = s.v * part.size
    let origin = part.center + s.normal * part.size / 2 - (u + v) / 2

    // Bottom faces are stored upside down; `rotate180` (the cape's bottom) turns them around
    guard let texture = bitmap.faceTexture(spec.rect, mirrorX: spec.rotate180, mirrorY: spec.face == .bottom) else {
      // Region missing from the image (e.g. the left limbs of a legacy 64x32 skin)
      return solidFace(part.bone, center: part.center, size: part.size, normal: s.normal,
                       color: SIMD4(1, 0, 0, 1), doubleSided: false)
    }
    return SkinFace(
      bone: part.bone, origin: origin, u: u, v: v, normal: s.normal, texture: texture,
      color: SIMD4(repeating: 1), isPhong: true,
      shininess: (part.isCape ? 0.1 : 0.15) * 128, specular: specular,
      doubleSided: part.isCape && !texture.isOpaque
    )
  }

  /// An untextured box side, with u × v along the normal
  private static func solidFace(
    _ bone: SkinBone, center: SIMD3<Float>, size: SIMD3<Float>, normal n: SIMD3<Float>,
    color: SIMD4<Float>, doubleSided: Bool
  ) -> SkinFace {
    var a = SIMD3<Float>(repeating: 0), b = SIMD3<Float>(repeating: 0)
    switch dominantAxis(n) {
    case 0: a.z = size.z; b.y = size.y
    case 1: a.x = size.x; b.z = size.z
    default: a.x = size.x; b.y = size.y
    }
    if simd_dot(simd_cross(a, b), n) < 0 { a = -a }
    let faceCenter = center + n * size / 2
    return SkinFace(
      bone: bone, origin: faceCenter - (a + b) / 2, u: a, v: b, normal: n, texture: nil,
      color: color, isPhong: false, shininess: 1, specular: 0, doubleSided: doubleSided
    )
  }

  // MARK: Voxels

  /// Side order of opaque voxels: +X, -X, +Y, -Y, +Z, -Z (translucent ones use `sides` order)
  private static let opaqueVoxelNormals: [SIMD3<Float>] = [
    SIMD3(1, 0, 0), SIMD3(-1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, -1, 0), SIMD3(0, 0, 1), SIMD3(0, 0, -1),
  ]
  private static let translucentVoxelNormals = sides.map(\.normal)

  /// Faces of an outer layer: opaque voxels first, then the semi-transparent ones, which are
  /// drawn from both sides
  private static func voxelFaces(_ bone: SkinBone, overlay: Overlay, bitmap: SkinBitmap) -> [SkinFace] {
    var opaque: [SkinFace] = [], translucent: [SkinFace] = []
    forEachVoxel(overlay, bitmap: bitmap) { center, size, rgba in
      let isOpaque = rgba.w == 255
      // Premultiplied components, as the voxels have always been colored
      let color = SIMD4(
        SkinColor.linearTable[Int(rgba.x)], SkinColor.linearTable[Int(rgba.y)], SkinColor.linearTable[Int(rgba.z)],
        isOpaque ? 1 : Float(rgba.w) / 255
      )
      for normal in isOpaque ? opaqueVoxelNormals : translucentVoxelNormals {
        let face = solidFace(bone, center: overlay.center + center, size: size, normal: normal,
                             color: color, doubleSided: !isOpaque)
        if isOpaque { opaque.append(face) } else { translucent.append(face) }
      }
    }
    return opaque + translucent
  }

  /// Walk the visible pixels of every face of an outer layer, one voxel box per run of
  /// same-colored pixels in a row. Box centers are relative to the overlay's center.
  private static func forEachVoxel(
    _ overlay: Overlay,
    bitmap: SkinBitmap,
    _ body: (_ center: SIMD3<Float>, _ size: SIMD3<Float>, _ rgba: SIMD4<UInt8>) -> Void
  ) {
    let box = SIMD3<Double>(overlay.size), base = SIMD3<Double>(overlay.baseSize)
    let diff = box - base
    // Size difference per face: [front, right, back, left, top, bottom]
    let faceSizeDifferences = [diff.z, diff.x, diff.z, diff.x, diff.y, diff.y]
    let thickness = Double(overlay.thickness)
    let half = box / 2

    for (faceIndex, spec) in overlay.specs.enumerated() where bitmap.contains(spec.rect) {
      let width = Int(spec.rect.width), height = Int(spec.rect.height)
      let x0 = Int(spec.rect.minX), y0 = Int(spec.rect.minY)

      let offsetX = (box.x - Double(width)) / 2
      let offsetY = (box.y - Double(height)) / 2
      let offsetZ = (box.z - Double(width)) / 2
      let offsetZH = (box.z - Double(height)) / 2
      let startX = -half.x + offsetX + 0.5
      let startY = half.y - offsetY - 0.5
      let startZ = -half.z + offsetZ + 0.5
      let startZH = -half.z + offsetZH + 0.5

      var offset = thickness / 2 - faceSizeDifferences[faceIndex] / 2
      if abs(offset) < 0.001 { offset = 0.01 }

      for y in 0..<height {
        forEachRun(bitmap, x0: x0, y: y0 + y, width: width) { startPx, endPx, rgba in
          let mergedWidth = Double(endPx - startPx)
          let centerOffset = Double(startPx + endPx - 1) / 2
          let rowY = startY - Double(y)

          let center: SIMD3<Double>, size: SIMD3<Double>
          switch faceIndex {
          case 0: // front (+Z)
            center = SIMD3(startX + centerOffset, rowY, half.z + offset)
            size = SIMD3(mergedWidth, 1, thickness)
          case 1: // right (+X), Z reversed
            center = SIMD3(half.x + offset, rowY, half.z - offsetZ - 0.5 - centerOffset)
            size = SIMD3(thickness, 1, mergedWidth)
          case 2: // back (-Z), X reversed
            center = SIMD3(half.x - offsetX - 0.5 - centerOffset, rowY, -half.z - offset)
            size = SIMD3(mergedWidth, 1, thickness)
          case 3: // left (-X)
            center = SIMD3(-half.x - offset, rowY, startZ + centerOffset)
            size = SIMD3(thickness, 1, mergedWidth)
          case 4: // top (+Y)
            center = SIMD3(startX + centerOffset, half.y + offset, half.z - offsetZH - 0.5 - Double(y))
            size = SIMD3(mergedWidth, thickness, 1)
          default: // bottom (-Y), X reversed
            center = SIMD3(half.x - offsetX - 0.5 - centerOffset, -half.y - offset, startZH + Double(y))
            size = SIMD3(mergedWidth, thickness, 1)
          }
          body(SIMD3<Float>(center), SIMD3<Float>(size), rgba)
        }
      }
    }
  }

  /// Walk one row of pixels, merging consecutive non-transparent pixels of the same color.
  /// Calls `body(startX, endX /* exclusive */, rgba)` per run; the first pixel's alpha wins.
  private static func forEachRun(
    _ bitmap: SkinBitmap, x0: Int, y: Int, width: Int,
    _ body: (Int, Int, SIMD4<UInt8>) -> Void
  ) {
    var start = -1
    var current = SIMD4<UInt8>(repeating: 0)
    for x in 0..<width {
      let rgba = bitmap.rgba(x0 + x, y)
      if rgba.w == 0 {
        if start >= 0 { body(start, x, current) }
        start = -1
        continue
      }
      if start >= 0, rgba.x == current.x, rgba.y == current.y, rgba.z == current.z { continue }
      if start >= 0 { body(start, x, current) }
      start = x
      current = rgba
    }
    if start >= 0 { body(start, width, current) }
  }

  // MARK: Hidden faces

  /// Drop faces nobody can see from outside: voxel faces lying on the solid box and pointing
  /// into it, and pairs of touching voxel faces that face each other.
  private static func cullHidden(
    _ faces: [SkinFace],
    baseBox: (center: SIMD3<Float>, half: SIMD3<Float>)
  ) -> [SkinFace] {
    var keep = [Bool](repeating: true, count: faces.count)

    for (i, face) in faces.enumerated() {
      let axis = dominantAxis(face.normal)
      let offset = face.center - baseBox.center
      // Pointing toward the box and sitting on (or outside) its surface on that axis
      guard face.normal[axis] * offset[axis] < 0,
            abs(offset[axis]) >= baseBox.half[axis] - 0.05,
            abs(offset[axis]) <= baseBox.half[axis] + 0.05
      else { continue }
      // Only when the face is within the box's extent on the other two axes
      var inside = true
      for other in 0..<3 where other != axis {
        let lo = min(face.origin[other], face.origin[other] + face.u[other] + face.v[other])
        let hi = max(face.origin[other], face.origin[other] + face.u[other] + face.v[other])
        if lo < baseBox.center[other] - baseBox.half[other] - 0.05
          || hi > baseBox.center[other] + baseBox.half[other] + 0.05 {
          inside = false
        }
      }
      if inside { keep[i] = false }
    }

    // Touching pairs: same plane, same rectangle, opposite normals
    struct Key: Hashable { let x: Int32, y: Int32, z: Int32, axis: Int, sx: Int32, sy: Int32 }
    func key(_ f: SkinFace) -> Key {
      let c = f.center * 1000
      let extentU = simd_length(f.u) * 1000, extentV = simd_length(f.v) * 1000
      return Key(
        x: Int32(c.x.rounded()), y: Int32(c.y.rounded()), z: Int32(c.z.rounded()),
        axis: dominantAxis(f.normal),
        sx: Int32(min(extentU, extentV).rounded()), sy: Int32(max(extentU, extentV).rounded())
      )
    }
    var byKey: [Key: [Int]] = [:]
    for (i, face) in faces.enumerated() where keep[i] && face.texture == nil && !face.isTranslucentSolid {
      byKey[key(face), default: []].append(i)
    }
    for group in byKey.values where group.count > 1 {
      var positive = group.filter { faces[$0].normal[dominantAxis(faces[$0].normal)] > 0 }
      var negative = group.filter { faces[$0].normal[dominantAxis(faces[$0].normal)] < 0 }
      while let a = positive.popLast(), let b = negative.popLast() {
        keep[a] = false
        keep[b] = false
      }
    }

    return faces.enumerated().filter { keep[$0.offset] }.map(\.element)
  }

  static func dominantAxis(_ n: SIMD3<Float>) -> Int {
    let a = simd_abs(n)
    return a.x >= a.y && a.x >= a.z ? 0 : (a.y >= a.z ? 1 : 2)
  }

  // MARK: Lights

  /// Soft warm key light (casts the shadows) from the side-front, a cool fill from the other
  /// side, a dim rim light from behind and a little light from above
  private static let lights: [SkinLight] = [
    light(.ambient, NSColor(white: 0.9, alpha: 1), intensity: 200),
    light(.directional, NSColor(red: 1.0, green: 0.97, blue: 0.92, alpha: 1), intensity: 1200,
          euler: SIMD3(-.pi / 4, .pi / 5, 0), shadowStrength: 0.55),
    light(.directional, NSColor(red: 0.92, green: 0.96, blue: 1.0, alpha: 1), intensity: 500,
          euler: SIMD3(-.pi / 4, -.pi / 5, 0)),
    light(.directional, NSColor(white: 1, alpha: 1), intensity: 280,
          euler: SIMD3(-.pi / 3, -.pi * 0.65, 0)),
    light(.omni, NSColor(white: 1, alpha: 1), intensity: 220, position: SIMD3(0, 25, 0)),
  ]

  private static func light(
    _ kind: SkinLight.Kind,
    _ color: NSColor,
    intensity: Float,
    euler: SIMD3<Float> = .zero,
    position: SIMD3<Float> = .zero,
    shadowStrength: Float = 0
  ) -> SkinLight {
    let c = SkinColor.linear(color)
    let z = SkinPose.rotation(euler: euler).columns.2
    return SkinLight(
      kind: kind,
      color: SIMD3(c.x, c.y, c.z) * intensity / 1000,
      toLight: simd_normalize(SIMD3(z.x, z.y, z.z)),
      position: position,
      castsShadow: shadowStrength > 0,
      shadowStrength: shadowStrength
    )
  }
}
