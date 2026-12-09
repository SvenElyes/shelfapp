import MapKit
import SwiftUI

/// Runs a search and shows the best stops overall, plus what each strategy came up with.
struct MeetResultsView: View {
    let request: MeetRequest

    @State private var search = MeetSearch()
    @State private var selectedID: String?
    @State private var camera = MapCameraPosition.automatic

    /// The stop shown on the map: the tapped one, or the overall winner.
    private var selected: MeetScore? {
        search.ranked.first { $0.id == selectedID } ?? search.ranked.first
    }

    var body: some View {
        List {
            switch search.phase {
            case .resolving:
                progress("Looking up start stops…", value: nil)
            case .collecting:
                progress("Collecting candidate stops from 7 strategies…", value: nil)
            case .scoring(let done, let total):
                progress("Checking journeys: \(done) of \(total)", value: Double(done) / Double(max(total, 1)))
            case .failed(let message):
                ContentUnavailableView("No meeting point", systemImage: "tram", description: Text(message))
            case .finished:
                results
            }
        }
        .navigationTitle("Meeting point")
        .navigationBarTitleDisplayMode(.inline)
        .task { await search.run(request) }
        .onChange(of: selectedID) { camera = .automatic }
    }

    private func progress(_ label: String, value: Double?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label)
            ProgressView(value: value)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var results: some View {
        if let selected {
            Map(position: $camera) {
                ForEach(Array(search.starts.enumerated()), id: \.offset) { i, start in
                    MapPolyline(coordinates: [start.coordinate, selected.stop.coordinate])
                        .stroke(.blue.opacity(0.5), lineWidth: 2)
                    Marker("P\(i + 1)", systemImage: "person.fill", coordinate: start.coordinate)
                        .tint(.blue)
                }
                Marker(selected.stop.name, systemImage: "star.fill", coordinate: selected.stop.coordinate)
                    .tint(.red)
            }
            .frame(height: 260)
            .listRowInsets(EdgeInsets())
        }

        Section {
            ForEach(Array(search.ranked.prefix(MeetSearch.shownCount).enumerated()), id: \.element.id) { rank, score in
                Button { selectedID = score.id } label: {
                    ScoreRow(rank: rank + 1, score: score, isSelected: score.id == selected?.id)
                }
                .buttonStyle(.plain)
            }
        } header: {
            Text("Best meeting points")
        } footer: {
            Text("Ranked by the longest trip anyone has, then by total travel time. Tap one to show it on the map.")
        }

        Section {
            ForEach(search.outcomes) { outcome in
                Button {
                    if let best = outcome.best { selectedID = best.id }
                } label: {
                    StrategyRow(outcome: outcome, isWinner: outcome.best?.id == search.ranked.first?.id)
                }
                .buttonStyle(.plain)
            }
        } header: {
            Text("Strategies compared")
        } footer: {
            if search.failedRequests > 0 {
                Text("\(search.failedRequests) journey lookups failed (the BVG server may be rate-limiting), so a few stops may be missing.")
            }
        }

        Section("Starts") {
            ForEach(Array(zip(request.people, search.starts).enumerated()), id: \.offset) { i, pair in
                LabeledContent("P\(i + 1)  \(pair.0.text)", value: pair.1.name)
            }
        }
    }
}

private struct ScoreRow: View {
    let rank: Int
    let score: MeetScore
    let isSelected: Bool

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(rank). \(score.stop.name)").bold(isSelected)
                Text(score.minutes.enumerated().map { "P\($0.offset + 1) \(Int($0.element.rounded()))" }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            MinutesLabel(score: score)
        }
        .contentShape(.rect)
    }
}

private struct StrategyRow: View {
    let outcome: StrategyOutcome
    let isWinner: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(outcome.name).font(.headline)
                if isWinner {
                    Image(systemName: "star.fill").foregroundStyle(.yellow)
                }
                Spacer()
                if let best = outcome.best {
                    MinutesLabel(score: best)
                }
            }
            if let best = outcome.best {
                Text("\(best.stop.name) · \(outcome.scoredCount) stops checked")
                    .font(.subheadline)
            } else if outcome.missedTop {
                Text("None of its stops made the top \(MeetSearch.shownCount)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Text(outcome.error ?? "No stop reachable by everyone")
                    .font(.subheadline)
                    .foregroundStyle(.red)
            }
            Text(outcome.summary)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .contentShape(.rect)
    }
}

/// Worst-case trip, with the group total underneath.
private struct MinutesLabel: View {
    let score: MeetScore

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text("max \(Int(score.worst.rounded())) min").monospacedDigit()
            Text("sum \(Int(score.total.rounded())) min")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }
}

private extension Stop {
    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
}
