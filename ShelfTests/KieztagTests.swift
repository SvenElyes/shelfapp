import Foundation
import Testing
@testable import Shelf

/// Expected values come from `programming/bvg/bsr.py`: the geocode cache is keyed on `query`, so the two must agree.
@Suite("KieztagPage")
struct KieztagPageTests {
    private static let today = DateComponents(year: 2026, month: 12, day: 9)

    @Test(arguments: [
        ("Ahrenshooper Str.\n12-16", "Ahrenshooper Str. 12"),
        ("Soldiner Str. ggü. 89", "Soldiner Str. 89"),
        ("Prinzenallee 39/ Soldiner Straße", "Prinzenallee 39"),
        ("Erich-Lodemann- Straße 4", "Erich-Lodemann-Straße 4"),
        ("Parkplatz\nMainzer Strasse 46 (Hof)", "Mainzer Strasse 46"),
        ("Wolffring 72, vor der Kirche", "Wolffring 72"),
        ("Hauptstraße Ecke Dominicusstraße", "Hauptstraße"),
    ])
    func geocodeQuery(_ venue: String, _ expected: String) {
        #expect(KieztagPage.geocodeQuery(venue) == expected)
    }

    @Test func movedVenueUsesTheLastAddress() {
        #expect(KieztagPage.geocodeQuery("Alte Str. 1\nNeue Str. 2", moved: true) == "Neue Str. 2")
        #expect(KieztagPage.geocodeQuery("Alte Str. 1\nNeue Str. 2") == "Alte Str. 1")
    }

    @Test func times() {
        #expect(KieztagPage.parseTimes("10:00 - 13:00 Uhr") == ("10:00", "13:00"))
        #expect(KieztagPage.parseTimes("9.30-13.0") == ("09:30", "13:00"))
        #expect(KieztagPage.parseTimes("ganztägig") == ("08:00", "18:00"))
    }

    @Test func days() {
        #expect(KieztagPage.parseDay("Sa, 12.12.2026", today: Self.today) == "2026-12-12")
        // Typo'd year: the one closest to today.
        #expect(KieztagPage.parseDay("24.10.206", today: Self.today) == "2026-10-24")
        #expect(KieztagPage.parseDay("05.01.27", today: Self.today) == "2027-01-05")
        #expect(KieztagPage.parseDay("31.02.2026", today: Self.today) == nil)
        #expect(KieztagPage.parseDay("tba", today: Self.today) == nil)
    }

    @Test func areaAndPostcode() {
        let (area, plz) = KieztagPage.parseArea("Neu-Hohen-\nschönhausen\n13051")
        #expect(area == "Neu-Hohenschönhausen")
        #expect(plz == "13051")
    }

    @Test func parsesDistrictTables() {
        let html = """
        <html><head><script>if (a < b) { x = "<td>"; }</script></head><body>
        <h2> Friedrichshain-<br>Kreuzberg </h2>
        <table>
          <tr><th>Datum</th><th>Uhrzeit</th><th>Ort</th><th>Venue</th><th>Hinweise</th></tr>
          <tr><td>Sa, 12.12.2026</td><td>10:00 - 13:00</td><td>Kreuzberg<br/>10961</td>
              <td><p>Wolffring&nbsp;72</p><p>vor&nbsp;der Kirche</p></td><td></td></tr>
          <tr><td>Fr, 11.12.2026</td><td>14:00-17:00</td><td>Kreuzberg 10965</td>
              <td>Bergmannstr. 1</td><td>F&auml;llt leider aus</td></tr>
        </table>
        <!-- <table><tr><td>01.01.2027</td></tr></table> -->
        </body></html>
        """
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Kieztag.berlin
        let events = KieztagPage.parse(html, today: calendar.date(from: Self.today)!)
        #expect(events.count == 2)
        // Sorted by day.
        #expect(events.map(\.day) == ["2026-12-11", "2026-12-12"])
        #expect(events[0].cancelled)
        #expect(events[0].district == "Friedrichshain-Kreuzberg")
        #expect(events[1].venue == "Wolffring 72, vor der Kirche")
        #expect(events[1].geoKey == "Wolffring 72|10961")
        #expect(events[1].area == "Kreuzberg")
        #expect(!events[1].cancelled)
    }

    @Test func decodesEntities() {
        #expect(KieztagPage.decodeEntities("Stra&szlig;e &amp; Platz &#228;&#xE4;") == "Straße & Platz ää")
        #expect(KieztagPage.decodeEntities("&unknown;") == "&unknown;")
    }
}

@Suite("Kieztag commute")
struct KieztagCommuteTests {
    private let kieztag = Kieztag(
        district: "Mitte", day: "2026-12-12", start: "10:00", end: "13:00", area: "Mitte", plz: "10117",
        venue: "Jerusalemer Straße", notes: "", cancelled: false, moved: false, query: "Jerusalemer Straße"
    )
    private let location = KieztagLocation(latitude: 52.51, longitude: 13.39, label: "")

    @Test func walkingWinsWhenFaster() {
        let journey = TransitJourney(minutes: 20, lines: ["U6"])
        let result = KieztagResult(kieztag: kieztag, location: location, km: 1, journey: .done(journey), now: .now)
        #expect(result.walkMinutes == 16)  // 1 km × 1.3 at 4.8 km/h
        #expect(result.isWalk)
        #expect(result.minutes == 16)
    }

    @Test func transitWinsWhenFaster() {
        let journey = TransitJourney(minutes: 12, lines: ["U6"])
        let result = KieztagResult(kieztag: kieztag, location: location, km: 5, journey: .done(journey), now: .now)
        #expect(!result.isWalk)
        #expect(result.minutes == 12)
    }

    @Test func noConnectionFallsBackToWalking() {
        let result = KieztagResult(kieztag: kieztag, location: location, km: 2, journey: .done(nil), now: .now)
        #expect(result.isWalk)
        #expect(result.minutes == result.walkMinutes)
    }

    @Test func uncheckedHasNoMinutes() {
        #expect(KieztagResult(kieztag: kieztag, location: location, km: 2, journey: .loading, now: .now).minutes == nil)
        #expect(KieztagResult(kieztag: kieztag, location: location, km: 2, journey: .failed, now: .now).minutes == nil)
    }
}
