//
//  SceneKitCharacterViewController+Actions.swift
//  SkinRenderKit
//

import SceneKit

extension SceneKitCharacterViewController {

  @objc func handleRightClick(_ gestureRecognizer: NSClickGestureRecognizer) {
    let location = gestureRecognizer.location(in: view)
    if isPointOverUIButton(location) { return }
    toggleIdleAnimationAction()
  }

  @objc func toggleOuterLayers() {
    showOuterLayers.toggle()
    characterNodes?.setOuterLayersHidden(!showOuterLayers)
    refreshLayers()
    toggleButton.title = showOuterLayers ? "Hide Outer Layers" : "Show Outer Layers"
  }

  @objc func toggleCape() {
    showCape.toggle()
    characterNodes?.setCapeHidden(!showCape)
    refreshLayers()
    capeToggleButton.title = showCape ? "Hide Cape" : "Show Cape"
  }

  @objc func toggleCapeAnimationAction() {
    let newState = !animationController.capeSwayEnabled
    animationController.toggleCapeAnimation(newState)
    refreshAnimations()
    capeAnimationButton.title = newState ? "Disable Animation" : "Enable Animation"
  }

  @objc func switchModelType() {
    playerModel = (playerModel == .steve) ? .alex : .steve
    modelTypeButton.title = "Switch to \(playerModel == .steve ? "Alex" : "Steve")"
    rebuildCharacter()
  }

  @objc func toggleIdleAnimationAction() {
    animationController.toggleIdleAnimation()
    refreshAnimations()
    idleAnimationButton.title = animationController.idleEnabled ? "Stop Idle" : "Start Idle"
  }

  private func isPointOverUIButton(_ point: CGPoint) -> Bool {
    guard debugMode else { return false }
    return allDebugButtons.contains { $0.frame.contains(point) }
  }

  var allDebugButtons: [NSButton] {
    [toggleButton, modelTypeButton, capeToggleButton, capeAnimationButton, idleAnimationButton]
  }
}
