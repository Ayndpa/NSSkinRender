# SkinRenderKit

A Swift Package for rendering Minecraft character skins in 3D with Core Animation and SwiftUI. This package is used by [Swift Craft Launcher](https://github.com/suhang12332/Swift-Craft-Launcher).

## Features

- 3D Steve and Alex skin rendering
- Cape support with idle and cape sway animations
- SwiftUI views and an embeddable `NSViewController`
- In-memory `NSImage` texture support
- Configurable rotation, background color, and outer layers

## Entry Points

- `SkinRenderView`: SwiftUI skin render view
- `CharacterViewRepresentable`: SwiftUI wrapper for the character controller
- `CharacterViewController`: AppKit character controller
- `PlayerModel`: Steve / Alex model definitions
