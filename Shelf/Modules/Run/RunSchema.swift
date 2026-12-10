import SwiftData

/// The Run store's versions. V1 is how the store looked when versioning started (December 2026).
/// How to change the models: see `StoreOpener`.
enum RunSchemaV1: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(1, 0, 0) }
    static var models: [any PersistentModel.Type] { [RunPlan.self, RunRecord.self] }
}

enum RunMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [RunSchemaV1.self] }
    static var stages: [MigrationStage] { [] }
}
