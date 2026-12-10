import SwiftData

/// The Lift store's versions. V1 is how the store looked when versioning started (December 2026).
/// How to change the models: see `StoreOpener`.
enum LiftSchemaV1: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(1, 0, 0) }
    static var models: [any PersistentModel.Type] { [LiftWorkout.self, LiftSession.self] }
}

enum LiftMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [LiftSchemaV1.self] }
    static var stages: [MigrationStage] { [] }
}
