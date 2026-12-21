import Foundation

/// The Mac app's modules. The iPhone app has its own list in `Shelf/Core/ModuleRegistry.swift`.
/// To bring a module to the Mac: add its folder to the ShelfMac target in `project.yml`, then add it here.
@MainActor
enum ModuleRegistry {
    static let all: [any AppModule] = [
        BVGModule(),
    ]
}
