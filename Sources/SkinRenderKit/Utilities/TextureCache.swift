//
//  TextureCache.swift
//  SkinRenderKit
//
//  Cache for texture cropping operations to avoid redundant processing
//

import AppKit

/// Cache key for texture cropping operations: the source image's pixels and the crop region.
/// Keying by size alone made every 64×32 image (all capes, legacy skins) share entries, so a
/// new cape kept showing the previous one.
private struct CropCacheKey: Hashable {
  let content: UInt64
  let rect: CGRect
}

/// Cache entry containing cropped image and transparency info
private struct CropCacheEntry {
  let croppedImage: NSImage
  let hasTransparency: Bool
}

/// Cache manager for texture operations
/// Texture operation cache manager, used to avoid redundant cropping and transparency detection operations
public final class TextureCache {
  
  /// Crop result cache: key is (image, rect), value is cropped image
  private var cropCache: [CropCacheKey: CropCacheEntry] = [:]
  
  /// Maximum cache entries (prevents unbounded memory growth)
  private let maxCacheSize: Int
  
  public init(maxCacheSize: Int = 100) {
    self.maxCacheSize = maxCacheSize
  }
  
  /// Get or perform crop operation (with caching)
  /// - Parameters:
  ///   - image: Source image
  ///   - rect: Crop region
  ///   - cropFunction: Actual crop function
  /// - Returns: Crop result and transparency info
  internal func getOrCrop(
    image: NSImage,
    rect: CGRect,
    cropFunction: (NSImage, CGRect) -> Result<NSImage, TextureProcessor.Error>
  ) -> Result<(NSImage, Bool), TextureProcessor.Error> {
    guard let content = SceneKitCharacterViewController.fingerprint(of: image) else {
      // Unreadable bitmap: crop without caching
      return cropFunction(image, rect).map { ($0, TextureProcessor.hasTransparentPixels($0)) }
    }
    let key = CropCacheKey(content: content, rect: rect)
    
    // Check cache
    if let cached = cropCache[key] {
      return .success((cached.croppedImage, cached.hasTransparency))
    }
    
    // Perform crop
    let cropResult = cropFunction(image, rect)
    
    guard case .success(let croppedImage) = cropResult else {
      return cropResult.map { ($0, false) }
    }
    
    // Detect transparency (detect during cropping to avoid redundant detection later)
    let hasTransparency = TextureProcessor.hasTransparentPixels(croppedImage)
    
    // Cache result
    let entry = CropCacheEntry(croppedImage: croppedImage, hasTransparency: hasTransparency)
    
    // If cache is full, remove the oldest entry (simple FIFO strategy)
    if cropCache.count >= maxCacheSize {
      let oldestKey = cropCache.keys.first!
      cropCache.removeValue(forKey: oldestKey)
    }
    
    cropCache[key] = entry
    
    return .success((croppedImage, hasTransparency))
  }
  
  /// Clear all caches
  public func clear() {
    cropCache.removeAll()
  }
  
}
