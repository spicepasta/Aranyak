//
//  HealthReport.swift
//  Aranyak
//
//  A user-named medical document (bloodwork, MRI, prescription…) stored as an
//  image ON DEVICE. The assistant only ever sees the name + date as metadata;
//  the image itself goes to the API strictly when the user asks for that
//  report by name in chat (consent-gated vision). Once processed, extracted
//  health markers live as `health` facts in the memory layer.
//
//  Future: HealthKit / Google Fit ingestion feeds the same marker pipeline.
//

import Foundation
import SwiftData

@Model
final class HealthReport {
    @Attribute(.unique) var id: UUID
    /// User-given name, e.g. "Blood report" - how it's referenced in chat.
    var name: String
    /// bloodwork | scan | prescription | other
    var kind: String
    /// The report's own date (not upload date) - "from 13th December".
    var date: Date
    @Attribute(.externalStorage) var imageData: Data?
    var createdAt: Date
    /// Set after the vision pass extracted markers into memory.
    var processedAt: Date?

    init(
        id: UUID = UUID(),
        name: String,
        kind: String = "bloodwork",
        date: Date = .now,
        imageData: Data? = nil,
        createdAt: Date = .now,
        processedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.date = date
        self.imageData = imageData
        self.createdAt = createdAt
        self.processedAt = processedAt
    }
}

extension HealthReport {
    static let kinds = ["bloodwork", "scan", "prescription", "other"]

    var dateLabel: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "d MMM yyyy"
        return formatter.string(from: date)
    }

    /// "Blood report - 13 Dec 2025" - the only thing prompts ever carry.
    var promptLabel: String { "\(name) (\(kind)) — \(dateLabel)" }

    var iconName: String {
        switch kind {
        case "bloodwork": return "drop.fill"
        case "scan": return "waveform.path.ecg.rectangle"
        case "prescription": return "pills.fill"
        default: return "doc.text.fill"
        }
    }
}
