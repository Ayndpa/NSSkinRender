//
//  TextureProcessor.swift
//  SkinRenderKit
//
//  Utility for image processing operations used in texture mapping
//

import AppKit

/// Texture processing utilities for cropping, rotating, and flipping images
public enum TextureProcessor {

  /// Errors that can occur during texture processing
  public enum Error: Swift.Error, CustomStringConvertible {
    /// Failed to convert NSImage to CGImage
    case cgImageConversionFailed
    /// The crop rectangle is outside the image bounds
    case cropRectOutOfBounds(rect: CGRect, imageBounds: CGRect)
    /// The crop rectangle does not intersect with the image
    case cropRectEmpty(rect: CGRect)
    /// CGImage cropping operation failed
    case croppingFailed(rect: CGRect)
    /// Failed to acquire graphics context for transformation
    case graphicsContextUnavailable
    /// Image has invalid or zero dimensions
    case invalidImageSize(width: CGFloat, height: CGFloat)

    public var description: String {
      switch self {
      case .cgImageConversionFailed:
        return "Failed to convert NSImage to CGImage"
      case .cropRectOutOfBounds(let rect, let imageBounds):
        return "Crop rect \(rect) is outside image bounds \(imageBounds)"
      case .cropRectEmpty(let rect):
        return "Crop rect \(rect) does not intersect with image"
      case .croppingFailed(let rect):
        return "CGImage cropping failed for rect \(rect)"
      case .graphicsContextUnavailable:
        return "Failed to acquire graphics context for image transformation"
      case .invalidImageSize(let width, let height):
        return "Invalid image size: \(width)x\(height)"
      }
    }
  }

  /// Bottom face flip mode options
  public enum FlipMode {
    case none
    case horizontal
    case vertical
    case both
  }

  /// Crop an image to the specified rectangle
  /// - Parameters:
  ///   - image: Source image to crop
  ///   - rect: Rectangle defining the crop area in pixel coordinates
  /// - Returns: Result containing cropped image or error
  public static func crop(_ image: NSImage, rect: CGRect) -> Result<NSImage, Error> {
    guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
      return .failure(.cgImageConversionFailed)
    }

    let imageWidth = CGFloat(cgImage.width)
    let imageHeight = CGFloat(cgImage.height)
    let imageBounds = CGRect(x: 0, y: 0, width: imageWidth, height: imageHeight)

    // Validate crop rect is within image bounds
    if !imageBounds.contains(rect) {
      let intersection = rect.intersection(imageBounds)
      if intersection.isEmpty {
        return .failure(.cropRectEmpty(rect: rect))
      }
      return .failure(.cropRectOutOfBounds(rect: rect, imageBounds: imageBounds))
    }

    guard let croppedCGImage = cgImage.cropping(to: rect) else {
      return .failure(.croppingFailed(rect: rect))
    }

    return .success(NSImage(
      cgImage: croppedCGImage,
      size: NSSize(width: rect.width, height: rect.height)
    ))
  }

  /// Rotate an image by the specified degrees
  /// - Parameters:
  ///   - image: Source image to rotate
  ///   - degrees: Rotation angle in degrees
  /// - Returns: Result containing rotated image or error
  public static func rotate(_ image: NSImage, degrees: CGFloat) -> Result<NSImage, Error> {
    let radians = degrees * .pi / 180.0
    return transformed(image) { context, width, height in
      context.translateBy(x: width / 2, y: height / 2)
      context.rotate(by: radians)
      context.translateBy(x: -width / 2, y: -height / 2)
    }
  }

  /// Flip an image horizontally
  /// - Parameter image: Source image to flip
  /// - Returns: Result containing horizontally flipped image or error
  public static func flipHorizontally(_ image: NSImage) -> Result<NSImage, Error> {
    transformed(image) { context, width, _ in
      context.translateBy(x: width, y: 0)
      context.scaleBy(x: -1, y: 1)
    }
  }

  /// Flip an image vertically
  /// - Parameter image: Source image to flip
  /// - Returns: Result containing vertically flipped image or error
  public static func flipVertically(_ image: NSImage) -> Result<NSImage, Error> {
    transformed(image) { context, _, height in
      context.translateBy(x: 0, y: height)
      context.scaleBy(x: 1, y: -1)
    }
  }

  /// Redraw an image through an affine transform into a bitmap of exactly the source's
  /// pixel size.
  ///
  /// Uses a plain `CGContext` instead of `NSImage.lockFocus()`: lockFocus allocates a
  /// backing store at the screen's scale (2x/4x pixels on Retina) plus cached
  /// representations, which wastes memory and blurs the pixel-art texture.
  private static func transformed(
    _ image: NSImage,
    apply: (CGContext, CGFloat, CGFloat) -> Void
  ) -> Result<NSImage, Error> {
    let size = image.size
    guard size.width > 0 && size.height > 0 else {
      return .failure(.invalidImageSize(width: size.width, height: size.height))
    }
    guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
      return .failure(.cgImageConversionFailed)
    }

    let width = cgImage.width
    let height = cgImage.height
    guard let context = CGContext(
      data: nil,
      width: width,
      height: height,
      bitsPerComponent: 8,
      bytesPerRow: width * 4,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
      return .failure(.graphicsContextUnavailable)
    }

    context.interpolationQuality = .none
    context.setShouldAntialias(false)
    apply(context, CGFloat(width), CGFloat(height))
    context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

    guard let result = context.makeImage() else {
      return .failure(.graphicsContextUnavailable)
    }
    return .success(NSImage(cgImage: result, size: size))
  }

  /// Check if an image contains transparent pixels
  /// - Parameter image: Image to check
  /// - Returns: True if the image has an alpha channel with transparency
  public static func hasTransparentPixels(_ image: NSImage) -> Bool {
    guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
      return false
    }

    let alphaInfo = cgImage.alphaInfo
    return alphaInfo != .none
      && alphaInfo != .noneSkipFirst
      && alphaInfo != .noneSkipLast
  }
  
  /// Apply flip and rotation transforms for bottom face processing
  /// - Parameters:
  ///   - image: Source image
  ///   - flipMode: Flip mode to apply
  ///   - rotate180: Whether to rotate 180 degrees after flipping
  /// - Returns: Result containing transformed image or error
  public static func applyBottomFaceTransform(
    _ image: NSImage,
    flipMode: FlipMode,
    rotate180: Bool
  ) -> Result<NSImage, Error> {
    let flippedResult: Result<NSImage, Error> = {
      switch flipMode {
      case .none:
        return .success(image)
      case .horizontal:
        return flipHorizontally(image)
      case .vertical:
        return flipVertically(image)
      case .both:
        return flipHorizontally(image).flatMap { flipVertically($0) }
      }
    }()

    guard case .success(let flipped) = flippedResult else {
      return flippedResult
    }

    return rotate180 ? rotate(flipped, degrees: 180) : .success(flipped)
  }
}
