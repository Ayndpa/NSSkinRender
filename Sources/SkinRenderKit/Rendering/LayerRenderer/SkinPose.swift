//
//  SkinPose.swift
//  SkinRenderKit
//
//  Closed-form character animations (idle loop, cape sway), sampled by the layer renderer
//  for Core Animation keyframes and lighting.
//

import Foundation
import simd

/// Which animations are running
struct SkinAnimationState: Equatable {
  var idle: Bool = false
  var capeSway: Bool = false
}

enum SkinPose {

  static let idleCycle = CharacterDimensions.Animation.idleCycleDuration
  static let capeSegments: [TimeInterval] = [2.0, 1.5, 2.0, 1.5]
  static var capeCycle: TimeInterval { capeSegments.reduce(0, +) }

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

  // MARK: Idle

  /// One idle keyframe: euler angles (radians, applied Z·Y·X) and an offset in skin pixels
  struct IdleKey {
    let time: Double
    let rotation: SIMD3<Float>
    var position: SIMD3<Float> = .zero
  }

  /// Gentle breathing loop: the head looks around a little, the whole body sinks and leans
  /// slightly, the arms drift back. Parts are named from the character's side (rightArm is
  /// at -x, the viewer's left).
  static let idleKeys: [SkinBone: [IdleKey]] = [
    .head: [
      IdleKey(time: 0, rotation: SIMD3(0, 0, 0)),
      IdleKey(time: 1, rotation: SIMD3(-0.05, 0.1, 0)),
      IdleKey(time: 2, rotation: SIMD3(0.05, -0.1, 0)),
      IdleKey(time: 4, rotation: SIMD3(0, 0, 0)),
    ],
    .body: [
      IdleKey(time: 0, rotation: SIMD3(0, 0, 0)),
      IdleKey(time: 2, rotation: SIMD3(0.02, 0, 0), position: SIMD3(0, -0.2, 0)),
      IdleKey(time: 4, rotation: SIMD3(0, 0, 0)),
    ],
    .rightArm: [
      IdleKey(time: 0, rotation: SIMD3(0, 0, 0)),
      IdleKey(time: 2, rotation: SIMD3(0.05, 0, 0.02)),
      IdleKey(time: 4, rotation: SIMD3(0, 0, 0)),
    ],
    .leftArm: [
      IdleKey(time: 0, rotation: SIMD3(0, 0, 0)),
      IdleKey(time: 2, rotation: SIMD3(0.05, 0, -0.02)),
      IdleKey(time: 4, rotation: SIMD3(0, 0, 0)),
    ],
  ]

  /// Rotation and offset of a part at `time` seconds into the idle loop, smoothstep-eased
  /// between keyframes
  static func idle(_ bone: SkinBone, at time: Double) -> (rotation: SIMD3<Float>, position: SIMD3<Float>) {
    guard let keys = idleKeys[bone], let first = keys.first, let last = keys.last else { return (.zero, .zero) }
    var t = time.truncatingRemainder(dividingBy: idleCycle)
    if t < 0 { t += idleCycle }
    if t <= first.time { return (first.rotation, first.position) }
    if t >= last.time { return (last.rotation, last.position) }
    for (a, b) in zip(keys, keys.dropFirst()) where t <= b.time {
      let x = Float((t - a.time) / (b.time - a.time))
      let k = x * x * (3 - 2 * x)
      return (a.rotation + (b.rotation - a.rotation) * k, a.position + (b.position - a.position) * k)
    }
    return (last.rotation, last.position)
  }

  /// Z·Y·X euler rotation, the order the idle keyframes were authored in
  static func rotationZYX(_ e: SIMD3<Float>) -> simd_float4x4 {
    rotationZ(e.z) * rotationY(e.y) * rotationX(e.x)
  }

  // MARK: Bones

  /// Local transform of a bone (in the character root's space) at `idleTime` / `capeTime`
  /// seconds after those animations started
  static func local(
    _ bone: SkinBone,
    rig: SkinRig,
    state: SkinAnimationState,
    idleTime: Double?,
    capeTime: Double?
  ) -> simd_float4x4 {
    let position = rig.restPosition[bone] ?? .zero
    var euler = rig.restEuler[bone] ?? .zero

    if bone == .cape {
      euler = SIMD3(CharacterDimensions.capeBaseAngle, 0, 0)
      if state.capeSway, let capeTime { euler = capeEuler(capeTime) }
    }
    var local = translation(position) * rotation(euler: euler)

    guard state.idle, let idleTime else { return local }
    switch bone {
    case .head:
      // Turn around the neck, not the middle of the head
      let neck = position - SIMD3(0, Float(CharacterDimensions.headSize) / 2, 0)
      local = translation(neck) * rotationZYX(idle(.head, at: idleTime).rotation) * translation(-neck) * local
    case .rightArm, .leftArm:
      // Arms already pivot at the shoulder
      local = local * rotationZYX(idle(bone, at: idleTime).rotation)
    default: break
    }
    // The body keyframes move the whole character, around the middle of the torso
    let body = idle(.body, at: idleTime)
    let torso = rig.restPosition[.body] ?? .zero
    return translation(torso + body.position) * rotationZYX(body.rotation) * translation(-torso) * local
  }

  /// Cape pivot euler angles during the sway loop
  static func capeEuler(_ time: Double) -> SIMD3<Float> {
    let base = CharacterDimensions.capeBaseAngle
    let amp = CharacterDimensions.Animation.capeSwayAmplitude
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

  /// World transform of the character root
  static func root(rig: SkinRig, extra: simd_float4x4 = matrix_identity_float4x4) -> simd_float4x4 {
    rig.rootPlacement * extra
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
