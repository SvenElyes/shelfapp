import SwiftData

/// The Spotify store's versions. V1 is how the store looked when versioning started (December 2026).
/// How to change the models: see `StoreOpener`.
enum SpotifySchemaV1: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(1, 0, 0) }
    static var models: [any PersistentModel.Type] { [SpotifyPlay.self] }
}

enum SpotifyMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [SpotifySchemaV1.self] }
    static var stages: [MigrationStage] { [] }
}
