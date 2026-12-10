import SwiftUI

/// The shell: a home grid of every registered module.
struct ShelfView: View {
    private let modules = ModuleRegistry.all
    private let columns = [GridItem(.adaptive(minimum: 140), spacing: 16)]
    @Bindable private var router = ShelfRouter.shared
    private var notices = StorageNotices.shared

    var body: some View {
        NavigationStack(path: $router.path) {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(modules, id: \.id) { module in
                        NavigationLink(value: ModuleRoute(id: module.id)) {
                            ModuleTile(module: module)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding()
            }
            .navigationTitle("Shelf")
            .navigationDestination(for: ModuleRoute.self) { route in
                if let module = modules.first(where: { $0.id == route.id }) {
                    module.rootView
                        .navigationTitle(module.name)
                        .navigationBarTitleDisplayMode(.inline)
                }
            }
        }
        // Saved data that couldn't be read and was set aside: said once, whichever screen is open.
        .alert("Saved data", isPresented: Binding { !notices.pending.isEmpty } set: { if !$0 { notices.dismissFirst() } }) {
            Button("OK") {}
        } message: {
            Text(notices.pending.first ?? "")
        }
    }
}

private struct ModuleTile: View {
    let module: any AppModule

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: module.icon)
                .font(.system(size: 34))
                .foregroundStyle(module.tint)
            Text(module.name)
                .font(.headline)
        }
        .frame(maxWidth: .infinity, minHeight: 120)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 20))
    }
}

#Preview {
    ShelfView()
}
