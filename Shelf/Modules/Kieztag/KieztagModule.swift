import MapKit
import SwiftUI

/// Which upcoming BSR Kieztag is quickest to reach from home by BVG (or on foot).
/// A Swift port of `programming/bvg/kieztag.py` + `bsr.py`.
struct KieztagModule: AppModule {
    let id = "kieztag"
    let name = "Kieztag"
    let icon = "sofa.fill"
    let tint = Color.orange

    var rootView: AnyView { AnyView(KieztagView()) }
}

struct KieztagView: View {
    @AppStorage("kieztag.text") private var text = ""
    /// The picked suggestion, as JSON; empty when the text wasn't picked from the list.
    @AppStorage("kieztag.place") private var savedPlace = Data()
    @AppStorage("kieztag.days") private var days = 31
    @AppStorage("kieztag.check") private var check = 10

    @State private var place: TransitPlace?
    @State private var suggestions: [TransitPlace] = []
    @FocusState private var fieldFocused: Bool
    /// The start the results are for; set by Find.
    @State private var origin: TransitPlace?
    @State private var resolving = false
    @State private var resolveError: String?
    @State private var selected: String?
    @State private var camera = MapCameraPosition.automatic

    private let store = KieztagStore.shared
    private let client = BVGClient()

    var body: some View {
        let results = origin.map { store.results(from: $0, days: days, check: check) }
        List {
            inputSection
            statusSection(results)
            if let origin, let results {
                resultSections(results, origin: origin)
            }
        }
        .refreshable { await store.load(force: true) }
        .task { await store.load() }
        .task(id: suggestionText) {
            guard let query = suggestionText else {
                suggestions = []
                return
            }
            if let found = await client.suggestions(for: query) { suggestions = found }
        }
        // Check commutes for whichever Kieztage are nearest right now; reruns as new venues get located.
        .task(id: JourneyRequest(origin: origin, ids: results?.checked.map(\.id) ?? [], refreshes: store.refreshes)) {
            guard let origin, let results else { return }
            await store.checkJourneys(from: origin, to: results.checked.map { ($0.kieztag, $0.location) })
        }
        .onAppear {
            place = try? JSONDecoder().decode(TransitPlace.self, from: savedPlace)
            if let place, place.name == text { origin = place }
        }
        .onChange(of: text) {
            if text != place?.name { place = nil }
        }
        .onChange(of: place) { savedPlace = place.flatMap { try? JSONEncoder().encode($0) } ?? Data() }
    }

    private struct JourneyRequest: Equatable {
        let origin: TransitPlace?
        let ids: [String]
        let refreshes: Int
    }

    private var suggestionText: String? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return fieldFocused && place == nil && trimmed.count >= 2 ? trimmed : nil
    }

    // MARK: Input

    private var inputSection: some View {
        Section {
            HStack {
                Image(systemName: place?.kind.icon ?? "house")
                    .foregroundStyle(place == nil ? Color.secondary : .green)
                    .frame(width: 24)
                TextField("Your address or stop", text: $text)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .focused($fieldFocused)
                    .submitLabel(.search)
                    .onSubmit { Task { await find() } }
            }
            if fieldFocused, place == nil {
                ForEach(suggestions, id: \.self) { suggestion in
                    Button {
                        text = suggestion.name
                        place = suggestion
                        suggestions = []
                        Task { await find() }
                    } label: {
                        TransitSuggestionRow(place: suggestion)
                    }
                    .tint(.primary)
                }
            }
            Picker("Timeframe", selection: $days) {
                Text("Next 7 days").tag(7)
                Text("Next 14 days").tag(14)
                Text("Next 31 days").tag(31)
                Text("All upcoming").tag(0)
            }
            Picker("Check commute for", selection: $check) {
                ForEach([5, 10, 15, 25], id: \.self) { Text("\($0) nearest").tag($0) }
            }
            Button {
                Task { await find() }
            } label: {
                HStack {
                    Label("Find Kieztage", systemImage: "magnifyingglass")
                    if resolving {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty || resolving)
            if let resolveError {
                Label(resolveError, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
        } footer: {
            Text("BSR collects bulky waste at Kieztage. Commutes are door to door, leaving at the start time.")
        }
    }

    /// Uses the picked suggestion, or the best match for typed text.
    private func find() async {
        fieldFocused = false
        resolveError = nil
        if let place {
            origin = place
            return
        }
        let query = text.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return }
        resolving = true
        defer { resolving = false }
        do {
            guard let match = try await client.search(query, results: 1).first else { throw BVGError.notFound(query) }
            text = match.name
            place = match
            origin = match
        } catch {
            resolveError = error.localizedDescription
        }
    }

    // MARK: Loading status

    /// One line per stage (dates, venues, commutes): a spinner while it runs, then a check or a warning.
    @ViewBuilder
    private func statusSection(_ results: KieztagResults?) -> some View {
        Section {
            switch store.page {
            case .idle, .loading:
                StatusRow(state: .running, title: "Loading dates from bsr.de…")
            case .loaded(let fetchedAt, let offline):
                StatusRow(
                    state: offline ? .warning : .done,
                    title: "\(store.events.count) Kieztag dates",
                    detail: offline
                        ? "bsr.de unreachable, showing the page saved \(fetchedAt.formatted(.relative(presentation: .named)))"
                        : "Updated \(fetchedAt.formatted(date: .omitted, time: .shortened))"
                )
            case .failed(let message):
                StatusRow(state: .warning, title: "No Kieztag dates", detail: message + " Pull down to retry.")
            }

            if case .loaded = store.page {
                venueStatus(results)
            }

            if let results, !results.checked.isEmpty {
                let done = results.checked.count - results.checking
                if results.checking > 0 {
                    StatusRow(
                        state: .running, title: "Checking commutes… \(done) of \(results.checked.count)",
                        progress: Double(done) / Double(results.checked.count)
                    )
                } else if results.failedChecks > 0 {
                    StatusRow(
                        state: .warning, title: "\(results.failedChecks) of \(results.checked.count) commutes couldn't be checked",
                        detail: "BVG didn't answer. Pull down to retry."
                    )
                } else if store.isLocating || !results.pending.isEmpty {
                    StatusRow(
                        state: .waiting, title: "Commutes checked for \(results.checked.count) so far",
                        detail: "Nearer Kieztage may still turn up while venues are located."
                    )
                } else {
                    StatusRow(state: .done, title: "Commutes checked for the \(results.checked.count) nearest")
                }
            }
        }
    }

    @ViewBuilder
    private func venueStatus(_ results: KieztagResults?) -> some View {
        let total = store.locatedThisRun + store.toLocate.count
        if let error = store.locateError {
            StatusRow(
                state: .warning, title: "\(store.toLocate.count) venues not located yet",
                detail: "Lookup failed (\(error)). Pull down to retry; those Kieztage are missing below."
            )
        } else if store.isLocating {
            StatusRow(
                state: .running, title: "Locating new venues… \(store.locatedThisRun) of \(total)",
                detail: "About \(store.toLocate.count) s left. Results fill in as venues are found.",
                progress: Double(store.locatedThisRun) / Double(max(total, 1))
            )
        } else if let results, !results.notFound.isEmpty {
            StatusRow(state: .warning, title: "\(results.notFound.count) venues couldn't be located", detail: "Listed at the bottom.")
        } else {
            StatusRow(state: .done, title: "All venues located")
        }
    }

    // MARK: Results

    @ViewBuilder
    private func resultSections(_ results: KieztagResults, origin: TransitPlace) -> some View {
        if results.checked.isEmpty, results.pending.isEmpty, case .loaded = store.page {
            Section {
                Text("No upcoming Kieztage in this timeframe.").foregroundStyle(.secondary)
            }
        }

        if !results.checked.isEmpty {
            Section {
                KieztagMap(origin: origin, results: results, selected: $selected, camera: $camera)
                    .frame(height: 260)
                    .listRowInsets(EdgeInsets())
                ForEach(Array(results.checked.enumerated()), id: \.element.id) { index, result in
                    KieztagRow(rank: index + 1, result: result, origin: origin, isSelected: selected == result.id) {
                        withAnimation {
                            selected = selected == result.id ? nil : result.id
                            if selected != nil {
                                camera = .region(MKCoordinateRegion(
                                    center: result.location.coordinate,
                                    latitudinalMeters: 1500, longitudinalMeters: 1500
                                ))
                            }
                        }
                    }
                }
            } header: {
                Text("Quickest to reach from \(origin.name)")
            } footer: {
                if results.checking > 0 || !results.pending.isEmpty {
                    Label("Still loading: the order may change.", systemImage: "hourglass")
                } else {
                    Text("Walking counts when it's faster than BVG. Walk and bike times are estimates from distance. "
                        + "Venues can change at short notice; check bsr.de before you go.")
                }
            }
        }

        if !results.pending.isEmpty {
            Section {
                ForEach(results.pending) { kieztag in
                    HStack {
                        KieztagSummary(kieztag: kieztag)
                        Spacer()
                        ProgressView()
                    }
                    .foregroundStyle(.secondary)
                }
            } header: {
                Text("Still being located")
            } footer: {
                Text("These join the ranking once their venue is found.")
            }
        }

        if !results.further.isEmpty {
            Section("Further away (commute not checked)") {
                ForEach(results.further) { result in
                    HStack {
                        KieztagSummary(kieztag: result.kieztag)
                        Spacer()
                        Text(result.km, format: .number.precision(.fractionLength(1))).monospacedDigit() + Text(" km")
                    }
                    .foregroundStyle(.secondary)
                }
            }
        }

        if !results.cancelled.isEmpty {
            Section("Cancelled") {
                ForEach(results.cancelled) { KieztagSummary(kieztag: $0).strikethrough().foregroundStyle(.secondary) }
            }
        }

        if !results.notFound.isEmpty {
            Section {
                ForEach(results.notFound) { KieztagSummary(kieztag: $0).foregroundStyle(.secondary) }
            } header: {
                Text("Venue not found")
            } footer: {
                Text("Neither OpenStreetMap nor BVG knows these addresses, so they can't be ranked.")
            }
        }

        Section {
            Link(destination: KieztagPage.url) { Label("All Kieztage on bsr.de", systemImage: "safari") }
        }
    }
}

// MARK: - Rows

private struct StatusRow: View {
    enum State { case running, waiting, done, warning }

    let state: State
    let title: String
    var detail: String?
    var progress: Double?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                switch state {
                case .running: ProgressView()
                case .waiting: Image(systemName: "hourglass").foregroundStyle(.secondary)
                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case .warning: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            }
            .frame(width: 22)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline)
                if let progress {
                    ProgressView(value: progress)
                }
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct KieztagRow: View {
    let rank: Int
    let result: KieztagResult
    let origin: TransitPlace
    let isSelected: Bool
    let select: () -> Void

    private var kieztag: Kieztag { result.kieztag }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: select) {
                HStack(alignment: .top, spacing: 12) {
                    RankBadge(rank: rank, dimmed: result.minutes == nil)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("\(kieztag.dayLabel) · \(kieztag.start)–\(kieztag.end)").font(.headline)
                            if result.isToday { Badge(text: "today", color: .green) }
                            if kieztag.moved { Badge(text: "moved", color: .orange) }
                        }
                        Text(kieztag.venue).font(.subheadline)
                        Text("\(kieztag.area) \(kieztag.plz) · \(kieztag.district) · \(result.km, format: .number.precision(.fractionLength(1))) km")
                            .font(.caption).foregroundStyle(.secondary)
                        if !kieztag.notes.isEmpty {
                            Text(kieztag.notes).font(.caption).foregroundStyle(.orange)
                        }
                    }
                    Spacer(minLength: 8)
                    commute
                }
            }
            .tint(.primary)

            if isSelected {
                HStack {
                    Link(destination: directionsURL) { Label("Directions", systemImage: "arrow.triangle.turn.up.right.diamond") }
                    Spacer()
                    Text("Located as \(result.location.label)")
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                }
                .buttonStyle(.borderless)
                .font(.subheadline)
            }
        }
    }

    @ViewBuilder
    private var commute: some View {
        VStack(alignment: .trailing, spacing: 3) {
            switch result.journey {
            case .loading?, nil:
                ProgressView()
                Text("checking").font(.caption2).foregroundStyle(.secondary)
            case .failed?:
                Image(systemName: "wifi.exclamationmark").foregroundStyle(.orange)
                Text("couldn't check").font(.caption2).foregroundStyle(.secondary)
            case .done?:
                if let minutes = result.minutes {
                    Text("\(minutes) min").font(.title3.bold()).monospacedDigit()
                }
                Text(result.isWalk ? "on foot" : result.transit?.lines.joined(separator: " → ") ?? "")
                    .font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
                Text(alternatives).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    /// The modes not shown above: "BVG 18 · 🚲 9 min" or "🚶 35 · 🚲 9 min".
    private var alternatives: String {
        var parts: [String] = []
        if result.isWalk {
            if let transit = result.transitMinutes { parts.append("BVG \(transit)") }
        } else {
            parts.append("🚶 \(result.walkMinutes)")
        }
        parts.append("🚲 \(result.bikeMinutes) min")
        return parts.joined(separator: " · ")
    }

    private var directionsURL: URL {
        var components = URLComponents(string: "https://maps.apple.com/")!
        components.queryItems = [
            URLQueryItem(name: "saddr", value: "\(origin.latitude),\(origin.longitude)"),
            URLQueryItem(name: "daddr", value: "\(result.location.latitude),\(result.location.longitude)"),
            URLQueryItem(name: "dirflg", value: result.isWalk ? "w" : "r"),
        ]
        return components.url!
    }
}

/// Date, time and venue on one line, for the lists without a commute.
private struct KieztagSummary: View {
    let kieztag: Kieztag

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(kieztag.dayLabel) · \(kieztag.start)–\(kieztag.end)").font(.subheadline)
            Text("\(kieztag.venue) (\(kieztag.area))").font(.caption).lineLimit(2)
        }
    }
}

private struct RankBadge: View {
    let rank: Int
    let dimmed: Bool

    var body: some View {
        Text("\(rank)")
            .font(.caption.bold())
            .foregroundStyle(.white)
            .frame(width: 26, height: 26)
            .background(dimmed ? Color.gray : .orange, in: .circle)
    }
}

private struct Badge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption2.bold())
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.15), in: .capsule)
            .foregroundStyle(color)
    }
}

// MARK: - Map

private struct KieztagMap: View {
    let origin: TransitPlace
    let results: KieztagResults
    @Binding var selected: String?
    @Binding var camera: MapCameraPosition

    var body: some View {
        Map(position: $camera) {
            Annotation("You", coordinate: CLLocationCoordinate2D(latitude: origin.latitude, longitude: origin.longitude)) {
                Circle().fill(.blue).stroke(.white, lineWidth: 2).frame(width: 16, height: 16)
            }
            ForEach(results.further) { result in
                Annotation("", coordinate: result.location.coordinate) {
                    Circle().fill(.gray.opacity(0.6)).frame(width: 8, height: 8)
                }
            }
            ForEach(Array(results.checked.enumerated()), id: \.element.id) { index, result in
                Annotation(result.kieztag.dayLabel, coordinate: result.location.coordinate) {
                    RankBadge(rank: index + 1, dimmed: result.minutes == nil)
                        .overlay(Circle().stroke(.white, lineWidth: 2))
                        .scaleEffect(selected == result.id ? 1.3 : 1)
                        .onTapGesture { selected = result.id }
                }
            }
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
    }
}

private extension KieztagLocation {
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}

private extension Kieztag {
    /// "Sat 12 Dec", in Berlin time.
    var dayLabel: String {
        var style = Date.FormatStyle.dateTime.weekday(.abbreviated).day().month(.abbreviated)
        style.timeZone = Kieztag.berlin
        return startsAt.formatted(style)
    }
}
