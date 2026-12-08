//
//  SkinPose.swift
//  SkinRenderKit
//
//  Closed-form version of the SCNAction animations in CharacterAnimationController, so the
//  layer renderer can sample the same motion for Core Animation keyframes and lighting.
//

import Foundation
import simd

/// Which animations are running
struct SkinAnimationState: Equatable {
  var walking: Bool = false
  var capeSway: Bool = false
  /// Seconds per turn; 0 = no rotation
  var rotationDuration: TimeInterval = 0
}

enum SkinPose {

  static let walkCycle = CharacterDimensions.Animation.walkingCycleDuration
  static let capeSegments: [TimeInterval] = [2.0, 1.5, 2.0, 1.5]
  static var capeCycle: TimeInterval { capeSegments.reduce(0, +) }
  /// Walking starts a quarter cycle in, where the limbs pass through their rest angle
  static let walkStartOffset: TimeInterval = walkCycle / 4

  // MARK: Timing

  /// SCNActionTimingMode.easeInEaseOut (cubic bezier 0.42, 0, 0.58, 1)
  static func ease(_ x: Double) -> Double {
    let x = min(1, max(0, x))
    let p1x = 0.42, p2x = 0.58
    func bx(_ t: Double) -> Double { 3 * (1 - t) * (1 - t) * t * p1x + 3 * (1 - t) * t * t * p2x + t * t * t }
    func dbx(_ t: Double) -> Double {
      3 * (1 - t) * (1 - t) * p1x + 6 * (1 - t) * t * (p2x - p1x) + 3 * t * t * (1 - p2x)
    }
    var t = x
    for _ in 0..<8 {
      let d = dbx(t)
      if abs(d) < 1e-6 { break }
      t -= (bx(t) - x) / d
      t = min(1, max(0, t))
    }
    // y control points are 0 and 1
    return 3 * (1 - t) * t * t + t * t * t
  }

  /// Limb swing in -1...1: forward half then backward half, eased like the SCNAction sequence
  static func swing(_ walkTime: Double) -> Double {
    let half = walkCycle / 2
    var q = walkTime.truncatingRemainder(dividingBy: walkCycle)
    if q < 0 { q += walkCycle }
    q /= half
    return q < 1 ? -1 + 2 * ease(q) : 1 - 2 * ease(q - 1)
  }

  // MARK: Bones

  /// Local transform of a bone at `time` seconds after the animations started
  static func local(
    _ bone: SkinBone,
    rig: SkinRig,
    state: SkinAnimationState,
    walkTime: Double?,
    capeTime: Double?
  ) -> simd_float4x4 {
    var position = rig.restPosition[bone] ?? .zero
    var euler = rig.restEuler[bone] ?? .zero

    if state.walking, let walkTime {
      let s = Float(swing(walkTime + walkStartOffset))
      let arm = Float(CharacterDimensions.Animation.armSwingAmplitude)
      let leg = Float(CharacterDimensions.Animation.legSwingAmplitude)
      switch bone {
      case .rightArm: euler = SIMD3(arm * s, 0, 0)
      case .leftArm: euler = SIMD3(-arm * s, 0, 0)
      case .rightLeg: euler = SIMD3(-leg * s, 0, 0)
      case .leftLeg: euler = SIMD3(leg * s, 0, 0)
      case .head:
        position.y = Float(CharacterDimensions.headY)
          + Float(CharacterDimensions.Animation.headBobDistance) * (s + 1) / 2
      default: break
      }
    }

    if bone == .cape {
      euler = SIMD3(CharacterDimensions.capeBaseAngle, 0, 0)
      if state.capeSway, let capeTime { euler = capeEuler(capeTime, walking: state.walking) }
    }

    return translation(position) * rotation(euler: euler)
  }

  /// Cape pivot euler angles during the sway loop
  static func capeEuler(_ time: Double, walking: Bool) -> SIMD3<Float> {
    let base = CharacterDimensions.capeBaseAngle
    let amp = CharacterDimensions.Animation.capeSwayAmplitude
      * (walking ? CharacterDimensions.Animation.capeSwayWalkingMultiplier : 1)
    let side = CharacterDimensions.Animation.capeSideSwayAngle
    let targets: [SIMD2<Float>] = [SIMD2(base + amp, side), SIMD2(base, 0), SIMD2(base + amp, -side), SIMD2(base, 0)]

    var t = time.truncatingRemainder(dividingBy: capeCycle)
    if t < 0 { t += capeCycle }
    var index = 0
    while index < 3 && t >= capeSegments[index] {
      t -= capeSegments[index]
      index += 1
    }
    let from = targets[(index + 3) % 4], to = targets[index]
    let k = Float(ease(t / capeSegments[index]))
    let xz = from + (to - from) * k
    return SIMD3(xz.x, 0, xz.y)
  }

  /// World transform of the character root for a given spin angle
  static func root(rig: SkinRig, yaw: Float, extra: simd_float4x4 = matrix_identity_float4x4) -> simd_float4x4 {
    rig.rootPlacement * extra * rotation(euler: SIMD3(0, yaw, 0))
  }

  // MARK: Matrices

  static func translation(_ t: SIMD3<Float>) -> simd_float4x4 {
    var m = matrix_identity_float4x4
    m.columns.3 = SIMD4(t, 1)
    return m
  }

  /// SceneKit euler composition: R = Ry(yaw) · Rx(pitch) · Rz(roll)
  static func rotation(euler e: SIMD3<Float>) -> simd_float4x4 {
    rotationY(e.y) * rotationX(e.x) * rotationZ(e.z)
  }

  static func rotationX(_ a: Float) -> simd_float4x4 {
    let c = cosf(a), s = sinf(a)
    return simd_float4x4(columns: (SIMD4(1, 0, 0, 0), SIMD4(0, c, s, 0), SIMD4(0, -s, c, 0), SIMD4(0, 0, 0, 1)))
  }

  static func rotationY(_ a: Float) -> simd_float4x4 {
    let c = cosf(a), s = sinf(a)
    return simd_float4x4(columns: (SIMD4(c, 0, -s, 0), SIMD4(0, 1, 0, 0), SIMD4(s, 0, c, 0), SIMD4(0, 0, 0, 1)))
  }

  static func rotationZ(_ a: Float) -> simd_float4x4 {
    let c = cosf(a), s = sinf(a)
    return simd_float4x4(columns: (SIMD4(c, s, 0, 0), SIMD4(-s, c, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(0, 0, 0, 1)))
  }
}
