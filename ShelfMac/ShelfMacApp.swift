import SwiftUI

/// The Mac shell: one window, a sidebar with the Mac's modules, the picked module on the right.
@main
struct ShelfMacApp: App {
    var body: some Scene {
        WindowGroup {
            ShelfMacView()
                .onOpenURL(perform: ShelfRouter.open)
        }
        .defaultSize(width: 1000, height: 700)
    }
}

struct ShelfMacView: View {
    private let modules = ModuleRegistry.all
    @AppStorage("mac.selectedModule") private var selection: String?

    var body: some View {
        NavigationSplitView {
            List(modules, id: \.id, selection: $selection) { module in
                Label {
                    Text(module.name)
                } icon: {
                    Image(systemName: module.icon).foregroundStyle(module.tint)
                }
                .tag(module.id)
            }
            .navigationSplitViewColumnWidth(min: 160, ideal: 190)
        } detail: {
            if let module = modules.first(where: { $0.id == selection }) {
                NavigationStack {
                    module.rootView
                        .navigationTitle(module.name)
                }
                .id(module.id)
            } else {
                ContentUnavailableView("Pick a module", systemImage: "square.grid.2x2")
            }
        }
    }
}
