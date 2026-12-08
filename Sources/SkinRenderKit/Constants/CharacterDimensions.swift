//
//  CharacterDimensions.swift
//  SkinRenderKit
//
//  Centralized constants for Minecraft character geometry
//

import CoreGraphics
import SceneKit

/// Minecraft character geometry constants
public enum CharacterDimensions {

  /// Base head size (8x8x8 pixels)
  public static let headSize: CGFloat = 8

  /// Hat overlay size (8.25x8.25x8.25 pixels, thickness 0.25)
  public static let hatSize: CGFloat = 8.25

  /// Head center Y position
  public static let headY: CGFloat = 16

  /// Global character scale factor (1.0 = original size)
  /// Reduce to make the model appear smaller on screen
  public static let globalScale: CGFloat = 0.8

  /// Global Y position offset for the character root node
  /// Move model position up
  public static let globalYOffset: CGFloat = 3.0

  /// Body width (8 pixels)
  public static let bodyWidth: CGFloat = 8

  /// Body height (12 pixels)
  public static let bodyHeight: CGFloat = 12

  /// Body depth (4 pixels)
  public static let bodyDepth: CGFloat = 4

  /// Body center Y position
  public static let bodyY: CGFloat = 6

  /// Jacket overlay width (thickness 0.125)
  public static let jacketWidth: CGFloat = 8.125

  /// Jacket overlay height (thickness 0.125)
  public static let jacketHeight: CGFloat = 12.125

  /// Jacket overlay depth (thickness 0.125)
  public static let jacketDepth: CGFloat = 4.125

  /// Cape width (10 pixels)
  public static let capeWidth: CGFloat = 10

  /// Cape height (16 pixels)
  public static let capeHeight: CGFloat = 16

  /// Cape depth/thickness (0.5 pixel)
  public static let capeDepth: CGFloat = 0.5

  /// Cape pivot Y position (shoulder line)
  public static let capePivotY: CGFloat = 11

  /// Cape pivot Z position (behind body)
  public static let capePivotZ: CGFloat = -2.5

  /// Cape Y offset from pivot
  public static let capeYOffset: CGFloat = -8

  /// Cape base backward tilt angle (~12.8°)
  public static let capeBaseAngle: Float = .pi / 14

  /// Elytra wing width (10 pixels)
  public static let elytraWingWidth: CGFloat = 10

  /// Elytra wing height (20 pixels)
  public static let elytraWingHeight: CGFloat = 20

  /// Elytra pivot Y position (shoulder line, same as cape)
  public static let elytraPivotY: CGFloat = capePivotY

  /// Elytra pivot Z position (behind body, same as cape)
  public static let elytraPivotZ: CGFloat = capePivotZ

  /// Elytra wing Y offset from pivot
  public static let elytraWingYOffset: CGFloat = -10

  /// Elytra wing X offset (horizontal distance from center)
  public static let elytraWingXOffset: CGFloat = 5.5

  /// Elytra base fold angle when not flying (wings folded, ~30°)
  public static let elytraFoldAngle: Float = .pi / 6

  /// Elytra Z offset for tilted appearance (forward/backward tilt)
  public static let elytraWingZOffset: CGFloat = 0.5

  /// Elytra backward tilt angle for natural appearance
  public static let elytraTiltAngle: Float = .pi / 12  // ~15°

  /// Default camera position
  public static let cameraPosition = SCNVector3(0, 6, 35)

  /// Default camera look-at target
  public static let cameraTarget = SCNVector3(0, 6, 0)

  /// Rendering order priorities for Z-fighting prevention
  public enum RenderingOrder {
    /// Outer overlay layers
    public static let outerLayers: Int = 200
  }

  /// Animation configuration constants
  public enum Animation {
    /// Arm swing amplitude during walking (45°)
    public static let armSwingAmplitude: CGFloat = .pi / 4

    /// Leg swing amplitude during walking (36°)
    public static let legSwingAmplitude: CGFloat = .pi / 5

    /// Walking cycle duration (seconds)
    public static let walkingCycleDuration: TimeInterval = 0.8

    /// Head bob distance during walking
    public static let headBobDistance: CGFloat = 0.3

    /// Cape sway base amplitude (~7.5°)
    public static let capeSwayAmplitude: Float = .pi / 24

    /// Cape sway multiplier when walking
    public static let capeSwayWalkingMultiplier: Float = 1.9

    /// Cape side sway angle
    public static let capeSideSwayAngle: Float = .pi / 40
  }
}
