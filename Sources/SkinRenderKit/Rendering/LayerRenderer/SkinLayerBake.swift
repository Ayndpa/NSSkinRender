//
//  SkinLayerBake.swift
//  SkinRenderKit
//
//  Turns per-sample lighting and shadow results into what the layers show: a lit color or
//  image per face and sample, plus shadow masks. Core Animation then interpolates those
//  values between samples on its own (colors blend, images cross-fade).
//

import AppKit
import simd

/// A set of faces whose lighting is sampled over one animation loop
struct SkinBakePlan {
  /// Loop length in seconds; 0 = a single static sample
  var duration: Double
  /// Media time at which sample 0 is shown
  var beginTime: CFTimeInterval
  var poses: [SkinPoseSample]
  var faces: [Int]
  /// Identifies the poses, for reusing shadow results
  var signature: String
  /// Shadow mask pixels per texel
  var maskScale = SkinLightingBaker.maskScale
  /// Cast shadows at every `occlusionStride`-th sample only; the others reuse the nearest one
  var occlusionStride = 1
}

/// What one face layer shows
struct SkinFaceAppearance {
  enum Base {
    case color(CGColor)
    /// Translucent faces animate their color directly (overlays would darken what is behind)
    case colors([CGColor])
    case image(CGImage)
    /// Textured faces under changing light: one exactly lit image per sample, cross-faded
    case images([CGImage])
  }
  var base: Base
  /// Shadow mask per sample (nil = never shadowed)
  var shadow: [CGImage]?
  var plan: Int
}

/// Occlusion of every face for every sample of a plan
typealias SkinOcclusion = [[Int: [Float]]]

enum SkinLayerBake {

  private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
  /// Gamma used to turn a linear darkening factor into an overlay opacity
  private static let displayGamma: Float = 2.2

  /// Shadow occlusion for every sample of a plan (expensive: ray casting)
  static func occlusion(plan: SkinBakePlan, baker: SkinLightingBaker) -> SkinOcclusion {
    let count = plan.poses.count
    let stride = max(1, plan.occlusionStride)
    let cast = Array(Swift.stride(from: 0, to: count, by: stride))
    var computed = [[Int: [Float]]](repeating: [:], count: cast.count)
    let lock = NSLock()
    DispatchQueue.concurrentPerform(iterations: cast.count) { i in
      let value = baker.occlusion(pose: plan.poses[cast[i]], faces: plan.faces, maskScale: plan.maskScale)
      lock.lock()
      computed[i] = value
      lock.unlock()
    }
    // Nearest cast sample (ties go to the earlier one)
    return (0..<count).map { k in computed[min(cast.count - 1, (k + stride / 2 - (stride % 2 == 0 ? 1 : 0)) / stride)] }
  }

  /// Appearance of every face of a plan
  static func appearances(
    plan: SkinBakePlan,
    planIndex: Int,
    baker: SkinLightingBaker,
    occlusion: SkinOcclusion?,
    eye: SIMD3<Float>
  ) -> [Int: SkinFaceAppearance] {
    let strength = baker.shadowStrength
    let samples = plan.poses.count
    var result: [Int: SkinFaceAppearance] = [:]

    for index in plan.faces {
      let face = baker.model.faces[index]
      let lights = plan.poses.map { baker.light(face: face, pose: $0, eye: eye) }
      let occ: [[Float]?] = (0..<samples).map { occlusion?[$0][index] }

      if let texture = face.texture {
        // Per-texel light where it changes across the face (SceneKit lights per pixel)
        var texelLights: ((Int) -> [SkinFaceLight])?
        if baker.variesAcrossFace(face) {
          texelLights = { k in
            let w = texture.width, h = texture.height
            var lights: [SkinFaceLight] = []
            lights.reserveCapacity(w * h)
            for y in 0..<h {
              for x in 0..<w {
                let fu = (Float(x) + 0.5) / Float(w), fv = 1 - (Float(y) + 0.5) / Float(h)
                lights.append(baker.light(face: face, pose: plan.poses[k], eye: eye,
                                          at: face.origin + face.u * fu + face.v * fv))
              }
            }
            return lights
          }
        }
        result[index] = textured(face: face, texture: texture, lights: lights, texelLights: texelLights,
                                 occlusion: occ, strength: strength, maskScale: plan.maskScale, plan: planIndex)
        continue
      }

      // Solid faces: exact lit color per sample
      let albedo = SIMD3(face.color.x, face.color.y, face.color.z)
      let colors: [SIMD3<Float>] = (0..<samples).map { k in
        let l = lights[k]
        let shadow = max(l.selfShadow, occ[k]?.first ?? 0)
        return SkinColor.linearToSrgb((albedo * l.irradiance + l.specular) * (1 - strength * shadow))
      }

      // The color itself is animated: exact at every sample, specular included
      let alpha = CGFloat(face.isTranslucentSolid ? face.color.w : 1)
      let cg = colors.map { CGColor(colorSpace: colorSpace, components: [CGFloat($0.x), CGFloat($0.y), CGFloat($0.z), alpha])! }
      let varies = cg.contains { $0 != cg[0] }
      result[index] = SkinFaceAppearance(base: varies ? .colors(cg) : .color(cg[0]), shadow: nil, plan: planIndex)
    }
    return result
  }

  private static func textured(
    face: SkinFace,
    texture: SkinFaceTexture,
    lights: [SkinFaceLight],
    texelLights: ((Int) -> [SkinFaceLight])?,
    occlusion: [[Float]?],
    strength: Float,
    maskScale: Int,
    plan: Int
  ) -> SkinFaceAppearance {
    let samples = lights.count
    let w = texture.width, h = texture.height

    // One image per distinct lighting; neighbours with the same light share an image
    func lit(_ k: Int) -> CGImage {
      let l = lights[k]
      let texels = texelLights?(k)
      var pixels = [UInt8](repeating: 0, count: w * h * 4)
      let own = 1 - strength * l.selfShadow
      for i in 0..<(w * h) {
        let a = texture.alpha[i]
        guard a > 0 else { continue }
        let t = texels?[i] ?? l
        let c = SkinColor.linearToSrgb((texture.albedo[i] * t.irradiance + t.specular) * own)
        pixels[i * 4] = UInt8(min(255, c.x * a * 255 + 0.5))
        pixels[i * 4 + 1] = UInt8(min(255, c.y * a * 255 + 0.5))
        pixels[i * 4 + 2] = UInt8(min(255, c.z * a * 255 + 0.5))
        pixels[i * 4 + 3] = UInt8(a * 255 + 0.5)
      }
      return makeImage(&pixels, w, h)
    }
    var images: [CGImage] = []
    var previous: (light: SkinFaceLight, image: CGImage)?
    for (k, l) in lights.enumerated() {
      if let previous, previous.light.isClose(to: l) {
        images.append(previous.image)
      } else {
        let image = lit(k)
        images.append(image)
        previous = (l, image)
      }
    }
    let base: SkinFaceAppearance.Base = images.contains { $0 !== images[0] } ? .images(images) : .image(images[0])

    // Shadow masks: extra darkening on top of the face's own self shadow
    var shadow: [CGImage]?
    if occlusion.contains(where: { $0 != nil }) {
      let s = maskScale
      let mw = w * s, mh = h * s
      var images: [CGImage] = []
      var previous: (values: [Float]?, own: Float, image: CGImage)?
      for k in 0..<samples {
        let selfShadow = lights[k].selfShadow
        if let previous, previous.values == occlusion[k], previous.own == selfShadow {
          images.append(previous.image)
          continue
        }
        var mask = [UInt8](repeating: 0, count: mw * mh * 4)
        if let values = occlusion[k] {
          let own = 1 - strength * selfShadow
          for y in 0..<mh {
            for x in 0..<mw {
              let occ = values[y * mw + x]
              guard occ > selfShadow else { continue }
              let factor = (1 - strength * occ) / own
              let darkness = 1 - powf(factor, 1 / displayGamma)
              let coverage = texture.alpha[(y / s) * w + x / s]
              mask[(y * mw + x) * 4 + 3] = UInt8(max(0, min(1, darkness * coverage)) * 255 + 0.5)
            }
          }
        }
        let image = makeImage(&mask, mw, mh)
        images.append(image)
        previous = (occlusion[k], selfShadow, image)
      }
      shadow = images
    }

    return SkinFaceAppearance(base: base, shadow: shadow, plan: plan)
  }

  static func makeImage(_ pixels: inout [UInt8], _ w: Int, _ h: Int) -> CGImage {
    let data = Data(pixels) as CFData
    return CGImage(
      width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
      space: colorSpace,
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
      provider: CGDataProvider(data: data)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent
    )!
  }
}

private extension SkinFaceLight {
  /// Same light to within what 8-bit output can show
  func isClose(to other: SkinFaceLight) -> Bool {
    let tolerance: Float = 0.002
    return simd_reduce_max(simd_abs(irradiance - other.irradiance)) < tolerance
      && simd_reduce_max(simd_abs(specular - other.specular)) < tolerance
      && abs(selfShadow - other.selfShadow) < tolerance
  }
}
