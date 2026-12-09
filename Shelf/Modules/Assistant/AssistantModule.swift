import SwiftUI

/// A personal Claude assistant with access to Notion tasks, the calendar, mail, LoL games and web search.
/// A port of the sibling `programming/claude-assistant/` Telegram bot that runs entirely on the phone.
struct AssistantModule: AppModule {
    let id = "assistant"
    let name = "Assistant"
    let icon = "sparkles"
    let tint = Color.indigo

    var rootView: AnyView { AnyView(AssistantView()) }

    func handle(_ url: URL) -> Bool {
        guard url.host() == id else { return false }
        if url.path() == "/checkin" { AssistantStore.shared.pendingCheckIn = true }
        ShelfRouter.shared.show(id)
        return true
    }
}

struct AssistantView: View {
    private let store = AssistantStore.shared
    @State private var input = ""
    @State private var showSettings = false
    @State private var composing: EmailDraft?
    @AppStorage(CheckInReminder.enabledKey) private var reminderOn = true
    @AppStorage(CheckInReminder.hourKey) private var reminderHour = 21

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if store.messages.isEmpty {
                    EmptyChat { store.send($0) }
                }
                ForEach(store.messages) { message in
                    MessageRow(message: message, compose: compose)
                        .id(message.id)
                }
                if let status = store.status {
                    ChatStatusRow(text: status)
                }
            }
            .padding()
        }
        .defaultScrollAnchor(.bottom)
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) { inputBar }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Evening check-in", systemImage: "lock") { store.checkIn() }
                        .disabled(store.isWorking)
                    Button("Clear chat", systemImage: "trash", role: .destructive) { store.clear() }
                    Button("Settings", systemImage: "gear") { showSettings = true }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .sheet(isPresented: $showSettings) { AssistantSettingsView() }
        .sheet(item: $composing) { draft in
            MailComposeView(draft: draft) { sent in
                if sent { store.markSent(draft.id) }
                composing = nil
            }
            .ignoresSafeArea()
        }
        .task {
            if AssistantKeys.load()[.anthropic].isEmpty { showSettings = true }
            await CheckInReminder.update(enabled: reminderOn, hour: reminderHour)
        }
        .onChange(of: store.pendingCheckIn, initial: true) { _, pending in
            if pending, !store.isWorking { store.checkIn() }
        }
    }

    private var inputBar: some View {
        ChatInputBar(text: $input, isWorking: store.isWorking) {
            store.send(input)
            input = ""
        } stop: {
            store.stop()
        }
    }

    private func compose(_ draft: EmailDraft) {
        if MailComposeView.canSend {
            composing = draft
        } else if let url = draft.mailtoURL {
            UIApplication.shared.open(url)
        }
    }
}

private struct EmptyChat: View {
    let send: (String) -> Void
    private let suggestions = [
        "What's on today?",
        "Which tasks are due this week?",
        "Any important unread emails?",
        "How did my LoL games go today?",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Ask about your tasks, calendar, mail or LoL games, or have it add and change things.")
                .foregroundStyle(.secondary)
            ForEach(suggestions, id: \.self) { suggestion in
                Button(suggestion) { send(suggestion) }
                    .buttonStyle(.bordered)
            }
        }
        .padding(.top, 40)
    }
}

private struct MessageRow: View {
    let message: ChatMessage
    let compose: (EmailDraft) -> Void

    var body: some View {
        switch message.role {
        case .user:
            UserBubble(text: message.label ?? message.text, tint: .indigo)
        case .assistant:
            VStack(alignment: .leading, spacing: 10) {
                ReplyText(text: message.text)
                ForEach(message.drafts) { draft in
                    DraftCard(draft: draft) { compose(draft) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .error:
            ChatErrorRow(text: message.text)
        }
    }
}

private struct DraftCard: View {
    let draft: EmailDraft
    let open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(draft.subject.isEmpty ? "(no subject)" : draft.subject, systemImage: "envelope")
                .font(.headline)
            Text("To: " + draft.to.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
            if let from = draft.from {
                Text("From: " + from).font(.caption).foregroundStyle(.secondary)
            }
            Text(draft.body).font(.subheadline).lineLimit(4)
            Button(draft.sent ? "Sent" : "Review & send", systemImage: draft.sent ? "checkmark" : "paperplane", action: open)
                .buttonStyle(.borderedProminent)
                .disabled(draft.sent)
                .padding(.top, 4)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 16))
    }
}

/// Keys and logins, stored in the Keychain.
struct AssistantSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var values: [AssistantKeys.Key: String] = [:]
    @State private var importMessage: String?
    @AppStorage(CheckInReminder.enabledKey) private var reminderOn = true
    @AppStorage(CheckInReminder.hourKey) private var reminderHour = 21

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    PasteButton(payloadType: String.self) { strings in
                        let count = AssistantKeys.importEnv(strings.joined(separator: "\n"))
                        Task { @MainActor in
                            load()
                            importMessage = "Imported \(count) values."
                        }
                    }
                    if let importMessage { Text(importMessage).foregroundStyle(.secondary) }
                } header: {
                    Text("Quick setup")
                } footer: {
                    Text("On your Mac, copy the contents of claude-assistant/.env, then tap Paste here. "
                        + "Add GMAIL_ADDRESS, GMAIL_APP_PASSWORD, TU_EMAIL, TU_USERNAME and TU_PASSWORD lines for mail.")
                }

                section("Claude", [.anthropic], footer: "From console.anthropic.com → API Keys.")
                section("Notion", [.notionToken, .notionTasksDB, .notionWardenDB],
                        footer: "The warden log database needs columns Habit (title), Date (date) and Status (select: done, skipped). Without it the warden still asks, but doesn't keep streaks.")
                section("Gmail", [.gmailAddress, .gmailPassword],
                        footer: "Create an app password at myaccount.google.com → Security → 2-Step Verification → App passwords. Your normal password won't work.")
                section("TU Berlin mail", [.tuAddress, .tuUsername, .tuPassword], footer: "Your TU Berlin login (the part before @ as username).")
                section("League of Legends", [.riotKey, .riotID], footer: "Riot development keys expire every 24 hours.")
                section("Web search", [.tavily], footer: "From app.tavily.com.")

                Section {
                    Toggle("Daily reminder", isOn: $reminderOn)
                    if reminderOn {
                        Picker("Time", selection: $reminderHour) {
                            ForEach(17..<24, id: \.self) { Text("\($0):00").tag($0) }
                        }
                    }
                } header: {
                    Text("Evening check-in")
                } footer: {
                    Text("A notification at this time. Tapping it opens the Assistant and runs the warden check-in and LoL logging.")
                }
            }
            .navigationTitle("Assistant settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear(perform: load)
            // Also when swiped away.
            .onDisappear {
                for (key, value) in values { AssistantKeys.save(value, for: key) }
            }
            .task(id: "\(reminderOn)\(reminderHour)") {
                await CheckInReminder.update(enabled: reminderOn, hour: reminderHour)
            }
        }
    }

    private func load() {
        let keys = AssistantKeys.load()
        values = Dictionary(uniqueKeysWithValues: AssistantKeys.Key.allCases.map { ($0, keys[$0]) })
    }

    private func section(_ title: String, _ keys: [AssistantKeys.Key], footer: String) -> some View {
        Section {
            ForEach(keys, id: \.self) { key in
                let binding = Binding { values[key] ?? "" } set: { values[key] = $0 }
                Group {
                    if key.isSecret {
                        SecureField(key.title, text: binding)
                    } else {
                        TextField(key.title, text: binding)
                            .keyboardType(key == .gmailAddress || key == .tuAddress ? .emailAddress : .default)
                    }
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            }
        } header: {
            Text(title)
        } footer: {
            Text(footer)
        }
    }
}
