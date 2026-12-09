import SwiftUI

/// Older films playing in Berlin (original language) that are on your Letterboxd watchlist.
/// A Swift port of the sibling `programming/cinema_oldmovies/` project.
struct RereleasesModule: AppModule {
    let id = "rereleases"
    let name = "Rereleases"
    let icon = "film"
    let tint = Color.purple

    var rootView: AnyView { AnyView(RereleasesView()) }
}

struct RereleasesView: View {
    @AppStorage(RereleasesStore.usernameKey) private var username = ""
    @State private var usernameDraft = ""
    private let store = RereleasesStore.shared

    var body: some View {
        List {
            if let error = store.error {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
            }

            if let listings = store.listings, !username.isEmpty {
                Section {
                    if listings.matches.isEmpty {
                        Text("No older watchlist films playing right now.").foregroundStyle(.secondary)
                    }
                    ForEach(listings.matches) { FilmRow(film: $0) }
                } header: {
                    Text("On your watchlist")
                } footer: {
                    Text(summary(listings))
                }

                if !listings.nowShowing.isEmpty {
                    Section {
                        ForEach(listings.nowShowing) { FilmRow(film: $0) }
                    } header: {
                        Text("Now showing")
                    } footer: {
                        Text("Other watchlist films playing today, any age.")
                    }
                }

                if !listings.comingUp.isEmpty {
                    Section {
                        ForEach(listings.comingUp) { FilmRow(film: $0) }
                    } header: {
                        Text("Coming up")
                    } footer: {
                        Text("Watchlist films starting later this week. The listings cover about 7 days.")
                    }
                }
            } else if store.isLoading {
                HStack {
                    ProgressView()
                    Text("Loading listings and watchlist…").foregroundStyle(.secondary).padding(.leading, 8)
                }
            }

            Section {
                TextField("Username", text: $usernameDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit { username = usernameDraft.trimmingCharacters(in: .whitespaces) }
            } header: {
                Text("Letterboxd")
            } footer: {
                Text("Your watchlist has to be public: on letterboxd.com, Settings → Privacy → Your Watchlist → visible to anyone.")
            }
        }
        .refreshable { await store.load(username: username, force: true) }
        .task(id: username) {
            usernameDraft = username
            await store.load(username: username)
        }
    }

    private func summary(_ listings: RereleaseListings) -> String {
        var lines = [
            "\(listings.totalShowing) films showing in Berlin (original language), \(listings.totalOld) of them older. "
                + "\(listings.watchlistCount) films on your watchlist.",
        ]
        if listings.watchlistCount == 0 {
            lines.append("Your watchlist looks empty. Is it public?")
        }
        if listings.isCachedFeed {
            let date = listings.scrapedAt?.formatted(.dateTime.weekday().day().month().hour().minute()) ?? "an earlier visit"
            lines.append("Couldn't reach ovberlin.online, so these are the listings from \(date).")
        }
        return lines.joined(separator: "\n")
    }
}

/// One film: poster, title and next showing; expands to every showtime and links.
private struct FilmRow: View {
    let film: RereleaseFilm
    @State private var isExpanded = false

    var body: some View {
        let now = Date.now
        DisclosureGroup(isExpanded: $isExpanded) {
            ForEach(Array(film.showtimes.enumerated()), id: \.offset) { _, showtime in
                HStack {
                    Text(day(showtime))
                    Text(showtime.time).monospacedDigit()
                    Spacer()
                    Text(showtime.cinema ?? "").foregroundStyle(.secondary).lineLimit(1)
                }
                .font(.subheadline)
                .opacity(showtime.isPast(now) ? 0.4 : 1)
            }
            if let url = film.infoURL {
                Link("More info", destination: url)
            }
            if let url = film.watchlistFilm.url {
                Link("Open on Letterboxd", destination: url)
            }
        } label: {
            HStack(spacing: 12) {
                AsyncImage(url: film.posterURL) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color.secondary.opacity(0.15)
                }
                .frame(width: 40, height: 60)
                .clipShape(.rect(cornerRadius: 4))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(film.title).font(.headline)
                        if let year = film.year {
                            Text(String(year)).foregroundStyle(.secondary)
                        }
                    }
                    if film.yearUnverified {
                        Text("Year from Letterboxd")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if film.watchlistFilm.title.lowercased() != film.title.lowercased() {
                        Text("On your watchlist as \(film.watchlistFilm.title)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(meta(now: now))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    /// "3 showings · Babylon, Delphi +1 · next Wed 29 Oct 20:00"
    private func meta(now: Date) -> String {
        let count = film.showtimes.count
        var parts = [count == 1 ? "1 showing" : "\(count) showings"]
        let cinemas = Set(film.showtimes.compactMap(\.cinema)).sorted()
        if !cinemas.isEmpty {
            parts.append(cinemas.prefix(2).joined(separator: ", ") + (cinemas.count > 2 ? " +\(cinemas.count - 2)" : ""))
        }
        if let next = film.showtimes.first(where: { !$0.isPast(now) }) {
            parts.append("next \(day(next)) \(next.time)")
        }
        return parts.joined(separator: " · ")
    }

    private func day(_ showtime: Showtime) -> String {
        showtime.day?.formatted(.dateTime.weekday().day().month()) ?? showtime.date
    }
}
