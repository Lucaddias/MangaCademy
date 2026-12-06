import Foundation
import MetricKit

final class SystemDiagnostics: NSObject, MXMetricManagerSubscriber {
    static let shared = SystemDiagnostics()
    @MainActor private var startedAt: Date?

    @MainActor
    func update(enabled: Bool) {
        if enabled, startedAt == nil {
            startedAt = .now
            MXMetricManager.shared.add(self)
        } else if !enabled, startedAt != nil {
            startedAt = nil
            MXMetricManager.shared.remove(self)
        }
    }

    nonisolated func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let summaries = payloads.map { payload in
            var events: [DiagnosticEvent] = []
            for hang in payload.hangDiagnostics ?? [] {
                events.append(DiagnosticEvent(kind: .system, name: "hang",
                    durationMs: Self.milliseconds(hang.hangDuration), count: 1))
            }
            for (name, count) in [
                ("crash", payload.crashDiagnostics?.count ?? 0),
                ("cpu_exception", payload.cpuExceptionDiagnostics?.count ?? 0),
                ("disk_write_exception", payload.diskWriteExceptionDiagnostics?.count ?? 0),
                ("launch_diagnostic", payload.appLaunchDiagnostics?.count ?? 0)
            ] where count > 0 {
                events.append(DiagnosticEvent(kind: .system, name: name, count: min(count, 10_000)))
            }
            return (payload.timeStampEnd, events)
        }
        Task { @MainActor in
            for (end, events) in summaries where accepts(end) {
                OperationalDiagnostics.shared.system(events)
            }
        }
    }

    nonisolated func didReceive(_ payloads: [MXMetricPayload]) {
        let summaries = payloads.map { payload in
            var events: [DiagnosticEvent] = []
            if let responsiveness = payload.applicationResponsivenessMetrics {
                Self.addHistogram(responsiveness.histogrammedApplicationHangTime, name: "hang_metric", to: &events)
            }
            if let launches = payload.applicationLaunchMetrics {
                Self.addHistogram(launches.histogrammedTimeToFirstDraw, name: "time_to_first_draw", to: &events)
            }
            return (payload.timeStampEnd, events)
        }
        Task { @MainActor in
            for (end, events) in summaries where accepts(end) {
                OperationalDiagnostics.shared.system(events)
            }
        }
    }

    @MainActor
    private func accepts(_ end: Date) -> Bool {
        // O início da sessão atual pode suceder um crash ocorrido entre execuções.
        guard startedAt != nil, let consent = UserDefaults.standard.object(
            forKey: OperationalDiagnostics.consentDateKey
        ) as? Date else { return false }
        return end >= consent
    }

    private static func addHistogram(
        _ histogram: MXHistogram<UnitDuration>, name: String, to events: inout [DiagnosticEvent]
    ) {
        for case let bucket as MXHistogramBucket<UnitDuration> in histogram.bucketEnumerator {
            let count = min(Int(clamping: bucket.bucketCount), 10_000)
            guard count > 0 else { continue }
            events.append(DiagnosticEvent(kind: .system, name: name,
                durationMs: milliseconds(bucket.bucketEnd), count: count))
        }
    }

    private static func milliseconds(_ duration: Measurement<UnitDuration>) -> Int {
        let value = duration.converted(to: .milliseconds).value
        guard value.isFinite else { return 0 }
        return Int(min(max(value, 0), 86_400_000))
    }
}

extension DiagnosticEvent.Result {
    static func classify(_ error: Error) -> Self {
        if error is CancellationError || Task.isCancelled { return .cancelled }
        if let network = error as? URLError {
            switch network.code {
            case .cancelled: return .cancelled
            case .timedOut: return .timeout
            case .notConnectedToInternet, .networkConnectionLost: return .offline
            default: break
            }
        }
        if case HTTPError.blocked = error { return .blocked }
        if let failure = error as? ChapterPageProvider.Failure {
            switch failure {
            case .empty: return .empty
            case .sourceUnavailable: return .unavailable
            }
        }
        return .failure
    }
}
