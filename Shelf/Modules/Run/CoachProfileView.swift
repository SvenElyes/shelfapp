import SwiftUI

/// Free-text facts and goals the user keeps for the coach. Sent with every coach request (see `CoachContext`).
struct CoachProfileView: View {
    static let key = "run.coachProfile"

    @AppStorage(Self.key) private var profile = ""

    var body: some View {
        Form {
            Section {
                TextEditor(text: $profile)
                    .frame(minHeight: 240)
            } footer: {
                Text("The coach reads this before every answer. For example: age, weekly km, races and goal times, injuries, which days you can run.")
            }
        }
        .navigationTitle("About me")
        .navigationBarTitleDisplayMode(.inline)
    }
}
