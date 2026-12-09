import SwiftUI

// Chat pieces shared by the modules that talk to Claude (the Assistant, Run's coach), so both chats look alike.

/// The user's message, right-aligned in a bubble.
struct UserBubble: View {
    let text: String
    let tint: Color

    var body: some View {
        Text(text)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .foregroundStyle(.white)
            .background(tint, in: .rect(cornerRadius: 18))
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 48)
            .textSelection(.enabled)
    }
}

/// Claude's reply as plain text across the screen.
struct ReplyText: View {
    let text: String

    var body: some View {
        Text(Self.markdown(text))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Claude writes Markdown; bold, italics, links and code render, list markers become bullets, headings bold lines.
    private static func markdown(_ text: String) -> AttributedString {
        let text = text
            .replacing(/(?m)^(\s*)[-*]\s/) { "\($0.1)• " }
            .replacing(/(?m)^#{1,6}\s(.+)$/) { "**\($0.1)**" }
        return (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}

struct ChatErrorRow: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .font(.subheadline)
            .foregroundStyle(.red)
    }
}

/// What's running right now ("Checking your runs…"), under the last message.
struct ChatStatusRow: View {
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
            Text(text).foregroundStyle(.secondary)
        }
        .font(.subheadline)
    }
}

/// The text field with Send, or Stop while a request runs.
struct ChatInputBar: View {
    @Binding var text: String
    let isWorking: Bool
    let send: () -> Void
    let stop: () -> Void

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Ask anything", text: $text, axis: .vertical)
                .lineLimit(1...6)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .glassEffect(in: .rect(cornerRadius: 20))
            if isWorking {
                Button("Stop", systemImage: "stop.fill", action: stop)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.circle)
            } else {
                Button("Send", systemImage: "arrow.up", action: send)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.circle)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(.horizontal)
        .padding(.bottom, 8)
    }
}
