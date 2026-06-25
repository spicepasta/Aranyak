//
//  Schema.swift
//  Aranyak
//
//  SwiftData versioned schemas and migration plan. Every new schema version
//  should list all model types and declare a lightweight migration stage from
//  the previous version. Lightweight is valid for additive-optional changes;
//  custom stages are needed for data transforms.
//
//  V1 → V2: added Conversation.summary (additive optional — lightweight).
//

import SwiftData

enum AranyakSchemaV1: VersionedSchema {
    static let versionIdentifier = Schema.Version(1, 0, 0)
    static var models: [any PersistentModel.Type] { [Note.self, Conversation.self, ChatMessage.self] }
}

enum AranyakSchemaV2: VersionedSchema {
    static let versionIdentifier = Schema.Version(2, 0, 0)
    static var models: [any PersistentModel.Type] { [Note.self, Conversation.self, ChatMessage.self] }
}

enum AranyakMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [AranyakSchemaV1.self, AranyakSchemaV2.self] }
    static var stages: [MigrationStage] { [v1ToV2] }

    private static let v1ToV2 = MigrationStage.lightweight(
        fromVersion: AranyakSchemaV1.self,
        toVersion: AranyakSchemaV2.self
    )
}
