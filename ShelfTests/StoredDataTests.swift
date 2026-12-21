import Foundation
import Testing
@testable import Shelf

/// Data saved on the phone, in the exact format it was written (December 2026). Each test reads it with today's types.
///
/// If one of these fails after a change, data already saved on the phone would no longer load. The rule:
/// - A field added later must be optional (`var cadence: Int?`), so old data without it reads as nil.
///   A default value (`var cadence = 170`) is NOT enough: Swift's automatic decoding still requires the key.
/// - Don't rename or remove fields, or rename or remove enum cases (`run`, `rest`, …): old data still uses the old names.
/// Never edit the JSON below to make a test pass; it stands for what's already on the phone.
@Suite("Stored data still loads")
struct StoredDataTests {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    // MARK: Run (JSON inside the Run store)

    @Test func planSteps() throws {
        // A run step with a pace, a run step without one (no "targetPace" key), and a rest.
        let steps = try decode([PlanStep].self, """
            [{"id":"5C0E6C1F-6B7E-4D53-9C55-2B1D7C1C0A01","kind":"run","meters":800,"targetPace":330,"restSeconds":120},
             {"id":"5C0E6C1F-6B7E-4D53-9C55-2B1D7C1C0A02","kind":"run","meters":2000,"restSeconds":120},
             {"id":"5C0E6C1F-6B7E-4D53-9C55-2B1D7C1C0A03","kind":"rest","meters":1000,"targetPace":360,"restSeconds":90}]
            """)
        #expect(steps.map(\.kind) == [.run, .run, .rest])
        #expect(steps[0].meters == 800 && steps[0].targetPace == 330)
        #expect(steps[1].targetPace == nil)
        #expect(steps[2].restSeconds == 90)
    }

    @Test func runDetails() throws {
        // Dates are seconds since 2001-01-01 (Swift's default). The first split has no "endedAt": runs from before it was recorded.
        let details = try decode(RunDetails.self, """
            {"splits":[{"seconds":331.5},
                       {"seconds":325.2,"avgHeartRate":151.3,"endedAt":786451200.5}],
             "steps":[{"step":{"id":"5C0E6C1F-6B7E-4D53-9C55-2B1D7C1C0A01","kind":"run","meters":800,"targetPace":330,"restSeconds":120},
                       "seconds":262.4,"meters":803.1,"avgHeartRate":160,"completed":true,
                       "startedAt":786450900,"endedAt":786451162.4},
                      {"step":{"id":"5C0E6C1F-6B7E-4D53-9C55-2B1D7C1C0A03","kind":"rest","meters":1000,"targetPace":360,"restSeconds":120},
                       "seconds":40,"meters":12,"completed":false}],
             "route":[{"lat":52.4754,"lon":13.3853},{"lat":52.4761,"lon":13.3870}]}
            """)
        #expect(details.splits.count == 2)
        #expect(details.splits[0].endedAt == nil)
        #expect(details.splits[1].avgHeartRate == 151.3)
        #expect(details.steps[0].completed && details.steps[0].step.targetPace == 330)
        #expect(details.steps[1].startedAt == nil && !details.steps[1].completed)
        #expect(details.route.count == 2 && details.route[1].lon == 13.3870)
    }

    // MARK: Lift (JSON inside the Lift store)

    @Test func liftWorkoutExercises() throws {
        let names = try decode([String].self, #"["Bench press","Overhead press","Dips"]"#)
        #expect(names == ["Bench press", "Overhead press", "Dips"])
    }

    @Test func liftSessionExercises() throws {
        let logs = try decode([ExerciseLog].self, """
            [{"id":"8A1D2C3B-0000-4000-8000-000000000001","name":"Bench press",
              "sets":[{"weight":60,"reps":8},{"weight":62.5,"reps":6}]},
             {"id":"8A1D2C3B-0000-4000-8000-000000000002","name":"Dips","sets":[{"weight":0,"reps":12}]},
             {"id":"8A1D2C3B-0000-4000-8000-000000000003","name":"Curls","sets":[]}]
            """)
        #expect(logs.map(\.name) == ["Bench press", "Dips", "Curls"])
        #expect(logs[0].sets == [LiftSet(weight: 60, reps: 8), LiftSet(weight: 62.5, reps: 6)])
        #expect(logs[2].sets.isEmpty)
    }

    @Test func liftTimedSets() throws {
        // Since December 2026: a timed set has "seconds" (and 0 reps); other sets have no "seconds" key.
        let logs = try decode([ExerciseLog].self, """
            [{"id":"8A1D2C3B-0000-4000-8000-000000000004","name":"Plank",
              "sets":[{"weight":0,"reps":0,"seconds":45},{"weight":0,"reps":0,"seconds":60}]},
             {"id":"8A1D2C3B-0000-4000-8000-000000000005","name":"Pull-ups","sets":[{"weight":0,"reps":8}]}]
            """)
        #expect(logs[0].sets.map(\.seconds) == [45, 60])
        #expect(logs[1].sets == [LiftSet(weight: 0, reps: 8)])
    }

    // MARK: Files in Documents / Application Support

    @Test func liftExerciseKinds() throws {
        let kinds = try decode([String: LiftExerciseKind].self, #"{"plank":"time","pull-ups":"reps","bench press":"weight"}"#)
        #expect(kinds == ["plank": .time, "pull-ups": .reps, "bench press": .weightReps])
    }

    @Test func assistantChat() throws {
        // A plain message, a check-in with a label, and a reply with tools and an email draft.
        let messages = try decode([ChatMessage].self, """
            [{"id":"2F4E0B8E-0000-4000-8000-000000000001","role":"user","text":"What's on today?","date":786450000,"drafts":[]},
             {"id":"2F4E0B8E-0000-4000-8000-000000000002","role":"user","text":"Evening check-in time.","label":"🔒 Evening check-in",
              "date":786450100,"drafts":[]},
             {"id":"2F4E0B8E-0000-4000-8000-000000000003","role":"assistant","text":"Draft is ready to review.","date":786450200,
              "drafts":[{"id":"2F4E0B8E-0000-4000-8000-000000000004","from":"me@example.com","to":["prof@example.com"],"cc":[],
                         "subject":"Thesis","body":"Hi,\\n…","sent":true}],
              "actions":["compose_email {\\"to\\":[\\"prof@example.com\\"]} → ok"]},
             {"id":"2F4E0B8E-0000-4000-8000-000000000005","role":"error","text":"Claude API error 529","date":786450300,"drafts":[]}]
            """)
        #expect(messages.map(\.role) == [.user, .user, .assistant, .error])
        #expect(messages[1].label == "🔒 Evening check-in")
        #expect(messages[2].drafts.first?.sent == true)
        #expect(messages[2].drafts.first?.to == ["prof@example.com"])
        #expect(messages[2].actions?.count == 1)
        #expect(messages[0].actions == nil)
    }

    @Test func coachChat() throws {
        let messages = try decode([CoachMessage].self, """
            [{"id":"3A5F1C9F-0000-4000-8000-000000000001","role":"user","text":"Plan next week","date":786450000},
             {"id":"3A5F1C9F-0000-4000-8000-000000000002","role":"coach","text":"Here's the plan.","date":786450100,
              "actions":["create_run_plan {} → ok"]},
             {"id":"3A5F1C9F-0000-4000-8000-000000000003","role":"error","text":"Timed out","date":786450200}]
            """)
        #expect(messages.map(\.role) == [.user, .coach, .error])
        #expect(messages[1].actions == ["create_run_plan {} → ok"])
    }

    @Test func shuffleQueues() throws {
        // One queue in its first pass, one that has already drawn the next pass ("upcoming").
        let queues = try decode([String: ShuffleQueue].self, """
            {"liked":{"sourceID":"liked","order":["spotify:track:a","spotify:track:b","spotify:track:c"],"position":1,"pass":1},
             "37i9dQZF1DX":{"sourceID":"37i9dQZF1DX","order":["spotify:track:x","spotify:track:y"],
                            "upcoming":["spotify:track:y","spotify:track:x"],"position":2,"pass":3}}
            """)
        #expect(queues["liked"]?.position == 1 && queues["liked"]?.upcoming == nil)
        #expect(queues["37i9dQZF1DX"]?.pass == 3)
        #expect(queues["37i9dQZF1DX"]?.upcoming == ["spotify:track:y", "spotify:track:x"])
    }
}
