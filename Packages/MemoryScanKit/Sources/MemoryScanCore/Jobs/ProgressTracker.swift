import Foundation

/// Berechnet Durchsatz und Restzeit. Kennt nur aktive Zeit: Während einer Pause steht die Uhr.
///
/// Bewusst ein reiner Wertetyp mit übergebener Zeit, damit jede Berechnung ohne Warten testbar ist.
public struct ProgressTracker: Sendable {
    /// Fenster für „aktuelle“ Werte.
    static let rateWindow = 20.0
    /// Längeres Fenster für die Restzeit, damit sie nicht springt.
    static let estimateWindow = 120.0
    static let sampleInterval = 2.0
    static let maximumSamples = 400

    private var accumulated: Double
    private var runningSince: Double?
    /// Zeitpunkte (aktive Zeit) der zuletzt fertigen Bilder.
    private var completions: [Double] = []
    private var firstKept = 0
    private var sessionStart: Double
    private var itemSeconds = 0.0
    private var itemCount = 0
    private var lastSample: Double
    public private(set) var samples: [RateSample]
    private var spacing: Double

    public init(activeSeconds: Double = 0, samples: [RateSample] = []) {
        accumulated = activeSeconds
        sessionStart = activeSeconds
        lastSample = activeSeconds
        self.samples = samples
        spacing = Self.sampleInterval
        if samples.count > 1 {
            spacing = max(Self.sampleInterval, (samples[samples.count - 1].activeSeconds - samples[0].activeSeconds) / Double(samples.count - 1))
        }
    }

    public func activeSeconds(at now: Double) -> Double {
        accumulated + (runningSince.map { max(0, now - $0) } ?? 0)
    }

    public mutating func resume(at now: Double) {
        guard runningSince == nil else { return }
        runningSince = now
    }

    public mutating func pause(at now: Double) {
        accumulated = activeSeconds(at: now)
        runningSince = nil
    }

    /// - Parameter duration: tatsächliche Bearbeitungszeit dieses einen Bildes in seinem Worker.
    public mutating func recordCompletion(at now: Double, duration: Double) {
        completions.append(activeSeconds(at: now))
        itemSeconds += duration
        itemCount += 1
        trim(at: now)
    }

    private mutating func trim(at now: Double) {
        let limit = activeSeconds(at: now) - Self.estimateWindow
        while firstKept < completions.count, completions[firstKept] < limit { firstKept += 1 }
        if firstKept > 4096 {
            completions.removeFirst(firstKept)
            firstKept = 0
        }
    }

    private func rate(window: Double, at now: Double) -> Double {
        let active = activeSeconds(at: now)
        // Kurz nach dem Start ist das Fenster noch nicht gefüllt.
        let span = min(window, active - sessionStart)
        guard span > 0.5 else { return 0 }
        let count = completions[firstKept...].reversed().prefix { $0 > active - window }.count
        return Double(count) / span
    }

    /// Bilder pro Sekunde über alle Worker, gleitend.
    public func currentRate(at now: Double) -> Double { rate(window: Self.rateWindow, at: now) }

    /// Durchschnitt seit Auftragsbeginn.
    public func averageRate(processed: Int, at now: Double) -> Double {
        let active = activeSeconds(at: now)
        return active > 0.5 ? Double(processed) / active : 0
    }

    /// Mittlere Bearbeitungszeit eines einzelnen Bildes in diesem Lauf. Bei n Workern etwa das n-Fache von 1/Durchsatz.
    public var meanItemSeconds: Double? { itemCount > 0 ? itemSeconds / Double(itemCount) : nil }

    /// Restzeit in aktiven Sekunden, `nil` solange zu wenig gemessen wurde.
    public func remainingSeconds(pending: Int, at now: Double) -> Double? {
        guard pending > 0 else { return 0 }
        guard completions.count - firstKept >= 5 else { return nil }
        let rate = rate(window: Self.estimateWindow, at: now)
        return rate > 0 ? Double(pending) / rate : nil
    }

    /// Nimmt höchstens alle `spacing` Sekunden einen Messpunkt auf. Wird die Reihe zu lang, halbiert sich die Auflösung.
    public mutating func sampleIfNeeded(at now: Double) {
        let active = activeSeconds(at: now)
        guard runningSince != nil, active - lastSample >= spacing else { return }
        lastSample = active
        samples.append(RateSample(activeSeconds: active, imagesPerSecond: rate(window: max(5, spacing), at: now)))
        guard samples.count > Self.maximumSamples else { return }
        samples = stride(from: 0, to: samples.count - 1, by: 2).map { index in
            RateSample(activeSeconds: samples[index + 1].activeSeconds,
                       imagesPerSecond: (samples[index].imagesPerSecond + samples[index + 1].imagesPerSecond) / 2)
        }
        spacing *= 2
    }
}
