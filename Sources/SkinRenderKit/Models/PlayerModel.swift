//
//  PlayerModel.swift
//  SkinRenderKit
//

import simd

/// Represents the supported Minecraft player model variants.
///
/// Steve and Alex differ only in arm width, which affects the arm boxes, their texture
/// regions and where they attach to the body.
public enum PlayerModel: String, CaseIterable {
  /// Classic model with wider arms (4 px in texture terms).
  case steve
  /// Slim model with narrower arms (3 px in texture terms).
  case alex

  /// Human‑readable display name for the model.
  var displayName: String {
    switch self {
    case .steve: return "Steve"
    case .alex:  return "Alex"
    }
  }

  /// Arm box size (width, height, depth)
  var armSize: SIMD3<Float> {
    switch self {
    case .steve: return SIMD3(4, 12, 4)
    case .alex:  return SIMD3(3, 12, 4)
    }
  }

  /// Arm sleeve overlay box size
  var armSleeveSize: SIMD3<Float> {
    switch self {
    case .steve: return SIMD3(4.5, 12.5, 4.5)
    case .alex:  return SIMD3(3.5, 12.5, 4.5)
    }
  }

  /// Arm attachment points (the arm's vertical center; the shoulder is half an arm higher)
  var armPositions: (left: SIMD3<Float>, right: SIMD3<Float>) {
    switch self {
    case .steve: return (SIMD3(6, 6, 0), SIMD3(-6, 6, 0))
    case .alex:  return (SIMD3(5.5, 6, 0), SIMD3(-5.5, 6, 0))
    }
  }

  /// Leg box size, the same for all models
  var legSize: SIMD3<Float> { SIMD3(4, 12, 4) }

  /// Leg sleeve overlay box size, the same for all models
  var legSleeveSize: SIMD3<Float> { SIMD3(4.5, 12.5, 4.5) }

  /// Hip attachment points, the same for all models
  var legPositions: (left: SIMD3<Float>, right: SIMD3<Float>) {
    (SIMD3(2, 0, 0), SIMD3(-2, 0, 0))
  }
}
