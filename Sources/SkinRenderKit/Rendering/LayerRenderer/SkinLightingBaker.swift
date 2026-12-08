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

  /// Soft shadow kernel radius in world units (matches shadowRadius 5 on a 1024² map)
  private let penumbra: Float = 0.3
  /// Mask resolution per texel
  static let maskScale = 2

  init(model: SkinLayerModel) {
    self.model = model
    self.shadowLight = model.lights.first { $0.castsShadow }
    self.casters = Self.makeCasters(model)
  }

  var shadowStrength: Float { shadowLight?.shadowStrength ?? 0 }

  // MARK: Poses

  /// Extra rotation of the whole character (see CharacterLayerView.characterTilt)
  var tilt = matrix_identity_float4x4

  func sample(state: SkinAnimationState, yaw: Float, walkTime: Double?, capeTime: Double?) -> SkinPoseSample {
    let root = SkinPose.root(rig: model.rig, yaw: yaw, extra: tilt)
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

  /// Occluder quads of one bone, in that bone's space
  private struct Caster {
    let origin: SIMD3<Float>
    let u: SIMD3<Float>
    let v: SIMD3<Float>
    let n: SIMD3<Float>
    let uu: Float
    let vv: Float
  }

  private let casters: [SkinBone: (lo: SIMD3<Float>, hi: SIMD3<Float>, quads: [Caster])]

  private static func makeCasters(_ model: SkinLayerModel) -> [SkinBone: (lo: SIMD3<Float>, hi: SIMD3<Float>, quads: [Caster])] {
    var result: [SkinBone: (lo: SIMD3<Float>, hi: SIMD3<Float>, quads: [Caster])] = [:]
    for face in model.faces where face.texture != nil || face.color.w > 0.5 {
      let q = Caster(origin: face.origin, u: face.u, v: face.v, n: face.normal,
                     uu: simd_length_squared(face.u), vv: simd_length_squared(face.v))
      let corners = [face.origin, face.origin + face.u, face.origin + face.v, face.origin + face.u + face.v]
      var entry = result[face.bone] ?? (lo: corners[0], hi: corners[0], quads: [])
      for c in corners {
        entry.lo = simd_min(entry.lo, c)
        entry.hi = simd_max(entry.hi, c)
      }
      entry.quads.append(q)
      result[face.bone] = entry
    }
    for (bone, entry) in result {
      result[bone] = (entry.lo - 0.01, entry.hi + 0.01, entry.quads)
    }
    return result
  }

  /// Ray toward the shadow light from each world point; returns the occluded fraction per point
  private final class RayCaster {
    struct BoneSpace {
      let bone: SkinBone
      let inverse: simd_float4x4
      let lo: SIMD3<Float>
      let hi: SIMD3<Float>
      let quads: [Caster]
    }
    let spaces: [BoneSpace]
    let offsets: [SIMD3<Float>]
    let dirLocal: [SIMD3<Float>]

    init(spaces: [BoneSpace], toLight: SIMD3<Float>, penumbra: Float) {
      self.spaces = spaces
      self.toLight = toLight
      // Kernel: center + 4 points on a ring perpendicular to the light
      let helper: SIMD3<Float> = abs(toLight.y) < 0.9 ? SIMD3(0, 1, 0) : SIMD3(1, 0, 0)
      let e1 = simd_normalize(simd_cross(toLight, helper)), e2 = simd_cross(toLight, e1)
      offsets = [.zero, e1 * penumbra, -e1 * penumbra, e2 * penumbra, -e2 * penumbra]
      dirLocal = spaces.map { space in
        let d = space.inverse * SIMD4(toLight, 0)
        return SIMD3(d.x, d.y, d.z)
      }
    }

    let toLight: SIMD3<Float>

    func occlusion(at p: SIMD3<Float>, normal n: SIMD3<Float>) -> Float {
      var hits = 0
      let ndl = max(0.05, simd_dot(n, toLight))
      for o in offsets {
        // Slide kernel samples that fall below the surface back up along the light direction,
        // like a shadow-map lookup at a neighboring texel
        let below = -simd_dot(o, n)
        let start = p + o + (below > 0 ? toLight * (below / ndl) : .zero)
        if blocked(start) { hits += 1 }
      }
      return Float(hits) / Float(offsets.count)
    }

    private func blocked(_ p: SIMD3<Float>) -> Bool {
      for (index, space) in spaces.enumerated() {
        let o4 = space.inverse * SIMD4(p, 1)
        let o = SIMD3(o4.x, o4.y, o4.z)
        let d = dirLocal[index]
        guard slab(o, d, space.lo, space.hi) else { continue }
        for q in space.quads {
          let denom = simd_dot(q.n, d)
          if abs(denom) < 1e-6 { continue }
          let t = simd_dot(q.n, q.origin - o) / denom
          if t <= 1e-3 { continue }
          let rel = o + d * t - q.origin
          let a = simd_dot(rel, q.u), b = simd_dot(rel, q.v)
          if a >= 0, a <= q.uu, b >= 0, b <= q.vv { return true }
        }
      }
      return false
    }

    private func slab(_ o: SIMD3<Float>, _ d: SIMD3<Float>, _ lo: SIMD3<Float>, _ hi: SIMD3<Float>) -> Bool {
      var tMin: Float = 0, tMax: Float = .greatestFiniteMagnitude
      for axis in 0..<3 {
        if abs(d[axis]) < 1e-8 {
          if o[axis] < lo[axis] || o[axis] > hi[axis] { return false }
          continue
        }
        var t0 = (lo[axis] - o[axis]) / d[axis], t1 = (hi[axis] - o[axis]) / d[axis]
        if t0 > t1 { swap(&t0, &t1) }
        tMin = max(tMin, t0)
        tMax = min(tMax, t1)
        if tMin > tMax { return false }
      }
      return true
    }
  }

  private func rayCaster(for pose: SkinPoseSample) -> RayCaster? {
    guard let shadowLight else { return nil }
    let spaces = casters.compactMap { bone, entry -> RayCaster.BoneSpace? in
      guard let world = pose.world[bone] else { return nil }
      return RayCaster.BoneSpace(bone: bone, inverse: world.inverse, lo: entry.lo, hi: entry.hi, quads: entry.quads)
    }
    return RayCaster(spaces: spaces, toLight: shadowLight.toLight, penumbra: penumbra)
  }

  /// Occlusion of the shadow light for every face at one pose.
  /// Textured faces get a (maskScale·w × maskScale·h) grid, row 0 at the top; others one value.
  /// Faces turned away from the light return nil (their self shadow already covers them).
  func occlusion(pose: SkinPoseSample, faces indices: [Int], maskScale: Int = SkinLightingBaker.maskScale) -> [Int: [Float]] {
    guard let shadowLight, let caster = rayCaster(for: pose) else { return [:] }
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

      if let texture = face.texture {
        let s = maskScale
        let w = texture.width * s, h = texture.height * s
        var values = [Float](repeating: 0, count: w * h)
        var any = false
        for y in 0..<h {
          for x in 0..<w {
            let fu = (Float(x) + 0.5) / Float(w), fv = 1 - (Float(y) + 0.5) / Float(h)
            let value = caster.occlusion(at: world(face.origin + face.u * fu + face.v * fv), normal: n)
            values[y * w + x] = value
            if value > 0 { any = true }
          }
        }
        if any { result[index] = values }
      } else {
        let value = caster.occlusion(at: world(face.center), normal: n)
        if value > 0 { result[index] = [value] }
      }
    }
    return result
  }
}
