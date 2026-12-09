import SwiftUI

/// A self-contained feature of the app. Each module lives in its own folder
/// under `Modules/` and must not import other modules; anything shared goes in `Core/`.
@MainActor
protocol AppModule {
    /// Stable identifier, used for navigation and persisted settings.
    var id: String { get }
    var name: String { get }
    /// SF Symbol name.
    var icon: String { get }
    var tint: Color { get }
    /// The module's entry screen, shown inside the shell's navigation stack.
    var rootView: AnyView { get }
    /// Handles a `shelf://<id>/…` link (e.g. from a Shortcut). Returns false if it isn't this module's.
    func handle(_ url: URL) -> Bool
    /// Actions the Assistant may use on this module's data.
    var assistantTools: [ModuleTool] { get }
    /// Extra lines for the Assistant's system prompt, e.g. how these tools fit into the warden check-in.
    var assistantInstructions: String? { get }
}

extension AppModule {
    var tint: Color { .accentColor }
    func handle(_ url: URL) -> Bool { false }
    var assistantTools: [ModuleTool] { [] }
    var assistantInstructions: String? { nil }
}
