//
//  SkinLayerModel.swift
//  SkinRenderKit
//
//  The character as plain quads, bones and lights, drawn with Core Animation layers.
//  Built by SkinLayerModelBuilder.
//

import AppKit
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
