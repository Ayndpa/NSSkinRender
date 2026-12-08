//
//  CharacterDimensions.swift
//  SkinRenderKit
//
//  Centralized constants for Minecraft character geometry, in skin pixels
//

import simd

/// Minecraft character geometry constants
public enum CharacterDimensions {

  /// Base head size (8x8x8 pixels)
  public static let headSize: Float = 8

  /// Hat overlay size
  public static let hatSize: Float = 8.25

  /// Head center Y position
  public static let headY: Float = 16

  /// Global character scale factor (1.0 = original size)
  public static let globalScale: Float = 0.8

  /// Global Y position offset for the character root
  public static let globalYOffset: Float = 3.0

  /// Body size (8x12x4 pixels)
  public static let bodySize = SIMD3<Float>(8, 12, 4)

  /// Body center Y position
  public static let bodyY: Float = 6

  /// Jacket overlay size
  public static let jacketSize = SIMD3<Float>(8.125, 12.125, 4.125)

  /// Cape size (10x16 pixels, 0.5 thick)
  public static let capeSize = SIMD3<Float>(10, 16, 0.5)

  /// Cape pivot position (shoulder line, behind the body)
  public static let capePivot = SIMD3<Float>(0, 11, -2.5)

  /// Cape Y offset from pivot
  public static let capeYOffset: Float = -8

  /// Cape base backward tilt angle (~12.8°)
  public static let capeBaseAngle: Float = .pi / 14

  /// Default camera position
  public static let cameraPosition = SIMD3<Float>(0, 6, 35)

  /// Default camera look-at target
  public static let cameraTarget = SIMD3<Float>(0, 6, 0)

  /// Animation configuration constants
  public enum Animation {
    /// Idle loop duration (seconds)
    public static let idleCycleDuration: Double = 4

    /// Cape sway base amplitude (~7.5°)
    public static let capeSwayAmplitude: Float = .pi / 24

    /// Cape side sway angle
    public static let capeSideSwayAngle: Float = .pi / 40
  }
}
