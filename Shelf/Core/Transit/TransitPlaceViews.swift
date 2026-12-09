import SwiftUI

extension TransitPlace.Kind {
    /// SF Symbol for a stop, an address or a place.
    var icon: String {
        switch self {
        case .stop: "tram.fill"
        case .address: "house.fill"
        case .poi: "mappin"
        }
    }
}

/// One `/locations` suggestion under a place field: kind icon, name, and the detail line (lines served or district).
struct TransitSuggestionRow: View {
    let place: TransitPlace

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
    }
}

extension BVGClient {
    /// Suggestions for text being typed, after a short pause in typing. Nil when cancelled by the next keystroke or when the lookup failed,
    /// so callers can keep showing the previous suggestions. Call it from a `.task(id:)` keyed on the text.
    func suggestions(for text: String) async -> [TransitPlace]? {
        guard (try? await Task.sleep(for: .milliseconds(250))) != nil else { return nil }
        return try? await search(text)
    }
}
