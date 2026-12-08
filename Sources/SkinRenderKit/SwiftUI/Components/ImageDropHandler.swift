//
//  ImageDropHandler.swift
//  SkinRenderKit
//
//  Handler for drag-and-drop image loading and validation
//

import AppKit
import UniformTypeIdentifiers

/// Handler for loading and validating dropped images
public enum ImageDropHandler {

  /// Result of image validation
  public enum ValidationResult {
    case valid(NSImage)
    case invalidDimensions(width: Int, height: Int, expected: String)
    case loadFailed(String)
  }

  /// Load an NSImage from a dropped item: an image object, a file URL or image data.
  /// `completion` may run on any thread.
  public static func loadImage(
    from provider: NSItemProvider,
    completion: @escaping (NSImage?) -> Void
  ) {
    if provider.canLoadObject(ofClass: NSImage.self) {
      provider.loadObject(ofClass: NSImage.self) { object, _ in
        completion(object as? NSImage)
      }
    } else if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
      provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
        let url = (item as? URL) ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
        guard let url, url.isFileURL else { return completion(nil) }
        completion(NSImage(contentsOf: url))
      }
    } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
      provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
        completion(data.flatMap(NSImage.init(data:)))
      }
    } else {
      completion(nil)
    }
  }

  /// Validate an image as a Minecraft skin
  /// - Parameter image: The image to validate
  /// - Returns: Validation result
  public static func validateSkin(_ image: NSImage) -> ValidationResult {
    guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
      return .loadFailed("Cannot read image data")
    }

    let width = cgImage.width
    let height = cgImage.height

    // 64x64 (or exact square multiples) or legacy 64x32 in exact 2:1 multiples
    if width == height && width % 64 == 0 {
      return .valid(image)  // e.g., 64x64, 128x128
    }
    if width % 64 == 0 && height * 2 == width {
      return .valid(image)  // e.g., 64x32, 128x64 (legacy style)
    }

    return .invalidDimensions(width: width, height: height, expected: "64x64 or 64x32")
  }

  /// Validate an image as a Minecraft cape
  /// - Parameter image: The image to validate
  /// - Returns: Validation result
  public static func validateCape(_ image: NSImage) -> ValidationResult {
    guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
      return .loadFailed("Cannot read image data")
    }

    let width = cgImage.width
    let height = cgImage.height

    // Standard 64x32 or any exact 2:1 multiple (e.g., 128x64, 256x128)
    if width == 2 * height && width % 64 == 0 {
      return .valid(image)
    }

    return .invalidDimensions(width: width, height: height, expected: "64x32 (2:1 ratio)")
  }
}
