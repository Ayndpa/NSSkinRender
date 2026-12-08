//
//  SkinRenderView.swift
//  SkinRenderKit
//
//  Main SwiftUI View for rendering Minecraft character skins with drag-and-drop support
//

import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Main SwiftUI View for rendering Minecraft character skins
/// Provides a simple interface for displaying character models with drag-and-drop texture customization
public struct SkinRenderView: View {

  /// Skin passed in by the parent. Kept as plain properties (not @State initial values, which
  /// SwiftUI only reads once), so a new skin from the parent replaces the shown one.
  private let providedTexturePath: String?
  private let providedSkinImage: NSImage?

  /// Skin dropped onto the view when there is no binding to write it to. It overrides the
  /// provided skin until the parent passes a different one.
  @State private var texturePath: String?
  @State private var internalSkinImage: NSImage?
  
  // External binding for skin (optional)
  private var externalSkinImageBinding: Binding<NSImage?>?
  
  // External binding for skin path (optional)
  private var externalTexturePathBinding: Binding<String?>?
  
  // External binding for cape (required, cape only supports Binding)
  private var capeImageBinding: Binding<NSImage?>?

  // Computed property: current skin value
  private var currentSkinImage: NSImage? {
    externalSkinImageBinding?.wrappedValue ?? internalSkinImage ?? providedSkinImage
  }
  
  // Computed property: current texture path value
  private var currentTexturePath: String? {
    externalTexturePathBinding?.wrappedValue ?? texturePath ?? providedTexturePath
  }
  
  // Computed property: current cape value (Binding only)
  private var currentCapeImage: NSImage? {
    capeImageBinding?.wrappedValue
  }

  let playerModel: PlayerModel
  let backgroundColor: NSColor

  public let onSkinDropped: ((NSImage) -> Void)?
  public let onCapeDropped: ((NSImage) -> Void)?

  /// Shared setup for all public initializers
  private init(
    initialTexturePath: String?,
    initialSkinImage: NSImage?,
    externalSkinImageBinding: Binding<NSImage?>?,
    externalTexturePathBinding: Binding<String?>?,
    capeImage: Binding<NSImage?>?,
    playerModel: PlayerModel,
    backgroundColor: NSColor,
    onSkinDropped: ((NSImage) -> Void)?,
    onCapeDropped: ((NSImage) -> Void)?
  ) {
    self.providedTexturePath = initialTexturePath
    self.providedSkinImage = initialSkinImage
    self.externalSkinImageBinding = externalSkinImageBinding
    self.externalTexturePathBinding = externalTexturePathBinding
    self.capeImageBinding = capeImage
    self.playerModel = playerModel
    self.backgroundColor = backgroundColor
    self.onSkinDropped = onSkinDropped
    self.onCapeDropped = onCapeDropped
  }

  /// Initialize with texture path for skin (cape must use Binding)
  public init(
    texturePath: String? = nil,
    capeImage: Binding<NSImage?>? = nil,
    playerModel: PlayerModel = .steve,
    backgroundColor: NSColor = .clear,
    onSkinDropped: ((NSImage) -> Void)? = nil,
    onCapeDropped: ((NSImage) -> Void)? = nil
  ) {
    self.init(
      initialTexturePath: texturePath,
      initialSkinImage: nil,
      externalSkinImageBinding: nil,
      externalTexturePathBinding: nil,
      capeImage: capeImage,
      playerModel: playerModel,
      backgroundColor: backgroundColor,
      onSkinDropped: onSkinDropped,
      onCapeDropped: onCapeDropped
    )
  }
  
  /// Initialize with texture path binding for skin (cape must use Binding)
  public init(
    texturePath: Binding<String?>,
    capeImage: Binding<NSImage?>? = nil,
    playerModel: PlayerModel = .steve,
    backgroundColor: NSColor = .clear,
    onSkinDropped: ((NSImage) -> Void)? = nil,
    onCapeDropped: ((NSImage) -> Void)? = nil
  ) {
    self.init(
      initialTexturePath: texturePath.wrappedValue,
      initialSkinImage: nil,
      externalSkinImageBinding: nil,
      externalTexturePathBinding: texturePath,
      capeImage: capeImage,
      playerModel: playerModel,
      backgroundColor: backgroundColor,
      onSkinDropped: onSkinDropped,
      onCapeDropped: onCapeDropped
    )
  }

  /// Initialize with direct NSImage texture for skin (cape must use Binding)
  public init(
    skinImage: NSImage,
    capeImage: Binding<NSImage?>? = nil,
    playerModel: PlayerModel = .steve,
    backgroundColor: NSColor = .clear,
    onSkinDropped: ((NSImage) -> Void)? = nil,
    onCapeDropped: ((NSImage) -> Void)? = nil
  ) {
    self.init(
      initialTexturePath: nil,
      initialSkinImage: skinImage,
      externalSkinImageBinding: nil,
      externalTexturePathBinding: nil,
      capeImage: capeImage,
      playerModel: playerModel,
      backgroundColor: backgroundColor,
      onSkinDropped: onSkinDropped,
      onCapeDropped: onCapeDropped
    )
  }
  
  /// Initialize with skin image binding (cape must use Binding)
  public init(
    skinImage: Binding<NSImage?>,
    capeImage: Binding<NSImage?>? = nil,
    playerModel: PlayerModel = .steve,
    backgroundColor: NSColor = .clear,
    onSkinDropped: ((NSImage) -> Void)? = nil,
    onCapeDropped: ((NSImage) -> Void)? = nil
  ) {
    self.init(
      initialTexturePath: nil,
      initialSkinImage: nil,
      externalSkinImageBinding: skinImage,
      externalTexturePathBinding: nil,
      capeImage: capeImage,
      playerModel: playerModel,
      backgroundColor: backgroundColor,
      onSkinDropped: onSkinDropped,
      onCapeDropped: onCapeDropped
    )
  }

  public var body: some View {
    // If using external binding, check and sync tracker
    let currentCapeImage = currentCapeImage
    let currentSkinImage = currentSkinImage
    let currentTexturePath = currentTexturePath
    
    return Group {
      if let skinImage = currentSkinImage {
        SceneKitCharacterViewRepresentable(
          skinImage: skinImage,
          capeImage: currentCapeImage,
          playerModel: playerModel,
          backgroundColor: backgroundColor,
          debugMode: false
        )
      } else {
        SceneKitCharacterViewRepresentable(
          texturePath: currentTexturePath,
          capeImage: currentCapeImage,
          playerModel: playerModel,
          backgroundColor: backgroundColor,
          debugMode: false
        )
      }
    }
    .frame(minWidth: 400, minHeight: 300)
    .contentShape(Rectangle())
    .onTapGesture {
      showFileImporter()
    }
    .onDrop(
      of: [UTType.image, UTType.fileURL, UTType.png, UTType.jpeg],
      isTargeted: nil
    ) { providers in
      handleDrop(providers: providers, target: .skin)
    }
    // A new skin from the parent wins over an earlier drop
    .onChange(of: providedSkinImage) { _, _ in
      internalSkinImage = nil
      texturePath = nil
    }
    .onChange(of: providedTexturePath) { _, _ in
      internalSkinImage = nil
      texturePath = nil
    }
    // No longer relying on renderKey / .id to force NSViewController rebuild;
    // let SceneKitCharacterViewRepresentable's updateNSViewController handle update logic
  }

  private enum DropTarget {
    case skin, cape
  }

  private func handleDrop(providers: [NSItemProvider], target: DropTarget) -> Bool {
    guard let provider = providers.first else {
      return false
    }

    ImageDropHandler.loadImage(from: provider) { image in
      DispatchQueue.main.async {
        guard let image = image else {
          return
        }

        switch target {
        case .skin:
          handleSkinDrop(image)
        case .cape:
          handleCapeDrop(image)
        }
      }
    }

    return true
  }

  private func handleSkinDrop(_ image: NSImage) {
    switch ImageDropHandler.validateSkin(image) {
    case .valid(let validImage):
      // Update state on skin change, let SceneKitCharacterViewRepresentable drive partial refresh
      if let binding = externalSkinImageBinding {
        binding.wrappedValue = validImage
        // If there is a path binding, clear it
        externalTexturePathBinding?.wrappedValue = nil
      } else {
        internalSkinImage = validImage
        texturePath = nil
      }
      onSkinDropped?(validImage)
    case .invalidDimensions, .loadFailed:
      break
    }
  }

  private func handleCapeDrop(_ image: NSImage) {
    switch ImageDropHandler.validateCape(image) {
    case .valid(let validImage):
      // Update binding on cape change (cape only supports Binding), let SceneKitCharacterViewRepresentable drive partial refresh
      if let binding = capeImageBinding {
        binding.wrappedValue = validImage
        onCapeDropped?(validImage)
      }
    case .invalidDimensions, .loadFailed:
      break
    }
  }

  private func showFileImporter() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.png, .jpeg, .image]
    panel.allowsMultipleSelection = false
    panel.canChooseDirectories = false
    panel.canChooseFiles = true
    panel.prompt = "Select"
    panel.message = "Select a Minecraft skin texture file (64x64 or 64x32)"

    panel.begin { response in
      if response == .OK, let url = panel.url {
        loadSkinFromFile(at: url)
      }
    }
  }

  private func loadSkinFromFile(at url: URL) {
    guard let image = NSImage(contentsOf: url) else {
      return
    }

    handleSkinDrop(image)
  }
}
