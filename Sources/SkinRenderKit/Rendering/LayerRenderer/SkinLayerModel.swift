//
//  SkinLayerModel.swift
//  SkinRenderKit
//
//  Flattens the SceneKit character rig into plain quads, bones and lights so the character
//  can be drawn with Core Animation layers instead of a Metal-backed SCNView.
//

import AppKit
import SceneKit
import simd

/// Animated parts of the character rig. Every face belongs to exactly one bone.
enum SkinBone: Int, CaseIterable {
  case head, body, rightArm, leftArm, rightLeg, leftLeg, cape
}

/// Texels of a textured face, row 0 = top of the image
struct SkinFaceTexture {
  let width: Int
  let height: Int
  /// Linear, unpremultiplied albedo per texel
  let albedo: [SIMD3<Float>]
  /// Coverage per texel (0...1)
  let alpha: [Float]
  let isOpaque: Bool
  /// Mean linear albedo of the covered texels
  let mean: SIMD3<Float>
}

/// One flat rectangle of the character, in its bone's local space
struct SkinFace {
  let bone: SkinBone
  /// Corner at the bottom-left of the face image
  let origin: SIMD3<Float>
  /// Edge toward the image's right
  let u: SIMD3<Float>
  /// Edge toward the image's top
  let v: SIMD3<Float>
  /// Outward unit normal
  let normal: SIMD3<Float>
  let texture: SkinFaceTexture?
  /// Linear albedo and alpha of untextured faces
  let color: SIMD4<Float>
  let isPhong: Bool
  /// SceneKit phong exponent (material shininess × 128)
  let shininess: Float
  /// Specular strength (linear)
  let specular: Float
  /// Drawn from both sides (translucent double-sided materials only)
  let doubleSided: Bool

  var center: SIMD3<Float> { origin + (u + v) * 0.5 }
  var albedoMean: SIMD3<Float> { texture?.mean ?? SIMD3(color.x, color.y, color.z) }
  var isTranslucentSolid: Bool { texture == nil && color.w < 0.999 }
}

/// A scene light in world space
struct SkinLight {
  enum Kind { case ambient, directional, omni }
  let kind: Kind
  /// Linear color × intensity / 1000
  let color: SIMD3<Float>
  /// Unit vector toward a directional light
  let toLight: SIMD3<Float>
  let position: SIMD3<Float>
  let castsShadow: Bool
  /// Alpha of the light's shadow color
  let shadowStrength: Float
}

/// Rest pose of the rig
struct SkinRig {
  /// Root placement in world space (translation × uniform scale)
  var rootPlacement: simd_float4x4
  var restPosition: [SkinBone: SIMD3<Float>] = [:]
  var restEuler: [SkinBone: SIMD3<Float>] = [:]
}

struct SkinCamera {
  var position: SIMD3<Float>
  var target: SIMD3<Float>
  /// Vertical field of view in radians
  var fieldOfView: Float
}

/// Everything the layer renderer needs to draw one character
struct SkinLayerModel {
  var faces: [SkinFace]
  var rig: SkinRig
  var lights: [SkinLight]
  var camera: SkinCamera
  var bones: Set<SkinBone>
}

// MARK: - Color helpers

enum SkinColor {
  static func srgbToLinear(_ c: Float) -> Float {
    c <= 0.04045 ? c / 12.92 : powf((c + 0.055) / 1.055, 2.4)
  }

  static func linearToSrgb(_ c: Float) -> Float {
    let x = max(0, min(1, c))
    return x <= 0.0031308 ? x * 12.92 : 1.055 * powf(x, 1 / 2.4) - 0.055
  }

  static func linearToSrgb(_ c: SIMD3<Float>) -> SIMD3<Float> {
    SIMD3(linearToSrgb(c.x), linearToSrgb(c.y), linearToSrgb(c.z))
  }

  /// Linear RGB + alpha of an NSColor
  static func linear(_ color: NSColor) -> SIMD4<Float> {
    let c = color.usingColorSpace(.sRGB) ?? color
    return SIMD4(
      srgbToLinear(Float(c.redComponent)),
      srgbToLinear(Float(c.greenComponent)),
      srgbToLinear(Float(c.blueComponent)),
      Float(c.alphaComponent)
    )
  }

  /// Relative luminance of gamma-encoded components
  static func luma(_ c: SIMD3<Float>) -> Float { 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z }

  /// sRGB 8-bit → linear lookup
  static let linearTable: [Float] = (0...255).map { srgbToLinear(Float($0) / 255) }
}

// MARK: - Extraction

enum SkinLayerModelBuilder {

  /// SceneKit's highlight strength relative to the specular color. The color's alpha has no
  /// effect: white at alpha 0.2 (base layer) and 0.1 (cape, outer layer) both measure ≈ 0.8,
  /// fitted on animated and cape frames where surfaces swing through the highlight.
  static let specularGain: Float = 0.8

  private static func specularStrength(_ contents: Any?) -> Float {
    guard let color = contents as? NSColor else { return 0 }
    let c = SkinColor.linear(color)
    return max(c.x, c.y, c.z)
  }

  /// Build the layer model from the SceneKit rig in its rest pose
  static func build(nodes: CharacterNodeBuilder.CharacterNodes, scene: SCNScene) -> SkinLayerModel {
    var boneNodes: [(SkinBone, SCNNode)] = [
      (.head, nodes.headGroup), (.body, nodes.bodyGroup),
      (.rightArm, nodes.rightArmGroup), (.leftArm, nodes.leftArmGroup),
      (.rightLeg, nodes.rightLegGroup), (.leftLeg, nodes.leftLegGroup),
    ]
    if let cape = nodes.capePivot, !cape.isHidden { boneNodes.append((.cape, cape)) }

    let root = nodes.root
    var rig = SkinRig(rootPlacement: simd_float4x4(SCNMatrix4Mult(
      SCNMatrix4MakeScale(root.scale.x, root.scale.y, root.scale.z),
      SCNMatrix4MakeTranslation(root.position.x, root.position.y, root.position.z)
    )))
    if let parent = root.parent { rig.rootPlacement = simd_float4x4(parent.worldTransform) * rig.rootPlacement }

    var faces: [SkinFace] = []
    var bones = Set<SkinBone>()
    for (bone, boneNode) in boneNodes {
      bones.insert(bone)
      rig.restPosition[bone] = SIMD3(Float(boneNode.position.x), Float(boneNode.position.y), Float(boneNode.position.z))
      rig.restEuler[bone] = SIMD3(Float(boneNode.eulerAngles.x), Float(boneNode.eulerAngles.y), Float(boneNode.eulerAngles.z))

      // The solid box of this bone (head, body, limb or cape), used to drop hidden voxel faces
      let baseNode = boneNode.childNodes.first { $0.geometry is SCNBox }
      var baseBox: (center: SIMD3<Float>, half: SIMD3<Float>)?
      if let baseNode, let box = baseNode.geometry as? SCNBox {
        let p = baseNode.position
        baseBox = (SIMD3(Float(p.x), Float(p.y), Float(p.z)),
                   SIMD3(Float(box.width), Float(box.height), Float(box.length)) / 2)
      }

      var boneFaces: [SkinFace] = []
      boneNode.enumerateHierarchy { node, _ in
        guard let geometry = node.geometry, isVisible(node, below: boneNode) else { return }
        let toBone = simd_float4x4(boneNode.convertTransform(SCNMatrix4Identity, from: node))
        boneFaces += quads(of: geometry, bone: bone, toBone: toBone)
      }
      faces += cullHidden(boneFaces, baseBox: baseBox)
    }

    let model = SkinLayerModel(
      faces: faces,
      rig: rig,
      lights: lights(in: scene, excluding: root),
      camera: camera(in: scene),
      bones: bones
    )
    return model
  }

  private static func isVisible(_ node: SCNNode, below top: SCNNode) -> Bool {
    var current: SCNNode? = node
    while let n = current {
      if n.isHidden || n.opacity <= 0 { return false }
      if n === top { return true }
      current = n.parent
    }
    return true
  }

  // MARK: Lights & camera

  private static func lights(in scene: SCNScene, excluding character: SCNNode) -> [SkinLight] {
    var result: [SkinLight] = []
    scene.rootNode.enumerateHierarchy { node, _ in
      guard let light = node.light, !node.isHidden else { return }
      let c = SkinColor.linear((light.color as? NSColor) ?? .white)
      let k = Float(light.intensity) / 1000
      let m = simd_float4x4(node.worldTransform)
      let z = SIMD3<Float>(m.columns.2.x, m.columns.2.y, m.columns.2.z)
      let p = SIMD3<Float>(m.columns.3.x, m.columns.3.y, m.columns.3.z)
      let kind: SkinLight.Kind = light.type == .ambient ? .ambient : (light.type == .omni ? .omni : .directional)
      let shadowAlpha = Float((light.shadowColor as? NSColor)?.alphaComponent ?? 0)
      result.append(SkinLight(
        kind: kind,
        color: SIMD3(c.x, c.y, c.z) * k,
        toLight: simd_length(z) > 0 ? simd_normalize(z) : SIMD3(0, 0, 1),
        position: p,
        castsShadow: kind == .directional && light.castsShadow,
        shadowStrength: shadowAlpha
      ))
    }
    return result
  }

  private static func camera(in scene: SCNScene) -> SkinCamera {
    let target = SIMD3<Float>(
      Float(CharacterDimensions.cameraTarget.x),
      Float(CharacterDimensions.cameraTarget.y),
      Float(CharacterDimensions.cameraTarget.z)
    )
    guard let node = scene.rootNode.childNodes(passingTest: { n, _ in n.camera != nil }).first,
          let camera = node.camera
    else {
      let p = CharacterDimensions.cameraPosition
      return SkinCamera(position: SIMD3(Float(p.x), Float(p.y), Float(p.z)), target: target, fieldOfView: .pi / 3)
    }
    let m = simd_float4x4(node.worldTransform)
    return SkinCamera(
      position: SIMD3(m.columns.3.x, m.columns.3.y, m.columns.3.z),
      target: target,
      fieldOfView: Float(camera.fieldOfView) * .pi / 180
    )
  }

  // MARK: Geometry

  private static func quads(of geometry: SCNGeometry, bone: SkinBone, toBone: simd_float4x4) -> [SkinFace] {
    guard let vertexSource = geometry.sources(for: .vertex).first else { return [] }
    var positions = vectors3(vertexSource)
    // SCNBox hands out a unit cube until SceneKit renders it: scale to the box's real size
    if let box = geometry as? SCNBox, !positions.isEmpty {
      var lo = positions[0], hi = positions[0]
      for p in positions { lo = simd_min(lo, p); hi = simd_max(hi, p) }
      let extent = simd_max(hi - lo, SIMD3(repeating: 1e-6))
      let size = SIMD3(Float(box.width), Float(box.height), Float(box.length))
      let center = (lo + hi) / 2
      positions = positions.map { ($0 - center) * (size / extent) }
    }
    let uvs = geometry.sources(for: .texcoord).first.map { vectors3($0) }
    let normals = geometry.sources(for: .normal).first.map { vectors3($0) }
    let colors = geometry.sources(for: .color).first.map { vectors4($0) }
    let normalMatrix = simd_float3x3(
      SIMD3(toBone.columns.0.x, toBone.columns.0.y, toBone.columns.0.z),
      SIMD3(toBone.columns.1.x, toBone.columns.1.y, toBone.columns.1.z),
      SIMD3(toBone.columns.2.x, toBone.columns.2.y, toBone.columns.2.z)
    )
    func place(_ p: SIMD3<Float>) -> SIMD3<Float> {
      let r = toBone * SIMD4(p, 1)
      return SIMD3(r.x, r.y, r.z)
    }

    var result: [SkinFace] = []

    guard !geometry.materials.isEmpty else { return [] }

    struct MaterialInfo {
      let material: SCNMaterial
      let isPhong: Bool
      let shininess: Float
      let specular: Float
      let diffuseColor: SIMD4<Float>
      let transparency: Float
      let texture: SkinFaceTexture?
    }
    let materialInfos: [MaterialInfo] = geometry.materials.map { material in
      let isPhong = material.lightingModel == .phong
      var texture: SkinFaceTexture?
      if let contents = material.diffuse.contents, !(contents is NSColor) {
        texture = decodeTexture(contents)
      }
      return MaterialInfo(
        material: material,
        isPhong: isPhong,
        shininess: isPhong ? Float(material.shininess) * 128 : 1,
        specular: isPhong ? Self.specularStrength(material.specular.contents) * Self.specularGain : 0,
        diffuseColor: SkinColor.linear((material.diffuse.contents as? NSColor) ?? .white),
        transparency: Float(material.transparency),
        texture: texture
      )
    }
    let isBox = geometry is SCNBox

    for (elementIndex, element) in geometry.elements.enumerated() {
      let indexList = indices(element)

      // Every quad is 2 triangles sharing 4 unique vertices
      var q = 0
      while q + 5 < indexList.count {
        defer { q += 6 }
        var unique: [Int] = []
        for i in indexList[q..<(q + 6)] where !unique.contains(i) { unique.append(i) }
        guard unique.count == 4 else { continue }

        // An SCNBox that was never rendered exposes one element for all six sides:
        // pick its material by side (front, right, back, left, top, bottom)
        var materialIndex = elementIndex
        if isBox, let normals {
          let raw = normals[unique[0]]
          let axis = dominantAxis(raw)
          switch (axis, raw[axis] > 0) {
          case (2, true): materialIndex = 0
          case (0, true): materialIndex = 1
          case (2, false): materialIndex = 2
          case (0, false): materialIndex = 3
          case (1, true): materialIndex = 4
          default: materialIndex = 5
          }
        }
        let info = materialInfos[materialIndex % materialInfos.count]
        let material = info.material
        let texture = info.texture
        let isPhong = info.isPhong, shininess = info.shininess, specular = info.specular
        let diffuseColor = info.diffuseColor, transparency = info.transparency

        var normal: SIMD3<Float>
        if let normals {
          normal = simd_normalize(normalMatrix * normals[unique[0]])
        } else {
          let c = unique.map { place(positions[$0]) }
          normal = simd_normalize(simd_cross(c[1] - c[0], c[2] - c[0]))
        }

        let origin: SIMD3<Float>, u: SIMD3<Float>, v: SIMD3<Float>
        if texture != nil, let uvs {
          // Order corners by texture coordinate: bottom-left (0,1), bottom-right (1,1), top-left (0,0)
          func corner(_ s: Float, _ t: Float) -> SIMD3<Float> {
            let index = unique.min {
              simd_distance_squared(SIMD2(uvs[$0].x, uvs[$0].y), SIMD2(s, t))
                < simd_distance_squared(SIMD2(uvs[$1].x, uvs[$1].y), SIMD2(s, t))
            }!
            return place(positions[index])
          }
          origin = corner(0, 1)
          u = corner(1, 1) - origin
          v = corner(0, 0) - origin
        } else {
          // Untextured: pick an edge basis with u × v pointing along the normal
          let c = unique.map { place(positions[$0]) }
          let center = (c[0] + c[1] + c[2] + c[3]) / 4
          var lo = c[0], hi = c[0]
          for p in c { lo = simd_min(lo, p); hi = simd_max(hi, p) }
          let extent = hi - lo
          let axis = abs(normal.x) > 0.5 ? 0 : (abs(normal.y) > 0.5 ? 1 : 2)
          var a = SIMD3<Float>(0, 0, 0), b = SIMD3<Float>(0, 0, 0)
          switch axis {
          case 0: a.z = extent.z; b.y = extent.y
          case 1: a.x = extent.x; b.z = extent.z
          default: a.x = extent.x; b.y = extent.y
          }
          if simd_dot(simd_cross(a, b), normal) < 0 { a = -a }
          u = a
          v = b
          origin = center - (a + b) / 2
        }

        var color = diffuseColor
        if let colors {
          let vc = colors[unique[0]]
          color = SIMD4(color.x * vc.x, color.y * vc.y, color.z * vc.z, color.w * vc.w)
        }
        color.w *= transparency

        let translucent = texture.map { !$0.isOpaque } ?? (color.w < 0.999)
        result.append(SkinFace(
          bone: bone,
          origin: origin,
          u: u,
          v: v,
          normal: normal,
          texture: texture,
          color: color,
          isPhong: isPhong,
          shininess: shininess,
          specular: specular,
          doubleSided: material.isDoubleSided && translucent
        ))
      }
    }
    return result
  }

  /// Drop faces nobody can see from outside: voxel faces lying on the solid box and pointing
  /// into it, and pairs of touching voxel faces that face each other.
  private static func cullHidden(
    _ faces: [SkinFace],
    baseBox: (center: SIMD3<Float>, half: SIMD3<Float>)?
  ) -> [SkinFace] {
    var keep = [Bool](repeating: true, count: faces.count)

    if let baseBox {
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

  // MARK: Raw geometry access

  private static func vectors3(_ source: SCNGeometrySource) -> [SIMD3<Float>] {
    var out: [SIMD3<Float>] = []
    out.reserveCapacity(source.vectorCount)
    source.data.withUnsafeBytes { raw in
      for i in 0..<source.vectorCount {
        let base = source.dataOffset + i * source.dataStride
        var v = SIMD3<Float>(repeating: 0)
        for c in 0..<min(3, source.componentsPerVector) {
          let o = base + c * source.bytesPerComponent
          v[c] = source.bytesPerComponent == 4
            ? raw.loadUnaligned(fromByteOffset: o, as: Float.self)
            : Float(raw.loadUnaligned(fromByteOffset: o, as: Double.self))
        }
        out.append(v)
      }
    }
    return out
  }

  private static func vectors4(_ source: SCNGeometrySource) -> [SIMD4<Float>] {
    var out: [SIMD4<Float>] = []
    out.reserveCapacity(source.vectorCount)
    source.data.withUnsafeBytes { raw in
      for i in 0..<source.vectorCount {
        let base = source.dataOffset + i * source.dataStride
        var v = SIMD4<Float>(repeating: 1)
        for c in 0..<min(4, source.componentsPerVector) {
          let o = base + c * source.bytesPerComponent
          v[c] = source.bytesPerComponent == 4
            ? raw.loadUnaligned(fromByteOffset: o, as: Float.self)
            : Float(raw.loadUnaligned(fromByteOffset: o, as: Double.self))
        }
        out.append(v)
      }
    }
    return out
  }

  private static func indices(_ element: SCNGeometryElement) -> [Int] {
    var out: [Int] = []
    let count = element.primitiveCount * 3
    out.reserveCapacity(count)
    element.data.withUnsafeBytes { raw in
      for i in 0..<count {
        switch element.bytesPerIndex {
        case 1: out.append(Int(raw.load(fromByteOffset: i, as: UInt8.self)))
        case 2: out.append(Int(raw.loadUnaligned(fromByteOffset: i * 2, as: UInt16.self)))
        default: out.append(Int(raw.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)))
        }
      }
    }
    return out
  }

  /// Decode a material's diffuse image into linear albedo + coverage
  private static func decodeTexture(_ contents: Any) -> SkinFaceTexture? {
    var image: CGImage?
    if CFGetTypeID(contents as CFTypeRef) == CGImage.typeID {
      image = (contents as! CGImage)
    } else if let nsImage = contents as? NSImage {
      image = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
    guard let image, image.width > 0, image.height > 0 else { return nil }
    let w = image.width, h = image.height
    var px = [UInt8](repeating: 0, count: w * h * 4)
    let drawn: Bool = px.withUnsafeMutableBytes { buffer in
      guard let ctx = CGContext(
        data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      ) else { return false }
      ctx.interpolationQuality = .none
      ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
      return true
    }
    guard drawn else { return nil }

    var albedo = [SIMD3<Float>](repeating: .zero, count: w * h)
    var alpha = [Float](repeating: 0, count: w * h)
    var sum = SIMD3<Float>(repeating: 0), covered: Float = 0
    var opaque = true
    for i in 0..<(w * h) {
      let a = Float(px[i * 4 + 3]) / 255
      alpha[i] = a
      if a < 0.999 { opaque = false }
      guard a > 0 else { continue }
      // Un-premultiply, then linearize
      func channel(_ v: UInt8) -> Float { SkinColor.srgbToLinear(min(1, Float(v) / 255 / a)) }
      let c = SIMD3(channel(px[i * 4]), channel(px[i * 4 + 1]), channel(px[i * 4 + 2]))
      albedo[i] = c
      sum += c * a
      covered += a
    }
    return SkinFaceTexture(
      width: w, height: h, albedo: albedo, alpha: alpha, isOpaque: opaque,
      mean: covered > 0 ? sum / covered : SIMD3(repeating: 0.5)
    )
  }
}

// MARK: - Seams

extension SkinLayerModel {

  /// Edges of a face, in layer terms (layer +x = u, +y = v)
  struct ClosedEdges: OptionSet {
    let rawValue: UInt8
    static let minU = ClosedEdges(rawValue: 1)
    static let maxU = ClosedEdges(rawValue: 2)
    static let minV = ClosedEdges(rawValue: 4)
    static let maxV = ClosedEdges(rawValue: 8)
  }

  /// Per face: edges along which the surface carries on into other faces of the same bone,
  /// either flat (the next voxel) or folding up into a wall. Such an edge is never a silhouette,
  /// and anti-aliasing it leaves a see-through seam: both neighbours only half cover the pixels
  /// along the shared edge, so a grid of thin dark lines shows up between the voxels.
  func closedEdges() -> [ClosedEdges] {
    struct Edge {
      let face: Int
      let side: ClosedEdges
      let start: SIMD3<Float>
      let direction: SIMD3<Float>
      let length: Float
      /// In-plane unit vector pointing away from the face across this edge
      let outward: SIMD3<Float>
    }
    struct Line: Hashable { let bone: SkinBone; let axis: Int; let a: Int32; let b: Int32 }
    let tolerance: Float = 0.002

    func isSolid(_ face: SkinFace) -> Bool {
      !face.doubleSided && (face.texture.map(\.isOpaque) ?? (face.color.w >= 0.999))
    }
    /// Axis-aligned edges only: voxels and boxes are axis-aligned in their bone's space
    func line(_ edge: Edge, bone: SkinBone) -> Line? {
      let axis = SkinLayerModelBuilder.dominantAxis(edge.direction)
      guard abs(edge.direction[axis]) > 0.999 else { return nil }
      let others = [0, 1, 2].filter { $0 != axis }
      return Line(bone: bone, axis: axis,
                  a: Int32((edge.start[others[0]] * 1000).rounded()),
                  b: Int32((edge.start[others[1]] * 1000).rounded()))
    }

    var edges: [Edge] = []
    for (index, face) in faces.enumerated() where isSolid(face) {
      let lu = simd_length(face.u), lv = simd_length(face.v)
      guard lu > tolerance, lv > tolerance else { continue }
      let du = face.u / lu, dv = face.v / lv
      edges.append(Edge(face: index, side: .minU, start: face.origin, direction: dv, length: lv, outward: -du))
      edges.append(Edge(face: index, side: .maxU, start: face.origin + face.u, direction: dv, length: lv, outward: du))
      edges.append(Edge(face: index, side: .minV, start: face.origin, direction: du, length: lu, outward: -dv))
      edges.append(Edge(face: index, side: .maxV, start: face.origin + face.v, direction: du, length: lu, outward: dv))
    }

    var lines: [Line: [Int]] = [:]
    for (i, edge) in edges.enumerated() {
      if let key = line(edge, bone: faces[edge.face].bone) { lines[key, default: []].append(i) }
    }

    var result = [ClosedEdges](repeating: [], count: faces.count)
    for edge in edges {
      let face = faces[edge.face]
      guard let key = line(edge, bone: face.bone), let others = lines[key] else { continue }
      var spans: [(Float, Float)] = []
      for j in others {
        let other = edges[j]
        guard other.face != edge.face else { continue }
        let neighbor = faces[other.face]
        // The next face of a flat surface, or a wall rising from this edge toward the outside
        let flat = simd_dot(neighbor.normal, face.normal) > 0.99 && simd_dot(other.outward, edge.outward) < -0.99
        let wall = simd_dot(neighbor.normal, edge.outward) < -0.99 && simd_dot(other.outward, face.normal) < -0.99
        guard flat || wall else { continue }
        let a = simd_dot(other.start - edge.start, edge.direction)
        let b = a + other.length * simd_dot(other.direction, edge.direction)
        let lo = max(0, min(a, b)), hi = min(edge.length, max(a, b))
        if hi - lo > tolerance { spans.append((lo, hi)) }
      }
      // Closed only when the neighbours cover the whole edge
      var reached: Float = 0
      for span in spans.sorted(by: { $0.0 < $1.0 }) where span.0 <= reached + tolerance {
        reached = max(reached, span.1)
      }
      if reached >= edge.length - tolerance { result[edge.face].insert(edge.side) }
    }
    return result
  }
}
