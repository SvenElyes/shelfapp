import Foundation
import SwiftData
import Testing
@testable import Shelf

/// Opening the SwiftData stores: versioned schemas read stores saved before versioning, and a store that can't be
/// opened is set aside (never deleted) instead of crashing the app.
@MainActor
@Suite("Opening stores", .serialized)
struct StoreOpenerTests {
    private let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "Store Opener Tests \(UUID().uuidString)")  // a space, like "Application Support"
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func files() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).sorted()
    }

    private func openRun(_ url: URL) -> ModelContainer {
        let schema = Schema(versionedSchema: RunSchemaV1.self)
        return StoreOpener.open(ModelConfiguration("Test", schema: schema, url: url), title: "test runs",
                                schema: schema, migrationPlan: RunMigrationPlan.self)
    }

    /// The phone's stores were created without a version. Opening them with V1 must keep everything.
    @Test func storeSavedBeforeVersioningStillOpens() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "Test.store")
        let start = Date(timeIntervalSince1970: 1_796_810_400)
        do {
            // How RunModule opened the store until December 2026.
            let old = try ModelContainer(for: RunPlan.self, RunRecord.self, configurations: ModelConfiguration(url: url))
            old.mainContext.insert(RunPlan(name: "Intervals", steps: [.run(meters: 800, pace: 330), .rest()]))
            old.mainContext.insert(RunRecord(
                date: start, endDate: start.addingTimeInterval(600), duration: 600, distance: 2000,
                avgHeartRate: 150, maxHeartRate: 170, planName: nil, targetPace: 330,
                details: RunDetails(splits: [RunSplit(seconds: 300)])
            ))
            try old.mainContext.save()
        }

        let container = openRun(url)
        let plans = try container.mainContext.fetch(FetchDescriptor<RunPlan>())
        let runs = try container.mainContext.fetch(FetchDescriptor<RunRecord>())
        #expect(plans.map(\.name) == ["Intervals"])
        #expect(plans.first?.steps.count == 2)
        #expect(runs.first?.distance == 2000)
        #expect(runs.first?.details.splits.count == 1)
        #expect(try !files().contains { $0.contains(".broken-") })
    }

    @Test func unopenableStoreIsSetAsideAndAFreshOneOpens() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "Test.store")
        let garbage = Data(repeating: 0x42, count: 4096)
        try garbage.write(to: url)

        let container = openRun(url)

        // The fresh store works.
        container.mainContext.insert(RunPlan(name: "New", steps: [.run()]))
        try container.mainContext.save()
        #expect(try container.mainContext.fetchCount(FetchDescriptor<RunPlan>()) == 1)
        // The old file is kept, byte for byte.
        let kept = try files().filter { $0.hasPrefix("Test.broken-") && $0.hasSuffix(".store") }
        #expect(kept.count == 1)
        #expect(try Data(contentsOf: folder.appending(path: kept[0])) == garbage)
        // And the user hears about it.
        #expect(StorageNotices.shared.pending.contains { $0.contains(kept[0]) })
        StorageNotices.shared.dismissFirst()
    }

    @Test func settingAsideMovesEveryFileOfTheStore() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["Run.store", "Run.store-shm", "Run.store-wal", "Lift.store"] {
            try Data(name.utf8).write(to: folder.appending(path: name))
        }
        try FileManager.default.createDirectory(at: folder.appending(path: ".Run_SUPPORT/_EXTERNAL_DATA"), withIntermediateDirectories: true)

        let date = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 13, minute: 45, second: 2))!
        let kept = StoreOpener.setAside(folder.appending(path: "Run.store"), at: date)

        #expect(kept == "Run.broken-2026-12-10-134502.store")
        #expect(try files() == [
            ".Run.broken-2026-12-10-134502_SUPPORT", "Lift.store",
            "Run.broken-2026-12-10-134502.store", "Run.broken-2026-12-10-134502.store-shm", "Run.broken-2026-12-10-134502.store-wal",
        ])
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: ".Run.broken-2026-12-10-134502_SUPPORT/_EXTERNAL_DATA").path(percentEncoded: false)))
    }
}
