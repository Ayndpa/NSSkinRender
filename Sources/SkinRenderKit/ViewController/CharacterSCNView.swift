//
//  CharacterSCNView.swift
//  SkinRenderKit
//
//  SCNView subclass that keeps single-finger / mouse camera orbiting
//  while ignoring trackpad gestures that require two or more fingers.
//

import AppKit
import SceneKit

/// `SCNView` used by the character renderer.
///
/// With `allowsCameraControl` enabled the built-in camera controller responds to
/// mouse drags, scroll wheel events, pinch, and rotation gestures. Inside a
/// scrollable SwiftUI container the two-finger trackpad gestures are easy to
/// trigger accidentally and make the character appear to jump around, so this
/// subclass swallows them while keeping the single-finger / mouse drag orbit
/// interaction intact.
final class CharacterSCNView: SCNView {

  /// Two-finger scroll (also mouse scroll wheel) – default behavior is camera translation.
  override func scrollWheel(with event: NSEvent) {
    // Intentionally ignored.
  }

  /// Pinch – default behavior is moving the camera forward/backward.
  override func magnify(with event: NSEvent) {
    // Intentionally ignored.
  }

  /// Two-finger rotation – default behavior is rolling the camera around its Z axis.
  override func rotate(with event: NSEvent) {
    // Intentionally ignored.
  }

  /// Two-finger double tap.
  override func smartMagnify(with event: NSEvent) {
    // Intentionally ignored.
  }
}
