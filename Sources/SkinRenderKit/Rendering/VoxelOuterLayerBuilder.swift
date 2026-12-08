//
//  VoxelOuterLayerBuilder.swift
//  SkinRenderKit
//
//  Builds voxel-based overlay layers (hat, jacket, sleeves) from Minecraft skin textures.
//

import AppKit
import SceneKit
import simd

/// Voxel overlay configuration parameters
struct VoxelOverlayConfig {
  /// Outer layer size
  let boxSize: SCNVector3
  /// Base layer size (must be provided, no longer optional)
  let baseSize: SCNVector3
  /// Voxel size, default 1.0
  let voxelSize: CGFloat
  /// Voxel thickness, if nil use size difference
  let voxelThickness: CGFloat?

  init(
    boxSize: SCNVector3,
    baseSize: SCNVector3,
    voxelSize: CGFloat = 1.0,
    voxelThickness: CGFloat? = nil
  ) {
    self.boxSize = boxSize
    self.baseSize = baseSize
    self.voxelSize = voxelSize
    self.voxelThickness = voxelThickness
  }
}

/// Builder responsible for constructing voxelized overlay layers (hat, jacket, sleeves)
/// from a Minecraft skin texture. Each visible pixel on the specified cube faces is
/// represented as a tiny box ("voxel") to give the outer layer extra depth.
///
/// Memory layout:
/// - Consecutive same-color pixels in a row are merged into a single box.
/// - All opaque boxes of one overlay are baked into **one** `SCNGeometry` on a single child
///   node, instead of one `SCNNode` + `SCNBox` per segment. This turns
///   hundreds/thousands of nodes, geometries and GPU buffers into a single mesh.
/// - Opaque voxels share one material and get their color from per-vertex colors.
/// - Semi-transparent voxels (rare in real skins) stay as individual child nodes, exactly
///   like the previous implementation, so SceneKit keeps sorting/blending them per node
///   and their look is unchanged.
/// - Voxel children keep the default `renderingOrder` (0) like before; the overlay node's own
///   `renderingOrder` is set by the caller but never applied to its children, so draw order
///   (and therefore blending of translucent voxels) matches the previous implementation.
final class VoxelOuterLayerBuilder {

  init(textureCache: TextureCache? = nil) {}

  /// Build a voxel-based overlay node from the given skin texture and face specs.
  ///
  /// - Parameters:
  ///   - skinImage: The full Minecraft skin texture image.
  ///   - specs: Face specifications (front/right/back/left/top/bottom) defining
  ///            the crop rectangles on the skin texture.
  ///   - config: Voxel overlay configuration parameters
  ///   - position: Position of the overlay node relative to its parent/group.
  ///   - name: Name to assign to the overlay node (for debugging).
  ///
  /// - Returns: An SCNNode whose children hold the voxel geometry.
  func buildVoxelOverlay(
    from skinImage: NSImage,
    specs: [CubeFace.Spec],
    config: VoxelOverlayConfig,
    position: SCNVector3,
    name: String
  ) -> SCNNode {
    let containerNode = SCNNode()
    containerNode.name = name
    containerNode.position = position
    containerNode.renderingOrder = CharacterDimensions.RenderingOrder.outerLayers
    populate(containerNode, from: skinImage, specs: specs, config: config)
    return containerNode
  }

  /// Rebuild an existing voxel overlay node with a new skin image.
  ///
  /// - Parameters:
  ///   - containerNode: Existing overlay container node whose children will be replaced.
  ///   - skinImage: The new Minecraft skin texture image.
  ///   - specs: Face specifications defining crop rectangles.
  ///   - config: Voxel overlay configuration parameters
  func rebuildVoxelOverlay(
    in containerNode: SCNNode,
    from skinImage: NSImage,
    specs: [CubeFace.Spec],
    config: VoxelOverlayConfig
  ) {
    // Drop the voxel children of the previous skin
    for child in containerNode.childNodes {
      if let geometry = child.geometry {
        geometry.clearMaterialContents()
        geometry.materials = []
      }
      child.removeFromParentNode()
    }

    populate(containerNode, from: skinImage, specs: specs, config: config)
  }

  private func populate(
    _ containerNode: SCNNode,
    from skinImage: NSImage,
    specs: [CubeFace.Spec],
    config: VoxelOverlayConfig
  ) {
    guard let mesh = makeVoxelMesh(from: skinImage, specs: specs, config: config) else {
      return
    }
    if let opaqueGeometry = mesh.makeOpaqueGeometry() {
      let opaqueNode = SCNNode(geometry: opaqueGeometry)
      opaqueNode.name = "OpaqueVoxels"
      containerNode.addChildNode(opaqueNode)
    }

    // Semi-transparent voxels: one node per merged segment, materials shared per color
    var materials: [UInt32: SCNMaterial] = [:]
    for box in mesh.translucentBoxes {
      let rgbKey = UInt32(box.rgba.x) << 24 | UInt32(box.rgba.y) << 16 | UInt32(box.rgba.z) << 8
      let material = materials[rgbKey] ?? {
        let m = VoxelMesh.makeMaterial(color: NSColor(
          red: CGFloat(box.rgba.x) / 255,
          green: CGFloat(box.rgba.y) / 255,
          blue: CGFloat(box.rgba.z) / 255,
          alpha: CGFloat(box.rgba.w) / 255
        ))
        materials[rgbKey] = m
        return m
      }()
      let geometry = SCNBox(
        width: CGFloat(box.size.x),
        height: CGFloat(box.size.y),
        length: CGFloat(box.size.z),
        chamferRadius: 0
      )
      geometry.materials = [material]
      let node = SCNNode(geometry: geometry)
      node.position = SCNVector3(CGFloat(box.center.x), CGFloat(box.center.y), CGFloat(box.center.z))
      containerNode.addChildNode(node)
    }
  }

  // MARK: - Geometry construction

  private func makeVoxelMesh(
    from skinImage: NSImage,
    specs: [CubeFace.Spec],
    config: VoxelOverlayConfig
  ) -> VoxelMesh? {
    guard let skinCGImage = skinImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
      return nil
    }
    let skinBounds = CGRect(x: 0, y: 0, width: skinCGImage.width, height: skinCGImage.height)

    let diffX = CGFloat(config.boxSize.x) - CGFloat(config.baseSize.x)
    let diffY = CGFloat(config.boxSize.y) - CGFloat(config.baseSize.y)
    let diffZ = CGFloat(config.boxSize.z) - CGFloat(config.baseSize.z)

    // Per-face size differences: [front, right, back, left, top, bottom]
    let faceSizeDifferences: [CGFloat] = [diffZ, diffX, diffZ, diffX, diffY, diffY]
    let faceThicknesses: [CGFloat] = if let customThickness = config.voxelThickness {
      Array(repeating: customThickness, count: 6)
    } else {
      faceSizeDifferences
    }

    let voxelSize = config.voxelSize
    let halfWidth = CGFloat(config.boxSize.x) / 2.0
    let halfHeight = CGFloat(config.boxSize.y) / 2.0
    let halfLength = CGFloat(config.boxSize.z) / 2.0

    var mesh = VoxelMesh()

    // One reusable RGBA buffer, large enough for the biggest face
    let maxPixels = specs.map { Int($0.rect.width) * Int($0.rect.height) }.max() ?? 0
    var pixels = [UInt8](repeating: 0, count: maxPixels * 4)
    let colorSpace = CGColorSpaceCreateDeviceRGB()

    for (faceIndex, spec) in specs.enumerated() where faceIndex < 6 {
      let width = Int(spec.rect.width)
      let height = Int(spec.rect.height)
      guard width > 0, height > 0,
            skinBounds.contains(spec.rect),
            let faceImage = skinCGImage.cropping(to: spec.rect)
      else {
        continue
      }

      let bytesPerRow = width * 4
      let decoded: Bool = pixels.withUnsafeMutableBytes { buffer in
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
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .none
        context.draw(faceImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return true
      }
      guard decoded else { continue }

      let faceSizeDifference = faceSizeDifferences[faceIndex]
      let thickness = faceThicknesses[faceIndex]

      let totalSpanX = CGFloat(width) * voxelSize
      let totalSpanY = CGFloat(height) * voxelSize
      let offsetX = (CGFloat(config.boxSize.x) - totalSpanX) / 2.0
      let offsetY = (CGFloat(config.boxSize.y) - totalSpanY) / 2.0
      let offsetZ = (CGFloat(config.boxSize.z) - totalSpanX) / 2.0
      let offsetZH = (CGFloat(config.boxSize.z) - totalSpanY) / 2.0

      let startX = -halfWidth + offsetX + voxelSize / 2.0
      let startY = halfHeight - offsetY - voxelSize / 2.0
      let startZ = -halfLength + offsetZ + voxelSize / 2.0
      let startZH = -halfLength + offsetZH + voxelSize / 2.0

      var offset = thickness / 2.0 - faceSizeDifference / 2.0
      if abs(offset) < 0.001 {
        offset = 0.01
      }

      for y in 0..<height {
        forEachSegment(row: y, width: width, pixels: pixels, bytesPerRow: bytesPerRow) { startPx, endPx, rgba in
          let mergedWidth = CGFloat(endPx - startPx) * voxelSize
          let centerOffset = (CGFloat(startPx) + CGFloat(endPx) - 1.0) / 2.0 * voxelSize
          let rowY = startY - CGFloat(y) * voxelSize

          let center: (CGFloat, CGFloat, CGFloat)
          let size: (CGFloat, CGFloat, CGFloat)
          switch faceIndex {
          case 0: // front (+Z)
            center = (startX + centerOffset, rowY, halfLength + offset)
            size = (mergedWidth, voxelSize, thickness)
          case 1: // right (+X), Z reversed
            center = (halfWidth + offset, rowY, halfLength - offsetZ - voxelSize / 2.0 - centerOffset)
            size = (thickness, voxelSize, mergedWidth)
          case 2: // back (-Z), X reversed
            center = (halfWidth - offsetX - voxelSize / 2.0 - centerOffset, rowY, -halfLength - offset)
            size = (mergedWidth, voxelSize, thickness)
          case 3: // left (-X)
            center = (-halfWidth - offset, rowY, startZ + centerOffset)
            size = (thickness, voxelSize, mergedWidth)
          case 4: // top (+Y)
            center = (
              startX + centerOffset,
              halfHeight + offset,
              halfLength - offsetZH - voxelSize / 2.0 - CGFloat(y) * voxelSize
            )
            size = (mergedWidth, thickness, voxelSize)
          default: // 5: bottom (-Y), X reversed
            center = (
              halfWidth - offsetX - voxelSize / 2.0 - centerOffset,
              -halfHeight - offset,
              startZH + CGFloat(y) * voxelSize
            )
            size = (mergedWidth, thickness, voxelSize)
          }

          mesh.appendBox(
            center: SIMD3(Float(center.0), Float(center.1), Float(center.2)),
            size: SIMD3(Float(size.0), Float(size.1), Float(size.2)),
            rgba: rgba
          )
        }
      }
    }

    return mesh
  }

  /// Walk one row of RGBA pixels, merging consecutive same-color, non-transparent pixels.
  /// Calls `body(startX, endX /* exclusive */, rgba)` for every merged run.
  private func forEachSegment(
    row: Int,
    width: Int,
    pixels: [UInt8],
    bytesPerRow: Int,
    _ body: (Int, Int, SIMD4<UInt8>) -> Void
  ) {
    let rowOffset = row * bytesPerRow
    var segmentStart = -1
    var current = SIMD4<UInt8>(repeating: 0)

    for x in 0..<width {
      let i = rowOffset + x * 4
      let alpha = pixels[i + 3]
      if alpha == 0 {
        if segmentStart >= 0 {
          body(segmentStart, x, current)
          segmentStart = -1
        }
        continue
      }
      let rgba = SIMD4<UInt8>(pixels[i], pixels[i + 1], pixels[i + 2], alpha)
      // Same RGB as the running segment: extend it (alpha of the first pixel wins, as before)
      if segmentStart >= 0,
         rgba.x == current.x, rgba.y == current.y, rgba.z == current.z {
        continue
      }
      if segmentStart >= 0 {
        body(segmentStart, x, current)
      }
      segmentStart = x
      current = rgba
    }
    if segmentStart >= 0 {
      body(segmentStart, width, current)
    }
  }
}

// MARK: - Mesh accumulator

/// Accumulates axis-aligned boxes into flat vertex/normal/color/index buffers.
private struct VoxelMesh {
  private var positions: [Float] = []
  private var normals: [Float] = []
  private var colors: [Float] = []
  private var indices: [UInt32] = []
  private var vertexCount: UInt32 = 0
  /// Semi-transparent voxels, built as separate nodes by the caller
  private(set) var translucentBoxes: [(center: SIMD3<Float>, size: SIMD3<Float>, rgba: SIMD4<UInt8>)] = []

  /// (normal, u, v) per box face, with u × v == normal so corners are counter-clockwise.
  private static let faces: [(n: SIMD3<Float>, u: SIMD3<Float>, v: SIMD3<Float>)] = [
    (SIMD3(1, 0, 0), SIMD3(0, 0, -1), SIMD3(0, 1, 0)),
    (SIMD3(-1, 0, 0), SIMD3(0, 0, 1), SIMD3(0, 1, 0)),
    (SIMD3(0, 1, 0), SIMD3(1, 0, 0), SIMD3(0, 0, -1)),
    (SIMD3(0, -1, 0), SIMD3(1, 0, 0), SIMD3(0, 0, 1)),
    (SIMD3(0, 0, 1), SIMD3(1, 0, 0), SIMD3(0, 1, 0)),
    (SIMD3(0, 0, -1), SIMD3(-1, 0, 0), SIMD3(0, 1, 0)),
  ]

  /// sRGB 8-bit component → linear float lookup table
  private static let linear: [Float] = (0...255).map { value in
    let c = Float(value) / 255
    return c <= 0.04045 ? c / 12.92 : powf((c + 0.055) / 1.055, 2.4)
  }

  mutating func appendBox(center: SIMD3<Float>, size: SIMD3<Float>, rgba: SIMD4<UInt8>) {
    guard rgba.w == 255 else {
      translucentBoxes.append((center, size, rgba))
      return
    }

    let half = size / 2
    // SceneKit renders in linear space and treats vertex colors as linear, while an sRGB
    // NSColor on a material gets converted for us — so convert here to match exactly.
    let color = SIMD4<Float>(Self.linear[Int(rgba.x)], Self.linear[Int(rgba.y)], Self.linear[Int(rgba.z)], 1)

    for face in Self.faces {
      let faceCenter = center + face.n * half
      let du = face.u * simd_dot(simd_abs(face.u), half)
      let dv = face.v * simd_dot(simd_abs(face.v), half)

      let base = vertexCount
      let corners: [SIMD3<Float>] = [
        faceCenter - du - dv,
        faceCenter + du - dv,
        faceCenter + du + dv,
        faceCenter - du + dv,
      ]
      for corner in corners {
        positions.append(contentsOf: [corner.x, corner.y, corner.z])
        normals.append(contentsOf: [face.n.x, face.n.y, face.n.z])
        colors.append(contentsOf: [color.x, color.y, color.z, color.w])
      }
      vertexCount += 4
      indices.append(contentsOf: [base, base + 1, base + 2, base, base + 2, base + 3])
    }
  }

  /// One geometry holding every opaque voxel, colored per vertex
  func makeOpaqueGeometry() -> SCNGeometry? {
    guard vertexCount > 0 else { return nil }
    let count = Int(vertexCount)

    let sources = [
      Self.source(positions, semantic: .vertex, components: 3, count: count),
      Self.source(normals, semantic: .normal, components: 3, count: count),
      Self.source(colors, semantic: .color, components: 4, count: count),
    ]
    let element = Self.element(indices, short: vertexCount <= UInt32(UInt16.max) + 1)

    let geometry = SCNGeometry(sources: sources, elements: [element])
    geometry.materials = [Self.makeMaterial(color: .white)]
    return geometry
  }

  private static func source(
    _ values: [Float],
    semantic: SCNGeometrySource.Semantic,
    components: Int,
    count: Int
  ) -> SCNGeometrySource {
    let stride = components * MemoryLayout<Float>.size
    let data = values.withUnsafeBufferPointer { Data(buffer: $0) }
    return SCNGeometrySource(
      data: data,
      semantic: semantic,
      vectorCount: count,
      usesFloatComponents: true,
      componentsPerVector: components,
      bytesPerComponent: MemoryLayout<Float>.size,
      dataOffset: 0,
      dataStride: stride
    )
  }

  private static func element(_ indices: [UInt32], short: Bool) -> SCNGeometryElement {
    let data: Data
    let bytesPerIndex: Int
    if short {
      let shortIndices = indices.map { UInt16(truncatingIfNeeded: $0) }
      data = shortIndices.withUnsafeBufferPointer { Data(buffer: $0) }
      bytesPerIndex = MemoryLayout<UInt16>.size
    } else {
      data = indices.withUnsafeBufferPointer { Data(buffer: $0) }
      bytesPerIndex = MemoryLayout<UInt32>.size
    }
    return SCNGeometryElement(
      data: data,
      primitiveType: .triangles,
      primitiveCount: indices.count / 3,
      bytesPerIndex: bytesPerIndex
    )
  }

  static func makeMaterial(color: NSColor) -> SCNMaterial {
    let material = SCNMaterial()
    material.diffuse.contents = color
    material.isDoubleSided = true
    material.lightingModel = .lambert
    return material
  }
}
