//
//  CharacterAnimationController.swift
//  SkinRenderKit
//
//  Controller for managing character animations (idle, cape sway)
//

import SceneKit

/// Controller responsible for managing all character animations
public final class CharacterAnimationController {

  private weak var characterNodes: CharacterNodeBuilder.CharacterNodes?

  /// Whether the idle animation is enabled
  public private(set) var idleEnabled: Bool = false

  /// Whether cape sway animation is enabled
  public private(set) var capeSwayEnabled: Bool = true

  /// Base amplitude for cape sway animation
  public var baseCapeSwayAmplitude: Float = CharacterDimensions.Animation.capeSwayAmplitude

  private enum AnimationKey {
    static let capeSway = "capeSwayAnimation"
  }

  public init() {}

  /// Attach character nodes to control
  /// - Parameter nodes: The character nodes to animate
  public func attach(to nodes: CharacterNodeBuilder.CharacterNodes) {
    self.characterNodes = nodes
  }

  /// Start the idle animation. The layer renderer draws the motion (SkinPose); the rig itself
  /// stays in its rest pose.
  public func startIdleAnimation() {
    idleEnabled = true
  }

  /// Stop the idle animation
  public func stopIdleAnimation() {
    idleEnabled = false
  }

  /// Toggle idle animation state
  public func toggleIdleAnimation() {
    if idleEnabled {
      stopIdleAnimation()
    } else {
      startIdleAnimation()
    }
  }

  /// Add cape sway animation
  public func addCapeSwayAnimation() {
    guard let capePivot = characterNodes?.capePivot else { return }

    let swayAmplitude = baseCapeSwayAmplitude
    let capeBaseAngle = CharacterDimensions.capeBaseAngle
    let capeSideSwayAngle = CharacterDimensions.Animation.capeSideSwayAngle

    // Animation sequence: sway left, center, right, center
    let rotateLeft = SCNAction.rotateTo(
      x: CGFloat(capeBaseAngle + swayAmplitude),
      y: 0,
      z: CGFloat(capeSideSwayAngle),
      duration: 2.0
    )

    let rotateCenter = SCNAction.rotateTo(
      x: CGFloat(capeBaseAngle),
      y: 0,
      z: 0,
      duration: 1.5
    )

    let rotateRight = SCNAction.rotateTo(
      x: CGFloat(capeBaseAngle + swayAmplitude),
      y: 0,
      z: CGFloat(-capeSideSwayAngle),
      duration: 2.0
    )

    // Smooth easing
    rotateLeft.timingMode = .easeInEaseOut
    rotateCenter.timingMode = .easeInEaseOut
    rotateRight.timingMode = .easeInEaseOut

    let swaySequence = SCNAction.sequence([
      rotateLeft, rotateCenter, rotateRight, rotateCenter
    ])

    capePivot.runAction(
      SCNAction.repeatForever(swaySequence),
      forKey: AnimationKey.capeSway
    )
  }

  /// Toggle cape sway animation
  /// - Parameter enabled: Whether to enable cape animation
  public func toggleCapeAnimation(_ enabled: Bool) {
    guard let capePivot = characterNodes?.capePivot else { return }

    capeSwayEnabled = enabled

    if enabled {
      if capePivot.action(forKey: AnimationKey.capeSway) == nil {
        addCapeSwayAnimation()
      }
    } else {
      capePivot.removeAction(forKey: AnimationKey.capeSway)
      // Reset to base rotation
      capePivot.eulerAngles = SCNVector3(CharacterDimensions.capeBaseAngle, 0, 0)
    }
  }

  /// Refresh cape sway animation
  public func refreshCapeSwayAnimation() {
    guard capeSwayEnabled else { return }
    characterNodes?.capePivot?.removeAction(forKey: AnimationKey.capeSway)
    addCapeSwayAnimation()
  }

  /// Stop all animations and reset to default state
  public func resetAllAnimations() {
    guard let nodes = characterNodes else { return }

    stopIdleAnimation()

    // Stop cape
    toggleCapeAnimation(false)
  }
}
