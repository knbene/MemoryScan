import Foundation
import MemoryScanCore

nonisolated enum SetupStep: Int, Codable, CaseIterable, Identifiable {
    case welcome, models, references, source, destination, trial, start
    var id: Int { rawValue }
}

/// Alle dauerhaften Einstellungen. Unbekannte oder fehlende Felder fallen auf die Standardwerte zurück.
nonisolated struct AppSettings: Codable, Equatable {
    var setupCompleted = false
    var setupStep = SetupStep.welcome

    var source: FolderReference?
    var destination: FolderReference?
    var uncertainDestination: FolderReference?

    var recursive = true
    var limitsDates = false
    var startYear = Calendar.current.component(.year, from: .now) - 10
    var endYear = Calendar.current.component(.year, from: .now)
    var includesUndated = true
    var formats = Set(ImageFormat.allCases)
    var sensitivity = Sensitivity.balanced
    var customThresholds = Sensitivity.balanced.preset!
    var profile = AnalysisProfile.balanced
    var workers = WorkerLimits.recommended
    var collisionPolicy = CollisionPolicy.keepBoth
    var birthYear: Int?
    var showsFaceMarkers = true

    var thresholds: Thresholds { sensitivity.preset ?? customThresholds }

    var dateRange: DateRange? {
        guard limitsDates else { return nil }
        let calendar = Calendar(identifier: .gregorian)
        let (first, last) = (min(startYear, endYear), max(startYear, endYear))
        guard let start = calendar.date(from: DateComponents(year: first)),
              let next = calendar.date(from: DateComponents(year: last + 1)) else { return nil }
        return DateRange(start: start, end: next.addingTimeInterval(-1), includesUndated: includesUndated)
    }

    init() {}

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ target: inout T) {
            if let value = try? values.decodeIfPresent(T.self, forKey: key) { target = value }
        }
        read(.setupCompleted, &setupCompleted)
        read(.setupStep, &setupStep)
        source = try? values.decodeIfPresent(FolderReference.self, forKey: .source)
        destination = try? values.decodeIfPresent(FolderReference.self, forKey: .destination)
        uncertainDestination = try? values.decodeIfPresent(FolderReference.self, forKey: .uncertainDestination)
        read(.recursive, &recursive)
        read(.limitsDates, &limitsDates)
        read(.startYear, &startYear)
        read(.endYear, &endYear)
        read(.includesUndated, &includesUndated)
        read(.formats, &formats)
        read(.sensitivity, &sensitivity)
        read(.customThresholds, &customThresholds)
        read(.profile, &profile)
        read(.workers, &workers)
        read(.collisionPolicy, &collisionPolicy)
        birthYear = try? values.decodeIfPresent(Int.self, forKey: .birthYear)
        read(.showsFaceMarkers, &showsFaceMarkers)
        workers = min(max(1, workers), WorkerLimits.maximum)
        if formats.isEmpty { formats = Set(ImageFormat.allCases) }
    }
}
