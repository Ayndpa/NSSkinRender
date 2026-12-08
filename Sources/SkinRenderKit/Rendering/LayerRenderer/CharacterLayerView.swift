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
  /// Character spin (rotation animation)
  private let spinLayer = CATransformLayer()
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
  private var walkBegin: CFTimeInterval = 0
  private var capeBegin: CFTimeInterval = 0
  private var spinBegin: CFTimeInterval = 0
  /// Character yaw while it is not spinning
  private var restingYaw: Float = 0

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
  /// Keep baking lighting windows without a window (offscreen tests)
  var debugBakeOffscreen = false {
    didSet {
      guard debugBakeOffscreen, windowsPaused else { return }
      let faces = windowFaces
      stopWindows()
      startWindows(faces: faces)
    }
  }
  var debugCulledCount: Int { visibility.filter { $0?.contains(false) ?? false }.count }
  var debugWalkBegin: CFTimeInterval { walkBegin }
  var debugCapeBegin: CFTimeInterval { capeBegin }
  var debugSpinBegin: CFTimeInterval { spinBegin }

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

  // MARK: Rolling windows

  /// Faces whose lighting is baked in short windows of real time: limbs (walking) and cape
  /// (swaying) while the character also spins. Two periodic motions with unrelated periods
  /// never repeat, so no loop can hold their lighting; instead each window covers the next
  /// stretch of time exactly, is baked one window ahead and handed to the render server.
  private var windowFaces: [Int] = []
  private var windowTimer: Timer?
  private var windowOrigin: CFTimeInterval = 0
  /// Highest window index baked (or being baked)
  private var windowBaked = -1
  private var windowGeneration = 0
  private var windowsPaused = false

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
    rootLayer.addSublayer(spinLayer)
    for layer in [hostLayer, stageLayer, cameraLayer, rootLayer, spinLayer] as [CALayer] {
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
    rebake()
  }

  /// Switch animations on/off, keeping running loops in phase
  func update(state newState: SkinAnimationState) {
    guard newState != state else { return }
    applyStateChange(from: state, to: newState, now: CACurrentMediaTime(), animated: true)
    state = newState
    rebake()
  }

  func clear() {
    stopWindows()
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
      spinLayer.removeAllAnimations()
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
        layer.transform = CATransform3D(SkinPose.local(bone, rig: model.rig, state: SkinAnimationState(), walkTime: nil, capeTime: nil))
        spinLayer.addSublayer(layer)
        boneLayers[bone] = layer
      }

      // Grow each face a hair so neighbors overlap instead of leaving antialiased seams
      let scale = max(0.0001, simd_length(SIMD3(model.rig.rootPlacement.columns.0.x,
                                                 model.rig.rootPlacement.columns.0.y,
                                                 model.rig.rootPlacement.columns.0.z)))
      let grow: Float = 0.02 / scale

      for face in model.faces {
        let layer = CALayer()
        layer.actions = Self.noActions
        layer.bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        layer.position = .zero
        layer.allowsEdgeAntialiasing = true
        layer.edgeAntialiasingMask = [.layerLeftEdge, .layerRightEdge, .layerBottomEdge, .layerTopEdge]
        layer.magnificationFilter = .nearest
        layer.minificationFilter = .nearest

        let lu = simd_length(face.u), lv = simd_length(face.v)
        let u = face.u * ((lu + 2 * grow) / max(lu, 0.0001))
        let v = face.v * ((lv + 2 * grow) / max(lv, 0.0001))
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
    if new.walking && !old.walking { walkBegin = now }
    if new.capeSway && !old.capeSway { capeBegin = now }

    // Keep the current spin angle when rotation stops, starts or changes speed
    let currentYaw = yaw(at: now, state: old)
    if new.rotationDuration > 0 {
      if new.rotationDuration != old.rotationDuration || old.rotationDuration <= 0 {
        spinBegin = now - Double(currentYaw / (2 * .pi)) * new.rotationDuration
      }
    } else {
      restingYaw = currentYaw
    }

    guard let model else { return }
    withoutActions {
      // Spin
      spinLayer.removeAnimation(forKey: "spin")
      if new.rotationDuration > 0 {
        let spin = CABasicAnimation(keyPath: "transform.rotation.y")
        spin.fromValue = 0
        spin.toValue = 2 * Double.pi
        spin.duration = new.rotationDuration
        spin.repeatCount = .infinity
        spin.beginTime = spinBegin
        spin.isRemovedOnCompletion = false
        spinLayer.add(spin, forKey: "spin")
      } else {
        spinLayer.transform = CATransform3DMakeRotation(CGFloat(restingYaw), 0, 1, 0)
      }

      // Bones
      for (bone, layer) in boneLayers {
        let isLimb = bone != .body && bone != .cape
        let loops = isLimb ? new.walking : new.capeSway
        let previous = layer.presentation()?.transform
        layer.removeAnimation(forKey: "pose")
        let rest = SkinPose.local(bone, rig: model.rig, state: SkinAnimationState(), walkTime: nil, capeTime: nil)
        layer.transform = CATransform3D(rest)
        if loops {
          let duration = isLimb ? SkinPose.walkCycle : SkinPose.capeCycle
          let count = isLimb ? 32 : 70
          let values: [NSValue] = (0...count).map { k in
            let t = duration * Double(k) / Double(count)
            return NSValue(caTransform3D: CATransform3D(SkinPose.local(
              bone, rig: model.rig, state: new, walkTime: isLimb ? t : nil, capeTime: isLimb ? nil : t
            )))
          }
          let animation = CAKeyframeAnimation(keyPath: "transform")
          animation.values = values
          animation.keyTimes = (0...count).map { NSNumber(value: Double($0) / Double(count)) }
          animation.duration = duration
          animation.repeatCount = .infinity
          animation.beginTime = isLimb ? walkBegin : capeBegin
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

  private func yaw(at time: CFTimeInterval, state: SkinAnimationState) -> Float {
    guard state.rotationDuration > 0 else { return restingYaw }
    let turns = (time - spinBegin) / state.rotationDuration
    return Float((turns - floor(turns)) * 2 * Double.pi)
  }

  // MARK: Lighting

  /// Sample plans for the current animation state
  private func plans(excluding moving: Set<Int>) -> [SkinBakePlan] {
    guard let model, let baker else { return [] }
    var bodyFaces: [Int] = [], capeFaces: [Int] = []
    for (i, face) in model.faces.enumerated() where !moving.contains(i) {
      if face.bone == .cape { capeFaces.append(i) } else { bodyFaces.append(i) }
    }
    let s = state

    func plan(faces: [Int], cape: Bool) -> SkinBakePlan {
      if s.rotationDuration > 0 {
        // Lighting follows the spin (moving limbs / cape are baked in rolling windows)
        let count = 72
        let poses = (0..<count).map { k in
          baker.sample(state: s, yaw: 2 * .pi * Float(k) / Float(count), walkTime: nil, capeTime: nil)
        }
        return SkinBakePlan(duration: s.rotationDuration, beginTime: spinBegin, poses: poses, faces: faces,
                            signature: "spin\(count)")
      }
      if cape ? s.capeSway : s.walking {
        let duration = cape ? SkinPose.capeCycle : SkinPose.walkCycle
        let count = cape ? 28 : 16
        let poses = (0..<count).map { k in
          let t = duration * Double(k) / Double(count)
          return baker.sample(state: s, yaw: restingYaw, walkTime: cape ? nil : t, capeTime: cape ? t : nil)
        }
        return SkinBakePlan(duration: duration, beginTime: cape ? capeBegin : walkBegin, poses: poses, faces: faces,
                            signature: "\(cape ? "cape" : "walk")\(count)-\(s.walking)-\(restingYaw)")
      }
      let pose = baker.sample(state: s, yaw: restingYaw, walkTime: nil, capeTime: nil)
      return SkinBakePlan(duration: 0, beginTime: 0, poses: [pose], faces: faces, signature: "rest-\(restingYaw)")
    }

    var result: [SkinBakePlan] = []
    if !bodyFaces.isEmpty { result.append(plan(faces: bodyFaces, cape: false)) }
    if !capeFaces.isEmpty { result.append(plan(faces: capeFaces, cape: true)) }
    return result
  }

  /// Faces that move relative to the spinning body: their lighting needs rolling windows
  private func movingFaces() -> [Int] {
    guard let model, state.rotationDuration > 0 else { return [] }
    return model.faces.indices.filter { i in
      let bone = model.faces[i].bone
      return bone == .cape ? state.capeSway : (state.walking && bone != .body && bone != .head)
    }
  }

  private var eye: SIMD3<Float> {
    let m = cameraWorld()
    return SIMD3(m.columns.3.x, m.columns.3.y, m.columns.3.z)
  }

  /// Recompute lighting (and shadows when the poses changed)
  private func rebake() {
    guard let baker else { return }
    baker.tilt = SkinPose.rotation(euler: characterTilt)
    bakeGeneration += 1
    let generation = bakeGeneration
    stopWindows()
    let moving = movingFaces()
    let plans = plans(excluding: Set(moving))
    visibilityPlans = plans
    updateVisibility()
    startWindows(faces: moving)
    let eye = self.eye
    let cache = occlusionCache
    let shadows = shadowsEnabled && baker.shadowStrength > 0

    // Immediate result without new shadows, so the character never shows up unlit
    let needsShadowWork = shadows && plans.contains { cache[$0.signature] == nil }
    if needsShadowWork {
      apply(plans: plans, appearances: plans.enumerated().map { i, plan in
        SkinLayerBake.appearances(plan: plan, planIndex: i, baker: baker, occlusion: cache[plan.signature], eye: eye)
      })
    }

    let work = { [weak self] in
      var occlusions: [String: SkinOcclusion] = [:]
      let appearances = plans.enumerated().map { i, plan -> [Int: SkinFaceAppearance] in
        var occlusion = cache[plan.signature]
        if occlusion == nil, shadows {
          occlusion = SkinLayerBake.occlusion(plan: plan, baker: baker)
          occlusions[plan.signature] = occlusion
        }
        return SkinLayerBake.appearances(plan: plan, planIndex: i, baker: baker, occlusion: occlusion, eye: eye)
      }
      DispatchQueue.main.async {
        guard let self, generation == self.bakeGeneration else { return }
        self.isBaking = false
        self.occlusionCache.merge(occlusions) { new, _ in new }
        self.apply(plans: plans, appearances: appearances)
      }
    }
    if needsShadowWork {
      isBaking = true
      bakeQueue.async(execute: work)
    } else {
      // Lighting only: cheap enough to do right away
      var appearances: [[Int: SkinFaceAppearance]] = []
      for (i, plan) in plans.enumerated() {
        appearances.append(SkinLayerBake.appearances(plan: plan, planIndex: i, baker: baker,
                                                     occlusion: shadows ? cache[plan.signature] : nil, eye: eye))
      }
      apply(plans: plans, appearances: appearances)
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

  // MARK: Rolling windows

  /// Window length and samples per window (longer windows: fewer wake-ups and commits)
  private var windowShape: (length: Double, samples: Int) {
    state.walking ? (2 * SkinPose.walkCycle, 24) : (2.0, 16)
  }

  private func startWindows(faces: [Int]) {
    guard !faces.isEmpty, baker != nil else { return }
    windowFaces = faces
    windowGeneration += 1
    // Their culling comes with each window
    withoutActions {
      for index in faces where index < faceLayers.count {
        faceLayers[index].base.removeAnimation(forKey: "cull")
        faceLayers[index].base.removeAnimation(forKey: "light")
        faceLayers[index].shadow?.removeAnimation(forKey: "light")
        faceLayers[index].base.isHidden = false
        if index < visibility.count { visibility[index] = nil }
      }
    }
    windowOrigin = CACurrentMediaTime()
    windowsPaused = false
    // Window 0 right away without shadows so the faces are lit at once; then the real ones
    bakeWindow(0, shadows: false, synchronous: true)
    windowBaked = -1
    scheduleWindows()
    let timer = Timer(timeInterval: windowShape.length / 2, repeats: true) { [weak self] _ in self?.scheduleWindows() }
    RunLoop.main.add(timer, forMode: .common)
    windowTimer = timer
  }

  private func stopWindows() {
    windowTimer?.invalidate()
    windowTimer = nil
    windowGeneration += 1
    windowsPaused = false
    withoutActions {
      for index in windowFaces where index < faceLayers.count {
        for key in ["w0", "w1", "c0", "c1"] {
          faceLayers[index].base.removeAnimation(forKey: key)
          faceLayers[index].shadow?.removeAnimation(forKey: key)
        }
      }
    }
    windowFaces = []
  }

  /// Keep the current window and the next one baked
  private func scheduleWindows() {
    guard !windowFaces.isEmpty else { return }
    // Nobody is looking: stop waking up until the view is back on screen
    guard window != nil || debugBakeOffscreen else {
      windowTimer?.invalidate()
      windowTimer = nil
      windowsPaused = true
      return
    }
    let current = Int(floor((CACurrentMediaTime() - windowOrigin) / windowShape.length))
    var index = max(windowBaked + 1, current)
    while index <= current + 1 {
      bakeWindow(index, shadows: shadowsEnabled, synchronous: false)
      windowBaked = index
      index += 1
    }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil, windowsPaused {
      let faces = windowFaces
      stopWindows()
      startWindows(faces: faces)
    }
  }

  private func bakeWindow(_ index: Int, shadows: Bool, synchronous: Bool) {
    guard let baker else { return }
    let (length, samples) = windowShape
    let start = windowOrigin + Double(index) * length
    let s = state
    let poses = (0...samples).map { k -> SkinPoseSample in
      let t = start + length * Double(k) / Double(samples)
      return baker.sample(state: s, yaw: yaw(at: t, state: s),
                          walkTime: s.walking ? t - walkBegin : nil,
                          capeTime: s.capeSway ? t - capeBegin : nil)
    }
    var plan = SkinBakePlan(duration: length, beginTime: start, poses: poses, faces: windowFaces,
                            signature: "window\(index)")
    // These faces are in motion: coarser shadows (one mask pixel per texel, cast at every other
    // sample) keep the rolling bake cheap (about 3% of one core while spinning and walking)
    plan.maskScale = 1
    plan.occlusionStride = 2
    let eye = self.eye
    let generation = windowGeneration
    let culling = debugCulling
    let shadows = shadows && baker.shadowStrength > 0

    let work = { () -> (looks: [Int: SkinFaceAppearance], shown: [Int: [Bool]]) in
      let occlusion = shadows ? SkinLayerBake.occlusion(plan: plan, baker: baker) : nil
      let looks = SkinLayerBake.appearances(plan: plan, planIndex: 0, baker: baker, occlusion: occlusion, eye: eye)
      var shown: [Int: [Bool]] = [:]
      if culling {
        for index in plan.faces where !baker.model.faces[index].doubleSided {
          let face = baker.model.faces[index]
          let facing = plan.poses.map { baker.facing(face, pose: $0, eye: eye) > 0 }
          let n = facing.count
          shown[index] = (0..<n).map { k in facing[k] || (k > 0 && facing[k - 1]) || (k + 1 < n && facing[k + 1]) }
        }
      }
      return (looks, shown)
    }
    if synchronous {
      let result = work()
      applyWindow(index, plan: plan, looks: result.looks, shown: result.shown)
    } else {
      bakeQueue.async { [weak self] in
        let result = work()
        DispatchQueue.main.async {
          guard let self, generation == self.windowGeneration else { return }
          self.applyWindow(index, plan: plan, looks: result.looks, shown: result.shown)
        }
      }
    }
  }

  private static let clearImage: CGImage = {
    var pixel = [UInt8](repeating: 0, count: 4)
    return SkinLayerBake.makeImage(&pixel, 1, 1)
  }()

  /// Hand one window to the render server. Windows alternate between two animation keys: the
  /// next one waits for its begin time while the current one plays, then takes over.
  private func applyWindow(_ index: Int, plan: SkinBakePlan, looks: [Int: SkinFaceAppearance], shown: [Int: [Bool]]) {
    let key = "w\(index % 2)", cullKey = "c\(index % 2)"
    func keyframes(_ keyPath: String, _ values: [Any], discrete: Bool = false) -> CAKeyframeAnimation {
      let n = Double(values.count - 1)
      let animation = CAKeyframeAnimation(keyPath: keyPath)
      animation.values = values
      if discrete {
        // Each value shown from half a step before its sample time to half a step after
        animation.keyTimes = [0] + (0..<(values.count - 1)).map { NSNumber(value: (Double($0) + 0.5) / n) } + [1]
        animation.calculationMode = .discrete
      } else {
        animation.keyTimes = (0..<values.count).map { NSNumber(value: Double($0) / n) }
        animation.calculationMode = .linear
      }
      animation.beginTime = plan.beginTime
      animation.duration = plan.duration
      // Hold the last value until the next window starts (never fill backwards: a window
      // waiting for its turn must not cover the one playing)
      animation.fillMode = .forwards
      animation.isRemovedOnCompletion = false
      return animation
    }
    let count = plan.poses.count
    withoutActions {
      for (face, look) in looks where face < faceLayers.count {
        let layers = faceLayers[face]
        let base = layers.base
        base.removeAnimation(forKey: key)
        switch look.base {
        case .color(let color):
          base.contents = nil
          base.backgroundColor = color
          base.add(keyframes("backgroundColor", [color, color]), forKey: key)
        case .colors(let colors):
          base.contents = nil
          if base.backgroundColor == nil { base.backgroundColor = colors[0] }
          base.add(keyframes("backgroundColor", colors), forKey: key)
        case .image(let image):
          base.backgroundColor = nil
          if base.contents == nil { base.contents = image }
          base.add(keyframes("contents", [image, image]), forKey: key)
        case .images(let images):
          base.backgroundColor = nil
          if base.contents == nil { base.contents = images[0] }
          base.add(keyframes("contents", images), forKey: key)
        }

        let masks: [CGImage]? = look.shadow ?? (layers.shadow != nil ? Array(repeating: Self.clearImage, count: count) : nil)
        if let masks {
          let overlay = layers.shadow ?? makeOverlay(in: base, below: nil)
          layers.shadow = overlay
          overlay.backgroundColor = nil
          overlay.magnificationFilter = .linear
          overlay.minificationFilter = .linear
          overlay.removeAnimation(forKey: key)
          overlay.add(keyframes("contents", masks, discrete: true), forKey: key)
        }

        base.removeAnimation(forKey: cullKey)
        if let pattern = shown[face], pattern.contains(false) {
          base.add(keyframes("hidden", pattern.map { NSNumber(value: !$0) }, discrete: true), forKey: cullKey)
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
    withoutActions {
      cameraLayer.transform = CATransform3D(view)
      // Window culling was worked out for the old camera: show those faces until the next window
      for index in windowFaces where index < faceLayers.count {
        faceLayers[index].base.removeAnimation(forKey: "c0")
        faceLayers[index].base.removeAnimation(forKey: "c1")
      }
    }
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
    let s = state
    withoutActions {
      for plan in visibilityPlans {
        let count = plan.poses.count
        let loops = plan.duration > 0 && count > 1
        for index in plan.faces {
          let face = baker.model.faces[index]
          // While spinning, the plan holds limbs / cape at rest: their facing is not known
          let moving = face.bone == .cape ? s.capeSway : (face.bone != .body && s.walking)
          var pattern: [Bool]?
          if debugCulling, !face.doubleSided, !(s.rotationDuration > 0 && moving) {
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
