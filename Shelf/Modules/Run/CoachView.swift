import SwiftUI

/// Chat with the running coach. Shown as a sheet from its own row on the Run screen.
struct CoachView: View {
    private let store = CoachStore.shared
    @State private var input = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(store.messages) { message in
                        switch message.role {
                        case .user: UserBubble(text: message.text, tint: .orange)
                        case .coach: ReplyText(text: message.text)
                        case .error: ChatErrorRow(text: message.text)
                        }
                    }
                    if let status = store.status {
                        ChatStatusRow(text: status)
                    }
                }
                .padding()
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom) {
                ChatInputBar(text: $input, isWorking: store.isWorking) {
                    store.send(input)
                    input = ""
                } stop: {
                    store.stop()
                }
            }
            .navigationTitle("Coach")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        CoachProfileView()
                    } label: {
                        Image(systemName: "person.crop.circle")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Clear chat", systemImage: "trash", role: .destructive) { store.clear() }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
        }
    }
}
