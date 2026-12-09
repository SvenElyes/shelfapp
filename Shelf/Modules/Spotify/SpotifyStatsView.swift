import Charts
import SwiftData
import SwiftUI

struct SpotifyStatsView: View {
    enum Period: String, CaseIterable, Identifiable {
        case today = "Today", week = "7 days", month = "30 days", all = "All"
        var id: String { rawValue }
        var start: Date? {
            switch self {
            case .today: Calendar.current.startOfDay(for: .now)
            case .week: Calendar.current.date(byAdding: .day, value: -7, to: .now)
            case .month: Calendar.current.date(byAdding: .day, value: -30, to: .now)
            case .all: nil
            }
        }
    }

    @Query(sort: \SpotifyPlay.startedAt, order: .reverse) private var plays: [SpotifyPlay]
    @State private var period = Period.week

    var body: some View {
        let start = period.start
        let inPeriod = plays.filter { start == nil || $0.startedAt >= start! }
        let shuffle = inPeriod.filter { $0.sourceID != SpotifySource.outside.id }
        let outsideCount = inPeriod.count - shuffle.count
        let stats = SpotifyStats(shuffle.map(\.record))
        let skips = shuffle.filter { $0.outcome == .skipped }
        List {
            Section {
                Picker("Period", selection: $period) {
                    ForEach(Period.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }

            if stats.plays == 0 {
                ContentUnavailableView("Nothing in this period", systemImage: "chart.bar",
                                       description: Text("Shuffle something; every song you finish or skip shows up here."))
            } else {
                Section {
                    HStack {
                        tile("\(stats.skips)", "skipped", .orange)
                        tile("\(stats.plays - stats.skips)", "finished", .green)
                        tile(SpotifyFormat.percent(stats.skipRate), "skip rate", .primary)
                    }
                    .padding(.vertical, 4)
                } footer: {
                    Text(summaryFooter(stats, outside: outsideCount))
                }

                if !skips.isEmpty {
                    Section {
                        ForEach(skips.prefix(15)) { play in
                            SkipRow(play: play)
                        }
                        if skips.count > 15 {
                            NavigationLink("All \(skips.count) skips") {
                                List(skips) { SkipRow(play: $0) }.navigationTitle("Skips")
                            }
                        }
                    } header: {
                        Text("Your skips")
                    } footer: {
                        Text("The bar shows how far into the song you skipped. \"Under 0:01\" means you skipped it so fast it was gone before Shelf's next look (once a second), so you heard less than that. ≈ means Shelf couldn't look for a while, so the point is estimated.")
                    }

                    Section {
                        Chart(stats.skipTiming) { bucket in
                            BarMark(x: .value("When", bucket.label), y: .value("Skips", bucket.count))
                                .foregroundStyle(.orange.gradient)
                                .annotation(position: .top) {
                                    if bucket.count > 0 { Text("\(bucket.count)").font(.caption2).foregroundStyle(.secondary) }
                                }
                        }
                        .chartYAxis(.hidden)
                        .frame(height: 150)
                        .padding(.vertical, 6)
                    } header: {
                        Text("When you skip")
                    } footer: {
                        Text("Seconds into the song when you skipped. Lots of very early skips mean you knew straight away.")
                    }
                }

                let artists = stats.mostSkipped(stats.artists, minPlays: 1)
                if !artists.isEmpty {
                    Section {
                        ForEach(artists) { RateRow(row: $0) }
                    } header: {
                        Text("Artists you skip")
                    } footer: {
                        Text("Skipped / heard. Artists come up more often than single songs, so patterns show here first.")
                    }
                }

                let songs = stats.mostSkipped(stats.songs, minPlays: 2)
                Section {
                    if songs.isEmpty {
                        Text("In a true shuffle every song comes up once per round (\(roundLength(shuffle)) songs), so a song needs a few rounds before it can show a pattern. Until then, look at your skips and artists above.")
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                        ForEach(songs) { RateRow(row: $0) }
                    }
                } header: {
                    Text("Songs skipped again and again")
                }

                let restarts = Dictionary(grouping: shuffle.filter { $0.outcome == .restarted }, by: \.trackURI)
                    .values.sorted { ($0.count, $0[0].startedAt) > ($1.count, $1[0].startedAt) }
                if !restarts.isEmpty {
                    Section {
                        ForEach(restarts.prefix(10), id: \.first!.trackURI) { group in
                            LabeledContent {
                                Text(group.count == 1 ? "at \(SpotifyFormat.time(group[0].positionMs))" : "\(group.count)×").monospacedDigit()
                            } label: {
                                Text(group[0].trackName)
                                Text(group[0].artists)
                            }
                        }
                    } header: {
                        Text("Songs you restarted")
                    } footer: {
                        Text("Started again from the beginning. A good sign; these don't count as skips.")
                    }
                }

                let favourites = stats.neverSkipped(minPlays: 2)
                if !favourites.isEmpty {
                    Section("Always played to the end") {
                        ForEach(favourites) { row in
                            LabeledContent {
                                Text("\(row.plays)×").monospacedDigit()
                            } label: {
                                Text(row.title)
                                Text(row.subtitle)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Skip stats")
    }

    private func summaryFooter(_ stats: SpotifyStats, outside: Int) -> String {
        let listened = Duration.seconds(stats.listenedMs / 1000).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow, maximumUnitCount: 2))
        var text = "\(stats.plays) songs from your shuffles, \(listened) listened."
        if outside > 0 {
            text += " \(outside) \(outside == 1 ? "song" : "songs") from outside the shuffle (Spotify's queue or recommendations) aren't counted; they're in History."
        }
        return text
    }

    private func roundLength(_ plays: [SpotifyPlay]) -> String {
        plays.first.map { $0.sourceSize > 0 ? "\($0.sourceSize)" : "all your" } ?? "all your"
    }

    private func tile(_ value: String, _ label: String, _ color: Color) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.title.bold()).monospacedDigit().foregroundStyle(color)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

/// One skip: song, when, and a bar showing how far into the song it was.
private struct SkipRow: View {
    let play: SpotifyPlay

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(play.trackName).lineLimit(1)
                    Text(play.artists).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    Text(play.skipPointText + " of " + SpotifyFormat.time(play.durationMs))
                        .font(.caption.monospacedDigit())
                    Text(play.startedAt.formatted(.relative(presentation: .named)))
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            GeometryReader { geometry in
                let fraction = play.durationMs > 0 ? min(1, Double(play.positionMs) / Double(play.durationMs)) : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(.orange).frame(width: max(4, geometry.size.width * fraction))
                }
            }
            .frame(height: 4)
        }
        .padding(.vertical, 2)
    }
}

/// "Bad Bunny  2 / 3" with a skip-rate bar.
private struct RateRow: View {
    let row: SpotifyStats.Row

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.title).lineLimit(1)
                    if !row.subtitle.isEmpty { Text(row.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer()
                Text("\(row.skips) / \(row.plays) skipped").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            ProgressView(value: row.skipRate).tint(.orange)
            if let seconds = row.typicalSkipSeconds {
                Text("usually at \(SpotifyFormat.time(seconds * 1000))").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}

struct SpotifyHistoryView: View {
    @Query(sort: \SpotifyPlay.startedAt, order: .reverse) private var plays: [SpotifyPlay]
    @Environment(\.modelContext) private var context
    @State private var export: URL?

    var body: some View {
        List {
            if plays.isEmpty {
                ContentUnavailableView("Nothing logged yet", systemImage: "music.note.list")
            }
            ForEach(groupedByDay, id: \.day) { group in
                Section(group.day.formatted(date: .complete, time: .omitted)) {
                    ForEach(group.plays) { play in
                        row(play)
                    }
                    .onDelete { offsets in
                        for offset in offsets { context.delete(group.plays[offset]) }
                        try? context.save()
                    }
                }
            }
        }
        .navigationTitle("History")
        .toolbar {
            if let export {
                ShareLink(item: export) { Label("Export CSV", systemImage: "square.and.arrow.up") }
            }
        }
        .task(id: plays.count) { export = writeCSV() }
    }

    private var groupedByDay: [(day: Date, plays: [SpotifyPlay])] {
        let recent = plays.prefix(500)
        let groups = Dictionary(grouping: recent) { Calendar.current.startOfDay(for: $0.startedAt) }
        return groups.keys.sorted(by: >).map { ($0, groups[$0]!) }
    }

    private func row(_ play: SpotifyPlay) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon(play.outcome))
                .foregroundStyle(color(play.outcome))
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(play.trackName).lineLimit(1)
                Text(play.sourceID == SpotifySource.outside.id ? "\(play.artists) · outside the shuffle" : play.artists)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(detail(play)).font(.caption.monospacedDigit())
                Text(play.startedAt.formatted(date: .omitted, time: .shortened)).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func detail(_ play: SpotifyPlay) -> String {
        return play.outcome == .completed ? SpotifyFormat.time(play.durationMs) : "\(play.skipPointText) / \(SpotifyFormat.time(play.durationMs))"
    }

    private func icon(_ outcome: PlayOutcome) -> String {
        switch outcome {
        case .completed: "checkmark.circle.fill"
        case .skipped: "forward.end.fill"
        case .back: "backward.end.fill"
        case .restarted: "arrow.counterclockwise"
        case .switched: "arrow.uturn.right"
        case .stopped: "stop.fill"
        }
    }

    private func color(_ outcome: PlayOutcome) -> Color {
        switch outcome {
        case .completed: .green
        case .skipped: .orange
        default: .secondary
        }
    }

    private func writeCSV() -> URL? {
        guard !plays.isEmpty else { return nil }
        let lines = [SpotifyPlay.csvHeader] + plays.reversed().map(\.csvRow)
        let stamp = Date.now.formatted(.iso8601.year().month().day())
        let url = URL.temporaryDirectory.appending(path: "Shelf Spotify plays \(stamp).csv")
        do {
            try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }
}
