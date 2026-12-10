import Foundation
import Testing
@testable import Shelf

private func stop(_ id: String, _ lat: Double = 52.5, _ lon: Double = 13.4, products: [String: Bool] = [:]) -> Stop {
    Stop(id: id, name: "Stop \(id)", latitude: lat, longitude: lon, products: products)
}

@Suite("BVG helpers")
struct BVGHelperTests {
    @Test func hubScoreCountsServedModes() {
        #expect(stop("a", products: ["subway": true, "bus": true, "tram": false]).hubScore == 2)
        #expect(stop("b").hubScore == 0)
    }

    @Test func centroidIsTheMeanPosition() {
        let c = centroid(of: [stop("a", 52.0, 13.0), stop("b", 53.0, 14.0), stop("c", 52.5, 13.0)])
        #expect(abs(c.lat - 52.5) < 1e-9)
        #expect(abs(c.lon - 13.333333333) < 1e-6)
    }

    @Test func uniqueKeepsTheFirstOfEachID() {
        let stops = [stop("a", 1, 1), stop("b"), stop("a", 2, 2), stop("c"), stop("b")]
        let result = unique(stops)
        #expect(result.map(\.id) == ["a", "b", "c"])
        #expect(result[0].latitude == 1)
    }

    @Test func everyStrategyHasADistinctName() {
        let names = MeetingStrategies.all.map(\.name)
        #expect(names.count == 7)
        #expect(Set(names).count == names.count)
        #expect(MeetingStrategies.all.allSatisfy { !$0.summary.isEmpty })
    }

    @Test func scoreWorstAndTotal() {
        let score = MeetScore(stop: stop("a"), minutes: [12, 30, 18])
        #expect(score.worst == 30)
        #expect(score.total == 60)
        #expect(MeetScore(stop: stop("b"), minutes: []).worst == 0)
    }

    @MainActor @Test func fairerComparesWorstTripThenTotal() {
        let balanced = MeetScore(stop: stop("a"), minutes: [20, 20, 20])  // worst 20, total 60
        let lopsided = MeetScore(stop: stop("b"), minutes: [5, 5, 25])    // worst 25, total 35
        let tied = MeetScore(stop: stop("c"), minutes: [10, 20, 20])      // worst 20, total 50
        #expect(MeetSearch.fairer(balanced, lopsided))
        #expect(!MeetSearch.fairer(lopsided, balanced))
        #expect(MeetSearch.fairer(tied, balanced))
        #expect(!MeetSearch.fairer(balanced, balanced))
        let ranked = [lopsided, balanced, tied].sorted(by: MeetSearch.fairer)
        #expect(ranked.map(\.id) == ["c", "a", "b"])
    }
}

@Suite("BVG API responses")
struct BVGResponseTests {
    private func places(_ json: String) throws -> [Place] {
        try JSONDecoder().decode([Place].self, from: Data(json.utf8))
    }

    @Test func stopWithPlatformSuffix() throws {
        let place = try #require(try places("""
        [{"type": "stop", "id": "900017101", "name": "U Mehringdamm (Berlin) [Pos 7 Endstelle]",
          "location": {"type": "location", "id": "900017101", "latitude": 52.493575, "longitude": 13.388148},
          "products": {"suburban": false, "subway": true, "tram": true, "bus": true, "ferry": false}}]
        """).first)
        let stop = try #require(place.stop)
        #expect(stop.id == "900017101")
        #expect(stop.name == "U Mehringdamm")
        #expect(stop.hubScore == 3)
        let meet = try #require(place.transitPlace)
        #expect(meet.kind == .stop)
        #expect(meet.stopID == "900017101")
        #expect(meet.detail == "U · Tram · Bus")
        #expect(meet.latitude == 52.493575)
    }

    @Test func stopWithoutProductsHasNoDetail() throws {
        let place = try #require(try places("""
        [{"type": "stop", "id": "1", "name": "Somewhere", "location": {"latitude": 52.5, "longitude": 13.4}}]
        """).first)
        #expect(place.transitPlace?.detail == nil)
        #expect(place.stop?.products == [:])
    }

    @Test func addressSplitsAtTheFirstComma() throws {
        let place = try #require(try places("""
        [{"type": "location", "address": "Eresburgstraße 5, Berlin-Tempelhof", "latitude": 52.47, "longitude": 13.37}]
        """).first)
        #expect(place.stop == nil)
        let meet = try #require(place.transitPlace)
        #expect(meet.kind == .address)
        #expect(meet.stopID == nil)
        #expect(meet.name == "Eresburgstraße 5")
        #expect(meet.detail == "Berlin-Tempelhof")
    }

    @Test func pointOfInterest() throws {
        let place = try #require(try places("""
        [{"type": "location", "poi": true, "id": "9980", "name": "Tempelhofer Feld, 12099 Berlin-Tempelhof, Park",
          "latitude": 52.473, "longitude": 13.401}]
        """).first)
        #expect(place.transitPlace?.kind == .poi)
        #expect(place.transitPlace?.name == "Tempelhofer Feld")
        #expect(place.transitPlace?.detail == "12099 Berlin-Tempelhof, Park")
    }

    @Test func placesWithoutCoordinatesOrNameAreDropped() throws {
        let results = try places("""
        [{"type": "location", "address": "Nowhere 1"},
         {"type": "location", "latitude": 52.0, "longitude": 13.0},
         {"type": "stop", "id": "x", "name": "No location"}]
        """)
        #expect(results.allSatisfy { $0.transitPlace == nil })
    }

    @Test func journeyMinutesSpanFirstDepartureToLastArrival() throws {
        let response = try JSONDecoder().decode(JourneysResponse.self, from: Data("""
        {"journeys": [
          {"legs": [
            {"plannedDeparture": "2026-12-09T10:00:00+01:00", "departure": "2026-12-09T10:03:00+01:00"},
            {"plannedArrival": "2026-12-09T10:42:00+01:00", "arrival": "2026-12-09T10:50:00+01:00"}
          ]},
          {"legs": [{"plannedDeparture": "2026-12-09T10:10:00+01:00", "plannedArrival": "2026-12-09T10:20:00+01:00"}]}
        ]}
        """.utf8))
        #expect(response.minutes == 42)
    }

    @Test func journeyFallsBackToRealtimeTimes() throws {
        let response = try JSONDecoder().decode(JourneysResponse.self, from: Data("""
        {"journeys": [{"legs": [{"departure": "2026-12-09T10:00:00Z", "arrival": "2026-12-09T10:15:30Z"}]}]}
        """.utf8))
        #expect(response.minutes == 15.5)
    }

    @Test(arguments: [
        #"{}"#,
        #"{"journeys": []}"#,
        #"{"journeys": [{"legs": []}]}"#,
        #"{"journeys": [{"legs": [{"plannedDeparture": "soon", "plannedArrival": "later"}]}]}"#,
    ])
    func noUsableJourneyIsNil(_ json: String) throws {
        #expect(try JSONDecoder().decode(JourneysResponse.self, from: Data(json.utf8)).minutes == nil)
    }

    @Test func errorMessages() {
        #expect(BVGError.notFound("Xyz").errorDescription == "Nothing found for “Xyz”.")
        #expect(BVGError.noRoute.errorDescription == "No connection found.")
        #expect(BVGError.http(503).errorDescription == "BVG server error (503).")
    }
}

@Suite("BVG HTTP")
struct BVGHTTPTests {
    static let noRoute = #"{"isHafasError":true,"isCausedByServer":false,"message":"no route"}"#

    @Test func noRouteIsAnAnswerNotAnOutage() async throws {
        let fake = FakeHTTP([.status(500, body: Self.noRoute), .status(200, body: "{}")])
        var client = BVGClient()
        client.http = fake.client(client.http.retry)
        #expect(try await client.journeyMinutes(from: "1", to: "2", departure: .now) == nil)
        #expect(fake.requests.count == 1)
    }

    @Test func outagesAreRetried() async throws {
        let fake = FakeHTTP([.status(503), .status(429), .status(200, body: "[]")])
        var client = BVGClient()
        client.http = fake.client(client.http.retry)
        #expect(try await client.nearby(latitude: 52.5, longitude: 13.4).isEmpty)
        #expect(fake.waits == [.seconds(1), .seconds(2)])
    }

    @Test func aServerCausedHafasErrorIsRetried() async throws {
        let body = #"{"isHafasError":true,"isCausedByServer":true}"#
        let fake = FakeHTTP([.status(503, body: body), .status(200, body: "[]")])
        var client = BVGClient()
        client.http = fake.client(client.http.retry)
        #expect(try await client.nearby(latitude: 52.5, longitude: 13.4).isEmpty)
        #expect(fake.requests.count == 2)
    }

    @Test func otherFailuresKeepTheirStatus() async {
        var client = BVGClient()
        client.http = FakeHTTP([.status(404)]).client(client.http.retry)
        await #expect(throws: BVGError.self) { try await client.nearby(latitude: 52.5, longitude: 13.4) }
    }
}
