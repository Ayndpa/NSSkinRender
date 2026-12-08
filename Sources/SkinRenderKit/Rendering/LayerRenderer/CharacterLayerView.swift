//
//  CharacterLayerView.swift
//  SkinRenderKit
//
//  Draws the character as a tree of 3D-transformed Core Animation layers. The window server
//  composites them on the GPU, so the app keeps no Metal device, drawables or depth buffers,
//  and every animation (motion, lighting, shadows) is a keyframe animation the render server
//  plays back without waking the app.
//

import AppKit
import QuartzCore
import simd

final class CharacterLayerView: NSView {

  // MARK: Layer tree

  private let hostLayer = CALayer()
  /// Carries the perspective; centered (AppKit pins the hosting layer's anchor to its corner)
  private let stageLayer = CALayer()
  /// World → camera (+ focal distance) transform; changes while orbiting
  private let cameraLayer = CATransformLayer()
  /// Character placement (translation × scale)
  private let rootLayer = CATransformLayer()
  private var boneLayers: [SkinBone: CATransformLayer] = [:]

  private final class FaceLayers {
    let base: CALayer
    var shadow: CALayer?
    init(base: CALayer) { self.base = base }
  }
  private var faceLayers: [FaceLayers] = []
  /// Poses of the last bake, used to hide faces turned away from the camera
  private var visibilityPlans: [SkinBakePlan] = []
  /// Per face: shown at each sample of its plan (nil = always shown)
  private var visibility: [[Bool]?] = []

  // MARK: State

  private var model: SkinLayerModel?
  private var baker: SkinLightingBaker?
  private(set) var state = SkinAnimationState()
  private var occlusionCache: [String: SkinOcclusion] = [:]
  private var bakeGeneration = 0
  private let bakeQueue = DispatchQueue(label: "SkinRenderKit.layerBake", qos: .userInitiated)

  /// Media time origins of the running loops
  private var idleBegin: CFTimeInterval = 0
  private var capeBegin: CFTimeInterval = 0

  var backgroundColor: NSColor = .clear {
    didSet { withoutActions { hostLayer.backgroundColor = backgroundColor.cgColor } }
  }

  /// Bake shadows (disable for quick previews)
  var shadowsEnabled = true

  /// Extra rotation of the whole character (tests / previews), SceneKit euler order
  var characterTilt = SIMD3<Float>(0, 0, 0) {
    didSet {
      guard characterTilt != oldValue, let model else { return }
      withoutActions { rootLayer.transform = CATransform3D(model.rig.rootPlacement * SkinPose.rotation(euler: characterTilt)) }
      occlusionCache.removeAll()
      rebake()
    }
  }

  /// True while shadows are being computed in the background
  private(set) var isBaking = false

  var debugFaceCount: Int { faceLayers.count }
  var debugCulling = true
  var debugCulledCount: Int { visibility.filter { $0?.contains(false) ?? false }.count }
  var debugIdleBegin: CFTimeInterval { idleBegin }
  var debugCapeBegin: CFTimeInterval { capeBegin }

  // MARK: Camera

  private var camera = SkinCamera(position: SIMD3(0, 6, 35), target: SIMD3(0, 6, 0), fieldOfView: .pi / 3)
  private var azimuth: Float = 0
  private var elevation: Float = 0
  private var distance: Float = 35
  private var focal: Float = 1

  /// Radians of orbit per point dragged
  private let orbitSensitivity: Float = 0.01
  private var lastDragPoint: NSPoint?
  private var lastDragTime: TimeInterval = 0
  private var velocity = SIMD2<Float>(0, 0)
  private var inertiaTimer: Timer?
  private var relightWorkItem: DispatchWorkItem?

  // MARK: Init

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    commonInit()
  }

  required init?(coder: NSCoder) {
    super.init(coder: coder)
    commonInit()
  }

  private func commonInit() {
    hostLayer.masksToBounds = true
    hostLayer.backgroundColor = backgroundColor.cgColor
    hostLayer.addSublayer(stageLayer)
    stageLayer.addSublayer(cameraLayer)
    cameraLayer.addSublayer(rootLayer)
    for layer in [hostLayer, stageLayer, cameraLayer, rootLayer] as [CALayer] {
      layer.actions = Self.noActions
    }
    // Layer-hosting view: we own the layer tree
    layer = hostLayer
    wantsLayer = true
    layerContentsRedrawPolicy = .never
  }

  private static let noActions: [String: CAAction] = [
    "transform": NSNull(), "position": NSNull(), "bounds": NSNull(), "contents": NSNull(),
    "opacity": NSNull(), "backgroundColor": NSNull(), "sublayers": NSNull(), "onOrderIn": NSNull(),
    "onOrderOut": NSNull(), "hidden": NSNull(), "sublayerTransform": NSNull(),
  ]

  override var isFlipped: Bool { false }
  override var isOpaque: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func layout() {
    super.layout()
    updateProjection()
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    updateProjection()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    hostLayer.contentsScale = window?.backingScaleFactor ?? 2
  }

  // MARK: Content

  /// Show a new character (or nothing)
  func display(model: SkinLayerModel?, state: SkinAnimationState) {
    let first = self.model == nil
    self.model = model
    self.baker = model.map { SkinLightingBaker(model: $0) }
    occlusionCache.removeAll()
    if let model, first {
      camera = model.camera
      let offset = model.camera.position - model.camera.target
      distance = simd_length(offset)
      azimuth = atan2f(offset.x, offset.z)
      elevation = asinf(max(-1, min(1, offset.y / max(distance, 0.0001))))
      updateProjection()
    }
    buildLayers()
    applyStateChange(from: self.state, to: state, now: CACurrentMediaTime(), animated: false)
    self.state = state
    rebake(synchronous: true)
  }

  /// Switch animations on/off, keeping running loops in phase
  func update(state newState: SkinAnimationState) {
    guard newState != state else { return }
    applyStateChange(from: state, to: newState, now: CACurrentMediaTime(), animated: true)
    state = newState
    rebake()
  }

  func clear() {
    bakeGeneration += 1
    isBaking = false
    inertiaTimer?.invalidate()
    inertiaTimer = nil
    relightWorkItem?.cancel()
    model = nil
    baker = nil
    occlusionCache.removeAll()
    withoutActions {
      faceLayers.forEach { $0.base.removeFromSuperlayer() }
      boneLayers.values.forEach { $0.removeFromSuperlayer() }
    }
    faceLayers = []
    boneLayers = [:]
    visibilityPlans = []
    visibility = []
  }

  // MARK: Layer construction

  private func buildLayers() {
    withoutActions {
      faceLayers.forEach { $0.base.removeFromSuperlayer() }
      boneLayers.values.forEach { $0.removeFromSuperlayer() }
      faceLayers = []
      boneLayers = [:]
      guard let model else { return }

      rootLayer.transform = CATransform3D(model.rig.rootPlacement * SkinPose.rotation(euler: characterTilt))
      for bone in SkinBone.allCases where model.bones.contains(bone) {
        let layer = CATransformLayer()
        layer.actions = Self.noActions
        layer.transform = CATransform3D(SkinPose.local(bone, rig: model.rig, state: SkinAnimationState(), idleTime: nil, capeTime: nil))
        rootLayer.addSublayer(layer)
        boneLayers[bone] = layer
      }

      let closed = model.closedEdges()
      for (index, face) in model.faces.enumerated() {
        let layer = CALayer()
        layer.actions = Self.noActions
        layer.bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        layer.position = .zero
        layer.allowsEdgeAntialiasing = true
        // Smooth only edges that can be silhouettes: where the next face carries on the surface,
        // both would only half cover the pixels along the shared edge, leaving a thin line
        var smoothed: CAEdgeAntialiasingMask = []
        if !closed[index].contains(.minU) { smoothed.insert(.layerLeftEdge) }
        if !closed[index].contains(.maxU) { smoothed.insert(.layerRightEdge) }
        if !closed[index].contains(.minV) { smoothed.insert(.layerBottomEdge) }
        if !closed[index].contains(.maxV) { smoothed.insert(.layerTopEdge) }
        layer.edgeAntialiasingMask = smoothed
        layer.magnificationFilter = .nearest
        layer.minificationFilter = .nearest

        // Faces keep their exact size: grown faces would poke out past the corners of voxels
        // or under their neighbours, and get sorted in front of them, drawing lines across the skin
        let u = face.u, v = face.v
        let cross = simd_cross(face.u, face.v)
        let n = simd_length(cross) > 0 ? simd_normalize(cross) : face.normal
        let c = face.center
        layer.transform = CATransform3D(simd_float4x4(columns: (SIMD4(u, 0), SIMD4(v, 0), SIMD4(n, 0), SIMD4(c, 1))))
        // Back faces of closed boxes are never visible: let the render server cull them
        layer.isDoubleSided = face.doubleSided || simd_dot(n, face.normal) < 0
        boneLayers[face.bone]?.addSublayer(layer)
        faceLayers.append(FaceLayers(base: layer))
      }
      visibility = Array(repeating: nil, count: faceLayers.count)
      visibilityPlans = []
    }
  }

  // MARK: Animation

  private func applyStateChange(from old: SkinAnimationState, to new: SkinAnimationState, now: CFTimeInterval, animated: Bool) {
    if new.idle && !old.idle { idleBegin = now }
    if new.capeSway && !old.capeSway { capeBegin = now }

    guard let model else { return }
    withoutActions {
      for (bone, layer) in boneLayers {
        // Every bone follows the idle loop (the torso bob carries the cape too); the cape also sways
        let idle = new.idle
        let sway = bone == .cape && new.capeSway
        let previous = layer.presentation()?.transform
        layer.removeAnimation(forKey: "pose")
        let rest = SkinPose.local(bone, rig: model.rig, state: SkinAnimationState(), idleTime: nil, capeTime: nil)
        layer.transform = CATransform3D(rest)
        if idle || sway {
          // Both loops together repeat after the product of their lengths
          let duration = (idle ? SkinPose.idleCycle : 1) * (sway ? SkinPose.capeCycle : 1)
          let begin = sway ? capeBegin : idleBegin
          let count = max(32, Int(duration * 10))
          let values: [NSValue] = (0...count).map { k in
            let t = duration * Double(k) / Double(count)
            return NSValue(caTransform3D: CATransform3D(SkinPose.local(
              bone, rig: model.rig, state: new,
              idleTime: idle ? t + (begin - idleBegin) : nil, capeTime: sway ? t + (begin - capeBegin) : nil
            )))
          }
          let animation = CAKeyframeAnimation(keyPath: "transform")
          animation.values = values
          animation.keyTimes = (0...count).map { NSNumber(value: Double($0) / Double(count)) }
          animation.duration = duration
          animation.repeatCount = .infinity
          animation.beginTime = begin
          animation.isRemovedOnCompletion = false
          layer.add(animation, forKey: "pose")
        } else if animated, let previous, !CATransform3DEqualToTransform(previous, layer.transform) {
          // Ease back to rest like SCNTransaction(animationDuration: 0.25)
          let settle = CABasicAnimation(keyPath: "transform")
          settle.fromValue = NSValue(caTransform3D: previous)
          settle.toValue = NSValue(caTransform3D: layer.transform)
          settle.duration = 0.25
          settle.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
          layer.add(settle, forKey: "pose")
        }
      }
    }
  }

  // MARK: Lighting

  /// Sample plans for the current animation state
  private func plans() -> [SkinBakePlan] {
    guard let model, let baker else { return [] }
    var bodyFaces: [Int] = [], capeFaces: [Int] = []
    for (i, face) in model.faces.enumerated() {
      if face.bone == .cape { capeFaces.append(i) } else { bodyFaces.append(i) }
    }
    let s = state

    func plan(faces: [Int], cape: Bool) -> SkinBakePlan {
      if cape ? s.capeSway : s.idle {
        let duration = cape ? SkinPose.capeCycle : SkinPose.idleCycle
        let count = cape ? 28 : 16
        let poses = (0..<count).map { k in
          let t = duration * Double(k) / Double(count)
          return baker.sample(state: s, idleTime: cape ? nil : t, capeTime: cape ? t : nil)
        }
        return SkinBakePlan(duration: duration, beginTime: cape ? capeBegin : idleBegin, poses: poses, faces: faces,
                            signature: "\(cape ? "cape" : "idle")\(count)-\(s.idle)")
      }
      let pose = baker.sample(state: s, idleTime: nil, capeTime: nil)
      return SkinBakePlan(duration: 0, beginTime: 0, poses: [pose], faces: faces, signature: "rest")
    }

    var result: [SkinBakePlan] = []
    if !bodyFaces.isEmpty { result.append(plan(faces: bodyFaces, cape: false)) }
    if !capeFaces.isEmpty { result.append(plan(faces: capeFaces, cape: true)) }
    return result
  }

  private var eye: SIMD3<Float> {
    let m = cameraWorld()
    return SIMD3(m.columns.3.x, m.columns.3.y, m.columns.3.z)
  }

  /// Recompute lighting (and shadows when the poses changed)
  /// - Parameter synchronous: bake missing shadows before returning. Used for a newly shown
  ///   character, so its first frame already has shadows instead of darkening a few frames later
  ///   (the whole bake takes ~10-60 ms in release builds).
  private func rebake(synchronous: Bool = false) {
    guard let baker else { return }
    baker.tilt = SkinPose.rotation(euler: characterTilt)
    bakeGeneration += 1
    let generation = bakeGeneration
    let plans = plans()
    visibilityPlans = plans
    updateVisibility()
    let eye = self.eye
    let cache = occlusionCache
    let shadows = shadowsEnabled && baker.shadowStrength > 0
    let needsShadowWork = shadows && plans.contains { cache[$0.signature] == nil }

    /// Lighting of every plan, baking the shadows that aren't cached yet
    let bake = { () -> (occlusions: [String: SkinOcclusion], appearances: [[Int: SkinFaceAppearance]]) in
      var occlusions: [String: SkinOcclusion] = [:]
      let appearances = plans.enumerated().map { i, plan -> [Int: SkinFaceAppearance] in
        var occlusion = shadows ? cache[plan.signature] : nil
        if occlusion == nil, shadows {
          occlusion = SkinLayerBake.occlusion(plan: plan, baker: baker)
          occlusions[plan.signature] = occlusion
        }
        return SkinLayerBake.appearances(plan: plan, planIndex: i, baker: baker, occlusion: occlusion, eye: eye)
      }
      return (occlusions, appearances)
    }

    guard needsShadowWork, !synchronous else {
      isBaking = false
      let result = bake()
      occlusionCache.merge(result.occlusions) { new, _ in new }
      apply(plans: plans, appearances: result.appearances)
      return
    }

    // New poses of a character already on screen: show their lighting right away, shadows follow
    apply(plans: plans, appearances: plans.enumerated().map { i, plan in
      SkinLayerBake.appearances(plan: plan, planIndex: i, baker: baker, occlusion: cache[plan.signature], eye: eye)
    })
    isBaking = true
    bakeQueue.async { [weak self] in
      let result = bake()
      DispatchQueue.main.async {
        guard let self, generation == self.bakeGeneration else { return }
        self.isBaking = false
        self.occlusionCache.merge(result.occlusions) { new, _ in new }
        self.apply(plans: plans, appearances: result.appearances)
      }
    }
  }

  private func apply(plans: [SkinBakePlan], appearances: [[Int: SkinFaceAppearance]]) {
    withoutActions {
      for (planIndex, plan) in plans.enumerated() {
        let count = plan.poses.count
        let loops = plan.duration > 0 && count > 1
        let keyTimes = loops ? (0...count).map { NSNumber(value: Double($0) / Double(count)) } : []

        func keyframes(_ keyPath: String, _ values: [Any], discrete: Bool = false) -> CAKeyframeAnimation {
          let animation = discrete ? Self.discreteLoop(keyPath, values) : CAKeyframeAnimation(keyPath: keyPath)
          if !discrete {
            animation.values = values + [values[0]]
            animation.keyTimes = keyTimes
            animation.calculationMode = .linear
          }
          animation.duration = plan.duration
          animation.repeatCount = .infinity
          animation.beginTime = plan.beginTime
          animation.isRemovedOnCompletion = false
          return animation
        }

        for (index, look) in appearances[planIndex] {
          guard index < faceLayers.count else { continue }
          let layers = faceLayers[index]
          let base = layers.base
          base.removeAnimation(forKey: "light")

          switch look.base {
          case .color(let color):
            base.contents = nil
            base.backgroundColor = color
          case .colors(let colors):
            base.contents = nil
            base.backgroundColor = colors[0]
            if loops { base.add(keyframes("backgroundColor", colors), forKey: "light") }
          case .image(let image):
            base.backgroundColor = nil
            base.contents = image
          case .images(let images):
            base.backgroundColor = nil
            base.contents = images[0]
            // A linear contents animation cross-fades between the lit images on the render server
            if loops { base.add(keyframes("contents", images), forKey: "light") }
          }

          // Shadows
          if let masks = look.shadow {
            let overlay = layers.shadow ?? makeOverlay(in: base, below: nil)
            layers.shadow = overlay
            overlay.removeAllAnimations()
            overlay.backgroundColor = nil
            overlay.magnificationFilter = .linear
            overlay.minificationFilter = .linear
            overlay.contents = masks[0]
            if loops, masks.count > 1, masks.contains(where: { $0 !== masks[0] }) {
              overlay.add(keyframes("contents", masks, discrete: true), forKey: "light")
            }
          } else if let overlay = layers.shadow {
            overlay.removeFromSuperlayer()
            layers.shadow = nil
          }
        }
      }
    }
  }

  /// Discrete keyframes for a loop of evenly spaced samples, each value shown from half a step
  /// before its sample time to half a step after (not from its sample time to the next one)
  private static func discreteLoop(_ keyPath: String, _ values: [Any]) -> CAKeyframeAnimation {
    let n = Double(values.count)
    let animation = CAKeyframeAnimation(keyPath: keyPath)
    animation.values = values + [values[0]]
    animation.keyTimes = [0] + (0..<values.count).map { NSNumber(value: (Double($0) + 0.5) / n) } + [1]
    animation.calculationMode = .discrete
    return animation
  }

  private func makeOverlay(in base: CALayer, below sibling: CALayer?) -> CALayer {
    let overlay = CALayer()
    overlay.actions = Self.noActions
    overlay.frame = base.bounds
    overlay.allowsEdgeAntialiasing = true
    overlay.edgeAntialiasingMask = base.edgeAntialiasingMask
    if let sibling {
      base.insertSublayer(overlay, below: sibling)
    } else {
      base.addSublayer(overlay)
    }
    return overlay
  }

  // MARK: Camera

  private func cameraWorld() -> simd_float4x4 {
    SkinPose.translation(camera.target)
      * SkinPose.rotationY(azimuth)
      * SkinPose.rotationX(-elevation)
      * SkinPose.translation(SIMD3(0, 0, distance))
  }

  private func updateProjection() {
    let size = bounds.size
    guard size.width > 0, size.height > 0 else { return }
    focal = Float(size.height) / 2 / tanf(camera.fieldOfView / 2)
    withoutActions {
      stageLayer.frame = CGRect(origin: .zero, size: size)
      var perspective = CATransform3DIdentity
      perspective.m34 = -1 / CGFloat(focal)
      stageLayer.sublayerTransform = perspective
      cameraLayer.position = CGPoint(x: size.width / 2, y: size.height / 2)
    }
    updateCamera()
  }

  private func updateCamera() {
    let view = SkinPose.translation(SIMD3(0, 0, focal)) * cameraWorld().inverse
    withoutActions { cameraLayer.transform = CATransform3D(view) }
    updateVisibility()
  }

  /// Hide faces whose front points away from the camera. Core Animation's own back-face culling
  /// (isDoubleSided = false) does not see rotations inherited from the bone layers, so a face
  /// turned away could otherwise be depth-sorted in front of the faces that hide it.
  /// During loops the hidden flag is switched by discrete keyframes on the render server.
  private func updateVisibility() {
    guard let baker, !visibilityPlans.isEmpty, faceLayers.count == baker.model.faces.count,
          visibility.count == faceLayers.count else { return }
    let eye = self.eye
    withoutActions {
      for plan in visibilityPlans {
        let count = plan.poses.count
        let loops = plan.duration > 0 && count > 1
        for index in plan.faces {
          let face = baker.model.faces[index]
          var pattern: [Bool]?
          if debugCulling, !face.doubleSided {
            let facing = plan.poses.map { baker.facing(face, pose: $0, eye: eye) > 0 }
            // Shown if it faces the eye at this sample or a neighbouring one: never opens a gap
            pattern = (0..<count).map { k in
              facing[k] || (loops && (facing[(k + 1) % count] || facing[(k + count - 1) % count]))
            }
          }
          guard visibility[index] != pattern else { continue }
          visibility[index] = pattern
          let layer = faceLayers[index].base
          layer.removeAnimation(forKey: "cull")
          if let pattern, loops, pattern.contains(!pattern[0]) {
            layer.isHidden = false
            let animation = Self.discreteLoop("hidden", pattern.map { NSNumber(value: !$0) })
            animation.duration = plan.duration
            animation.repeatCount = .infinity
            animation.beginTime = plan.beginTime
            animation.isRemovedOnCompletion = false
            layer.add(animation, forKey: "cull")
          } else {
            layer.isHidden = !(pattern?[0] ?? true)
          }
        }
      }
    }
  }

  // MARK: Interaction (orbit like SCNView's turntable camera control)

  override func mouseDown(with event: NSEvent) {
    inertiaTimer?.invalidate()
    inertiaTimer = nil
    velocity = .zero
    lastDragPoint = event.locationInWindow
    lastDragTime = event.timestamp
  }

  override func mouseDragged(with event: NSEvent) {
    guard let last = lastDragPoint else { return }
    let p = event.locationInWindow
    let delta = SIMD2(Float(p.x - last.x), Float(p.y - last.y))
    let dt = Float(max(0.001, event.timestamp - lastDragTime))
    lastDragPoint = p
    lastDragTime = event.timestamp
    velocity = velocity * 0.5 + (delta / dt) * 0.5
    orbit(by: delta)
  }

  override func mouseUp(with event: NSEvent) {
    lastDragPoint = nil
    // Flick: keep turning and slow down
    if event.timestamp - lastDragTime < 0.08, simd_length(velocity) > 60 {
      var previous = CACurrentMediaTime()
      inertiaTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
        guard let self else { timer.invalidate(); return }
        let now = CACurrentMediaTime()
        let dt = Float(now - previous)
        previous = now
        self.velocity *= expf(-6 * dt)
        self.orbit(by: self.velocity * dt)
        if simd_length(self.velocity) < 10 {
          timer.invalidate()
          self.inertiaTimer = nil
          self.scheduleRelight()
        }
      }
    } else {
      scheduleRelight()
    }
  }

  private func orbit(by delta: SIMD2<Float>) {
    azimuth -= delta.x * orbitSensitivity
    elevation = max(-1.55, min(1.55, elevation - delta.y * orbitSensitivity))
    updateCamera()
  }

  /// Specular highlights depend on the eye; refresh them once the camera settles
  private func scheduleRelight() {
    relightWorkItem?.cancel()
    let item = DispatchWorkItem { [weak self] in self?.rebake() }
    relightWorkItem = item
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: item)
  }

  // Two-finger trackpad gestures (and the scroll wheel) are ignored, as with the SCNView
  override func scrollWheel(with event: NSEvent) {}
  override func magnify(with event: NSEvent) {}
  override func rotate(with event: NSEvent) {}
  override func smartMagnify(with event: NSEvent) {}

  // MARK: Helpers

  private func withoutActions(_ body: () -> Void) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    body()
    CATransaction.commit()
  }
}

extension CATransform3D {
  /// Column-vector simd matrix → Core Animation (row-vector) transform
  init(_ m: simd_float4x4) {
    self.init(
      m11: CGFloat(m.columns.0.x), m12: CGFloat(m.columns.0.y), m13: CGFloat(m.columns.0.z), m14: CGFloat(m.columns.0.w),
      m21: CGFloat(m.columns.1.x), m22: CGFloat(m.columns.1.y), m23: CGFloat(m.columns.1.z), m24: CGFloat(m.columns.1.w),
      m31: CGFloat(m.columns.2.x), m32: CGFloat(m.columns.2.y), m33: CGFloat(m.columns.2.z), m34: CGFloat(m.columns.2.w),
      m41: CGFloat(m.columns.3.x), m42: CGFloat(m.columns.3.y), m43: CGFloat(m.columns.3.z), m44: CGFloat(m.columns.3.w)
    )
  }
}
