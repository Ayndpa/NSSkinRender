//
//  SkinLightingBaker.swift
//  SkinRenderKit
//
//  Computes, on the CPU, what SceneKit's shaders and shadow pass produce for every face:
//  Phong/Lambert lighting from the scene lights, plus the main light's soft shadows.
//  Results are baked per pose sample and played back by Core Animation.
//

import Foundation
import simd

/// Pose of every bone in world space for one sample
struct SkinPoseSample {
  var world: [SkinBone: simd_float4x4]
}

/// Light arriving at one face for one pose sample, before shadows
struct SkinFaceLight {
  /// Σ ambient + Σ diffuse (linear, per channel); multiplies the albedo
  var irradiance: SIMD3<Float>
  /// Σ specular (linear, per channel); added on top
  var specular: SIMD3<Float>
  /// SceneKit's soft shadow-map self shadowing (0...1) for this orientation
  var selfShadow: Float
}

final class SkinLightingBaker {

  let model: SkinLayerModel
  private let shadowLight: SkinLight?

  /// Soft shadow kernel radius in world units. SceneKit's shadow map (shadowRadius 5 on 1024²)
  /// gives fairly crisp edges; fitted against its shadows on voxel skins.
  private let penumbra: Float = 0.08
  /// Mask resolution per texel (edges are refined adaptively, see `occlusion(pose:faces:)`)
  static let maskScale = 4

  init(model: SkinLayerModel) {
    self.model = model
    self.shadowLight = model.lights.first { $0.castsShadow }
    self.casters = Self.makeCasters(model)
  }

  var shadowStrength: Float { shadowLight?.shadowStrength ?? 0 }

  // MARK: Poses

  /// Extra rotation of the whole character (see CharacterLayerView.characterTilt)
  var tilt = matrix_identity_float4x4

  func sample(state: SkinAnimationState, walkTime: Double?, capeTime: Double?) -> SkinPoseSample {
    let root = SkinPose.root(rig: model.rig, extra: tilt)
    var world: [SkinBone: simd_float4x4] = [:]
    for bone in model.bones {
      world[bone] = root * SkinPose.local(bone, rig: model.rig, state: state, walkTime: walkTime, capeTime: capeTime)
    }
    return SkinPoseSample(world: world)
  }

  // MARK: Lighting

  /// Positive when the front side of the face points at the eye
  func facing(_ face: SkinFace, pose: SkinPoseSample, eye: SIMD3<Float>) -> Float {
    let m = pose.world[face.bone] ?? matrix_identity_float4x4
    let n4 = m * SIMD4<Float>(face.normal, 0)
    let c4 = m * SIMD4(face.center, 1)
    return simd_dot(SIMD3(n4.x, n4.y, n4.z), eye - SIMD3(c4.x, c4.y, c4.z))
  }

  /// Whether the light varies across a face (point lights, highlights), so texels need their own
  func variesAcrossFace(_ face: SkinFace) -> Bool {
    face.isPhong || model.lights.contains { $0.kind == .omni }
  }

  /// Light at `point` (bone space, default the face center)
  func light(face: SkinFace, pose: SkinPoseSample, eye: SIMD3<Float>, at point: SIMD3<Float>? = nil) -> SkinFaceLight {
    let m = pose.world[face.bone] ?? matrix_identity_float4x4
    let n4 = m * SIMD4<Float>(face.normal, 0)
    let n = simd_normalize(SIMD3<Float>(n4.x, n4.y, n4.z))
    let c4 = m * SIMD4(point ?? face.center, 1)
    let p = SIMD3(c4.x, c4.y, c4.z)
    let e = simd_normalize(eye - p)

    var irradiance = SIMD3<Float>(repeating: 0), specular = SIMD3<Float>(repeating: 0)
    for light in model.lights {
      switch light.kind {
      case .ambient:
        // locksAmbientWithDiffuse: ambient light is modulated by the diffuse color
        irradiance += light.color
      case .directional, .omni:
        let l = light.kind == .directional ? light.toLight : simd_normalize(light.position - p)
        let ndl = max(0, simd_dot(n, l))
        irradiance += light.color * ndl
        if face.isPhong, ndl > 0 {
          let r = simd_reflect(-l, n)
          specular += light.color * powf(max(0, simd_dot(r, e)), max(face.shininess, 0.0001)) * face.specular
        }
      }
    }

    var selfShadow: Float = 0
    if let shadowLight {
      let ndl = simd_dot(n, shadowLight.toLight)
      // Faces turned away from the light are behind the shadow map's front surface; lit faces
      // still pick up some PCF darkening at grazing angles (measured against SceneKit).
      selfShadow = ndl <= 0.02 ? 1 : min(0.24, max(0.07, 0.24 - max(0, ndl - 0.57)))
    }
    return SkinFaceLight(irradiance: irradiance, specular: specular, selfShadow: selfShadow)
  }

  // MARK: Shadows

  /// Occluder quad of one bone, in that bone's space
  private struct Caster {
    let origin: SIMD3<Float>
    let u: SIMD3<Float>
    let v: SIMD3<Float>
    let n: SIMD3<Float>
  }

  private let casters: [SkinBone: [Caster]]

  private static func makeCasters(_ model: SkinLayerModel) -> [SkinBone: [Caster]] {
    var result: [SkinBone: [Caster]] = [:]
    for face in model.faces where face.texture != nil || face.color.w > 0.5 {
      result[face.bone, default: []].append(Caster(origin: face.origin, u: face.u, v: face.v, n: face.normal))
    }
    return result
  }

  /// Occluder quad in world space for one pose, with its extent seen from the light
  private struct WorldQuad {
    let origin: SIMD3<Float>
    let u: SIMD3<Float>
    let v: SIMD3<Float>
    let n: SIMD3<Float>
    let uu: Float
    let vv: Float
    /// Bounds across the light direction (light frame e1, e2)
    let lo: SIMD2<Float>
    let hi: SIMD2<Float>
    /// Farthest extent toward the light
    let top: Float
  }

  /// Orthonormal frame with the light along its third axis
  private struct LightFrame {
    let toLight: SIMD3<Float>
    let e1: SIMD3<Float>
    let e2: SIMD3<Float>
    /// Soft shadow kernel: center + 4 points on a ring perpendicular to the light
    let kernel: [SIMD3<Float>]

    init(toLight: SIMD3<Float>, penumbra: Float) {
      self.toLight = toLight
      let helper: SIMD3<Float> = abs(toLight.y) < 0.9 ? SIMD3(0, 1, 0) : SIMD3(1, 0, 0)
      e1 = simd_normalize(simd_cross(toLight, helper))
      e2 = simd_cross(toLight, e1)
      kernel = [.zero, e1 * penumbra, -e1 * penumbra, e2 * penumbra, -e2 * penumbra]
    }

    func across(_ p: SIMD3<Float>) -> SIMD2<Float> { SIMD2(simd_dot(p, e1), simd_dot(p, e2)) }
  }

  /// Every caster quad of one pose in world space
  private func worldQuads(_ pose: SkinPoseSample, frame: LightFrame) -> [WorldQuad] {
    var result: [WorldQuad] = []
    result.reserveCapacity(casters.values.reduce(0) { $0 + $1.count })
    for (bone, quads) in casters {
      guard let m = pose.world[bone] else { continue }
      for q in quads {
        let o4 = m * SIMD4(q.origin, 1), u4 = m * SIMD4(q.u, 0), v4 = m * SIMD4(q.v, 0), n4 = m * SIMD4(q.n, 0)
        let o = SIMD3(o4.x, o4.y, o4.z), u = SIMD3(u4.x, u4.y, u4.z), v = SIMD3(v4.x, v4.y, v4.z)
        var lo = frame.across(o), hi = lo, top = simd_dot(o, frame.toLight)
        for c in [o + u, o + v, o + u + v] {
          let a = frame.across(c)
          lo = simd_min(lo, a)
          hi = simd_max(hi, a)
          top = max(top, simd_dot(c, frame.toLight))
        }
        result.append(WorldQuad(origin: o, u: u, v: v, n: simd_normalize(SIMD3(n4.x, n4.y, n4.z)),
                                uu: simd_length_squared(u), vv: simd_length_squared(v), lo: lo, hi: hi, top: top))
      }
    }
    return result
  }

  /// Fraction of the soft-shadow kernel at `p` (surface normal `n`) blocked by `quads`
  private func occlusion(at p: SIMD3<Float>, normal n: SIMD3<Float>, frame: LightFrame, quads: [WorldQuad]) -> Float {
    let l = frame.toLight
    let ndl = max(0.05, simd_dot(n, l))
    var hits = 0
    for o in frame.kernel {
      // Slide kernel samples that fall below the surface back up along the light direction,
      // like a shadow-map lookup at a neighboring texel
      let below = -simd_dot(o, n)
      let start = p + o + (below > 0 ? l * (below / ndl) : .zero)
      let flat = frame.across(start)
      for q in quads {
        // The ray runs along the light: it can only hit quads whose shadow covers this point
        guard flat.x >= q.lo.x, flat.x <= q.hi.x, flat.y >= q.lo.y, flat.y <= q.hi.y else { continue }
        let denom = simd_dot(q.n, l)
        if abs(denom) < 1e-6 { continue }
        let t = simd_dot(q.n, q.origin - start) / denom
        if t <= 1e-3 { continue }
        let rel = start + l * t - q.origin
        let a = simd_dot(rel, q.u), b = simd_dot(rel, q.v)
        if a >= 0, a <= q.uu, b >= 0, b <= q.vv { hits += 1; break }
      }
    }
    return Float(hits) / Float(frame.kernel.count)
  }

  /// Occlusion of the shadow light for every face at one pose.
  /// Textured faces get a (maskScale·w × maskScale·h) grid, row 0 at the top; others one value.
  /// Faces turned away from the light return nil (their self shadow already covers them).
  func occlusion(pose: SkinPoseSample, faces indices: [Int]) -> [Int: [Float]] {
    guard let shadowLight else { return [:] }
    let frame = LightFrame(toLight: shadowLight.toLight, penumbra: penumbra)
    let all = worldQuads(pose, frame: frame)
    guard !all.isEmpty else { return [:] }

    // Bucket the quads in a grid across the light, so each face only looks at its neighborhood
    var gridLo = all[0].lo, gridHi = all[0].hi
    for q in all {
      gridLo = simd_min(gridLo, q.lo)
      gridHi = simd_max(gridHi, q.hi)
    }
    let cells = 24
    let cellSize = simd_max((gridHi - gridLo) / Float(cells), SIMD2(repeating: 0.0001))
    func cell(_ p: SIMD2<Float>) -> SIMD2<Int> {
      let c = (p - gridLo) / cellSize
      return SIMD2(min(cells - 1, max(0, Int(c.x))), min(cells - 1, max(0, Int(c.y))))
    }
    var grid = [[Int32]](repeating: [], count: cells * cells)
    for (i, q) in all.enumerated() {
      let a = cell(q.lo), b = cell(q.hi)
      for y in a.y...b.y {
        for x in a.x...b.x { grid[y * cells + x].append(Int32(i)) }
      }
    }
    var seen = [Int32](repeating: -1, count: all.count)

    var result: [Int: [Float]] = [:]
    for index in indices {
      let face = model.faces[index]
      guard let m = pose.world[face.bone] else { continue }
      let n4 = m * SIMD4(face.normal, 0)
      let n = simd_normalize(SIMD3(n4.x, n4.y, n4.z))
      guard simd_dot(n, shadowLight.toLight) > 0.02 else { continue }
      let lift = n * 0.02

      func world(_ local: SIMD3<Float>) -> SIMD3<Float> {
        let w = m * SIMD4(local, 1)
        return SIMD3(w.x, w.y, w.z) + lift
      }

      // Quads that can shadow some part of this face: overlapping it across the light (with the
      // kernel's reach) and reaching closer to the light than its lowest point
      let corners = [face.origin, face.origin + face.u, face.origin + face.v, face.origin + face.u + face.v].map(world)
      var lo = frame.across(corners[0]), hi = lo, bottom = simd_dot(corners[0], frame.toLight)
      for c in corners.dropFirst() {
        lo = simd_min(lo, frame.across(c))
        hi = simd_max(hi, frame.across(c))
        bottom = min(bottom, simd_dot(c, frame.toLight))
      }
      let reach = penumbra + 0.01
      lo -= reach
      hi += reach
      var quads: [WorldQuad] = []
      let a = cell(lo), b = cell(hi), stamp = Int32(index)
      for y in a.y...b.y {
        for x in a.x...b.x {
          for i in grid[y * cells + x] where seen[Int(i)] != stamp {
            seen[Int(i)] = stamp
            let q = all[Int(i)]
            if q.top > bottom, q.lo.x <= hi.x, q.hi.x >= lo.x, q.lo.y <= hi.y, q.hi.y >= lo.y { quads.append(q) }
          }
        }
      }
      guard !quads.isEmpty else { continue }

      if let texture = face.texture {
        let s = Self.maskScale
        let w = texture.width * s, h = texture.height * s
        // -1 = not computed yet
        var values = [Float](repeating: -1, count: w * h)
        func value(_ x: Int, _ y: Int) -> Float {
          let i = y * w + x
          if values[i] >= 0 { return values[i] }
          let fu = (Float(x) + 0.5) / Float(w), fv = 1 - (Float(y) + 0.5) / Float(h)
          let v = occlusion(at: world(face.origin + face.u * fu + face.v * fv), normal: n, frame: frame, quads: quads)
          values[i] = v
          return v
        }
        // Cast rays on a coarse lattice first; only cells whose corners disagree (shadow edges)
        // get every pixel. Shadows come from whole voxels, so they are wider than a cell.
        let step = max(1, s / 2)
        func lattice(_ n: Int) -> [Int] {
          var r = Array(Swift.stride(from: 0, to: n, by: step))
          if r.last != n - 1 { r.append(n - 1) }
          return r
        }
        let xs = lattice(w), ys = lattice(h)
        for j in 0..<(ys.count - 1) {
          let y0 = ys[j], y1 = ys[j + 1]
          for i in 0..<(xs.count - 1) {
            let x0 = xs[i], x1 = xs[i + 1]
            let a = value(x0, y0)
            let uniform = a == value(x1, y0) && a == value(x0, y1) && a == value(x1, y1)
            for y in y0...y1 {
              for x in x0...x1 where values[y * w + x] < 0 {
                if uniform { values[y * w + x] = a } else { _ = value(x, y) }
              }
            }
          }
        }
        for y in 0..<h {
          for x in 0..<w where values[y * w + x] < 0 { _ = value(x, y) }
        }
        if values.contains(where: { $0 > 0 }) { result[index] = values }
      } else {
        let value = occlusion(at: world(face.center), normal: n, frame: frame, quads: quads)
        if value > 0 { result[index] = [value] }
      }
    }
    return result
  }
}
