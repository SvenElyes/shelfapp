import SwiftUI

/// Finds the fairest BVG stop for a group to meet at, comparing several ways of picking candidate stops.
struct BVGModule: AppModule {
    let id = "bvg"
    let name = "Meet"
    let icon = "tram.fill"
    let tint = Color(red: 0.95, green: 0.72, blue: 0)

    var rootView: AnyView { AnyView(MeetView()) }
}

struct MeetView: View {
    /// The field being typed in and its text; changing it restarts the suggestion lookup.
    private struct SuggestionQuery: Equatable {
        let personID: UUID
        let text: String
    }

    @AppStorage("bvg.people") private var savedPeople = Data()
    /// Plain-text starts saved by the first version of this screen.
    @AppStorage("bvg.starts") private var legacyStarts = ""
    @AppStorage("bvg.radius") private var radius = 2000
    @AppStorage("bvg.results") private var results = 30
    @State private var people = [MeetStart(), MeetStart()]
    @State private var suggestions: [MeetPlace] = []
    @State private var suggestionsFor: UUID?
    @FocusState private var focused: UUID?
    @State private var leaveNow = true
    @State private var departure = Date.now
    @State private var request: MeetRequest?

    private let client = BVGClient()

    private var filled: [MeetStart] {
        people.compactMap { person in
            var person = person
            person.text = person.text.trimmingCharacters(in: .whitespaces)
            return person.text.isEmpty ? nil : person
        }
    }

    private var suggestionQuery: SuggestionQuery? {
        guard let id = focused, let person = people.first(where: { $0.id == id }), person.place == nil else { return nil }
        let text = person.text.trimmingCharacters(in: .whitespaces)
        return text.count >= 2 ? SuggestionQuery(personID: id, text: text) : nil
    }

    var body: some View {
        Form {
            Section {
                ForEach($people) { $person in
                    PersonRow(person: $person, focused: $focused, canRemove: people.count > 2) {
                        people.removeAll { $0.id == person.id }
                    }
                    if suggestionsFor == person.id, focused == person.id, person.place == nil {
                        ForEach(suggestions, id: \.self) { place in
                            Button { pick(place, for: person.id) } label: { SuggestionRow(place: place) }
                                .tint(.primary)
                        }
                    }
                }
                if people.count < 6 {
                    Button("Add person", systemImage: "person.badge.plus") {
                        let person = MeetStart()
                        people.append(person)
                        focused = person.id
                    }
                }
            } header: {
                Text("Who's coming")
            } footer: {
                Text("Type a stop, address or place and pick a suggestion to be sure it's the right one. Unpicked text (?) uses the best match.")
            }

            Section("When") {
                Toggle("Leave now", isOn: $leaveNow)
                if !leaveNow {
                    DatePicker("Leave at", selection: $departure)
                }
            }

            Section {
                Stepper(value: $radius, in: 500...5000, step: 500) {
                    LabeledContent("Search radius", value: "\(radius) m")
                }
                Stepper(value: $results, in: 10...50, step: 5) {
                    LabeledContent("Stops per lookup", value: "\(results)")
                }
            } header: {
                Text("Search")
            } footer: {
                Text("All 7 strategies run and are compared. More stops find better meeting points but take longer.")
            }

            Section {
                Button("Find meeting point", systemImage: "magnifyingglass") {
                    focused = nil
                    request = MeetRequest(people: filled, departure: leaveNow ? .now : departure, radius: radius, results: results)
                }
                .disabled(filled.count < 2)
            }
        }
        .navigationDestination(item: $request) { MeetResultsView(request: $0) }
        .task(id: suggestionQuery) {
            guard let query = suggestionQuery else {
                suggestions = []
                return
            }
            // Wait for a pause in typing; a new keystroke cancels this task.
            guard (try? await Task.sleep(for: .milliseconds(250))) != nil,
                  let found = try? await client.search(query.text)
            else { return }
            suggestions = found
            suggestionsFor = query.personID
        }
        .onAppear(perform: load)        .onChange(of: people) { savedPeople = (try? JSONEncoder().encode(people)) ?? Data() }
    }

    private func pick(_ place: MeetPlace, for id: UUID) {
        guard let i = people.firstIndex(where: { $0.id == id }) else { return }
        people[i].text = place.name
        people[i].place = place
        suggestions = []
        focused = people.first { $0.text.isEmpty }?.id
    }

    private func load() {
        if let saved = try? JSONDecoder().decode([MeetStart].self, from: savedPeople) {
            if saved.count >= 2, saved != people { people = saved }
            return
        }
        let texts = legacyStarts.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if texts.count >= 2 { people = texts.map { MeetStart(text: $0) } }
    }
}

private struct PersonRow: View {
    @Binding var person: MeetStart
    var focused: FocusState<UUID?>.Binding
    let canRemove: Bool
    let remove: () -> Void

    var body: some View {
        HStack {
            status.frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                TextField("Stop, address or place", text: $person.text)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .focused(focused, equals: person.id)
                if let detail = person.place?.detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            if canRemove {
                Button("Remove", systemImage: "minus.circle.fill", action: remove)
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.red)
                    .buttonStyle(.borderless)
            }
        }
        // Typing over a picked suggestion means it's no longer confirmed.
        .onChange(of: person.text) {
            if person.text != person.place?.name { person.place = nil }
        }
    }

    /// Green once a suggestion is picked, orange "?" for unconfirmed text.
    @ViewBuilder
    private var status: some View {
        if let place = person.place {
            Image(systemName: place.kind.icon).foregroundStyle(.green)
        } else if person.text.isEmpty {
            Image(systemName: "person").foregroundStyle(.secondary)
        } else {
            Image(systemName: "questionmark.circle").foregroundStyle(.orange)
        }
    }
}

private struct SuggestionRow: View {
    let place: MeetPlace

    var body: some View {
        HStack {
            Image(systemName: place.kind.icon)
                .foregroundStyle(.secondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(place.name)
                if let detail = place.detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.leading, 24)
    }
}

private extension MeetPlace.Kind {
    var icon: String {
        switch self {
        case .stop: "tram.fill"
        case .address: "house.fill"
        case .poi: "mappin"
        }
    }
}
