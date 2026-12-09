import Foundation

/// The single place where modules are plugged into the app.
/// To add a feature: create a folder in `Modules/`, then add one line here.
@MainActor
enum ModuleRegistry {
    static let all: [any AppModule] = [
        RunModule(),
        LiftModule(),
        BVGModule(),
        KieztagModule(),
        RereleasesModule(),
        AssistantModule(),
        YouTubeAudioModule(),
        SpotifyModule(),
        ExampleModule(),
    ]
}
