import Foundation
import SwiftData
#if canImport(UIKit)
import UIKit
#endif

/// Opens a module's SwiftData store without ever crashing over saved data.
///
/// Each store has a versioned schema (`RunSchemaV1`, …) and a migration plan. When the model types change:
/// - Adding an optional property, or one with a default value, needs nothing: SwiftData migrates it on its own.
/// - Anything else (rename, type change, a new required property, splitting a model): copy the current model classes into
///   the V1 enum unchanged (they're the old shape), make the changes in a `…SchemaV2`, and add a `MigrationStage` to the plan.
///
/// If a store still can't be opened, its files are set aside as `<Name>.broken-<time>.store` (with their `-shm`/`-wal`
/// files and the hidden `.<Name>_SUPPORT` folder that holds large values), a fresh store is opened, and the user is told.
@MainActor
enum StoreOpener {
    static func open(_ name: String, title: String, schema: any VersionedSchema.Type,
                     migrationPlan: any SchemaMigrationPlan.Type) -> ModelContainer {
        let schema = Schema(versionedSchema: schema)
        return open(ModelConfiguration(name, schema: schema), title: title, schema: schema, migrationPlan: migrationPlan)
    }

    /// `title`: what the store holds, for the notice, e.g. "your runs and workout plans".
    static func open(_ configuration: ModelConfiguration, title: String, schema: Schema,
                     migrationPlan: any SchemaMigrationPlan.Type) -> ModelContainer {
        func attempt() throws -> ModelContainer {
            try ModelContainer(for: schema, migrationPlan: migrationPlan, configurations: [configuration])
        }

        let firstError: Error
        do {
            return try attempt()
        } catch {
            firstError = error
        }
        StoredData.log.error("\(configuration.name, privacy: .public) store failed to open: \(firstError, privacy: .public)")

        // While the phone is locked after a restart, files can't be read at all; that isn't damage, so leave them alone.
        guard isProtectedDataAvailable else {
            fatalError("\(configuration.name) store can't be read while the phone is locked: \(firstError)")
        }
        // Once more, in case it was a passing problem.
        if let container = try? attempt() { return container }

        let kept = setAside(configuration.url)
        StorageNotices.shared.add(
            "Shelf couldn't open \(title), so it started fresh. The old data was kept as \(kept), not deleted."
        )
        do {
            return try attempt()
        } catch {
            fatalError("\(configuration.name) store failed to open, even fresh: \(error) (first: \(firstError))")
        }
    }

    /// False on an iPhone that hasn't been unlocked since it restarted. A Mac has no such state (the Mac app shares Core).
    private static var isProtectedDataAvailable: Bool {
        #if canImport(UIKit)
        UIApplication.shared.isProtectedDataAvailable
        #else
        true
        #endif
    }

    /// Renames a store's files so they still open together, e.g. `Run.store`, `Run.store-wal` and `.Run_SUPPORT`
    /// become `Run.broken-2026-12-10-134502.store`, `…store-wal` and `.Run.broken-2026-12-10-134502_SUPPORT`.
    /// Returns the new store file's name.
    @discardableResult
    static func setAside(_ url: URL, at date: Date = .now) -> String {
        let folder = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        let newBase = base + ".broken-" + StoredData.timestamp(date)

        var moves = ["", "-shm", "-wal"].map { suffix in
            (folder.appending(path: "\(base).\(ext)\(suffix)"), folder.appending(path: "\(newBase).\(ext)\(suffix)"))
        }
        moves.append((folder.appending(path: ".\(base)_SUPPORT"), folder.appending(path: ".\(newBase)_SUPPORT")))

        for (from, to) in moves where FileManager.default.fileExists(atPath: from.path(percentEncoded: false)) {
            do {
                try FileManager.default.moveItem(at: from, to: to)
            } catch {
                StoredData.log.fault("Couldn't set aside \(from.lastPathComponent, privacy: .public): \(error, privacy: .public)")
            }
        }
        return "\(newBase).\(ext)"
    }
}
