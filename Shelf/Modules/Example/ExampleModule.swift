import SwiftUI

/// Placeholder module that doubles as a template: copy this folder to start a new feature.
struct ExampleModule: AppModule {
    let id = "example"
    let name = "Example"
    let icon = "square.grid.2x2"

    var rootView: AnyView { AnyView(ExampleView()) }
}

struct ExampleView: View {
    var body: some View {
        ContentUnavailableView(
            "Empty module",
            systemImage: "square.grid.2x2",
            description: Text("Replace this with a real feature.")
        )
    }
}
