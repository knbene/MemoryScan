import Testing
@testable import MemoryScanCore

struct ProgressTrackerTests {
    /// 4 Bilder pro Sekunde, jedes mit 1 s Bearbeitungszeit, also 4 parallele Worker.
    private func running(until end: Double, from start: Double = 0, tracker: inout ProgressTracker) {
        var time = start
        while time < end {
            time += 0.25
            tracker.recordCompletion(at: time, duration: 1)
        }
    }

    @Test func separatesThroughputFromItemDuration() throws {
        var tracker = ProgressTracker()
        tracker.resume(at: 0)
        running(until: 60, tracker: &tracker)
        #expect(abs(tracker.currentRate(at: 60) - 4) < 0.1)
        #expect(abs(tracker.averageRate(processed: 240, at: 60) - 4) < 0.1)
        #expect(tracker.meanItemSeconds == 1)
        #expect(abs(try #require(tracker.remainingSeconds(pending: 400, at: 60)) - 100) < 3)
    }

    @Test func pausesDoNotCount() throws {
        var tracker = ProgressTracker()
        tracker.resume(at: 0)
        running(until: 30, tracker: &tracker)
        tracker.pause(at: 30)
        #expect(tracker.activeSeconds(at: 5000) == 30)
        tracker.resume(at: 5000)
        #expect(abs(tracker.currentRate(at: 5000) - 4) < 0.1)
        running(until: 5010, from: 5000, tracker: &tracker)
        #expect(tracker.activeSeconds(at: 5010) == 40)
        #expect(abs(tracker.averageRate(processed: 160, at: 5010) - 4) < 0.1)
        #expect(abs(try #require(tracker.remainingSeconds(pending: 40, at: 5010)) - 10) < 1)
    }

    @Test func continuesAfterRestart() {
        var tracker = ProgressTracker(activeSeconds: 100, samples: [RateSample(activeSeconds: 99, imagesPerSecond: 4)])
        tracker.resume(at: 0)
        running(until: 10, tracker: &tracker)
        #expect(tracker.activeSeconds(at: 10) == 110)
        #expect(abs(tracker.currentRate(at: 10) - 4) < 0.2, "Der Leerlauf vor dem Neustart darf den Wert nicht drücken")
    }

    @Test func staysSilentWithoutMeasurements() {
        var tracker = ProgressTracker()
        tracker.resume(at: 0)
        #expect(tracker.remainingSeconds(pending: 100, at: 1) == nil)
        #expect(tracker.remainingSeconds(pending: 0, at: 1) == 0)
        #expect(tracker.currentRate(at: 0) == 0)
        #expect(tracker.meanItemSeconds == nil)
    }

    @Test func historyStaysBounded() {
        var tracker = ProgressTracker()
        tracker.resume(at: 0)
        for second in stride(from: 0.0, to: 20_000, by: 1) {
            tracker.recordCompletion(at: second, duration: 0.5)
            tracker.sampleIfNeeded(at: second)
        }
        #expect(tracker.samples.count <= ProgressTracker.maximumSamples)
        #expect(tracker.samples.count > 100)
        #expect(zip(tracker.samples, tracker.samples.dropFirst()).allSatisfy { $0.activeSeconds < $1.activeSeconds })
        #expect(tracker.samples.dropFirst(5).allSatisfy { abs($0.imagesPerSecond - 1) < 0.3 })
    }
}

struct JobStateTests {
    @Test func allowsOnlyMeaningfulTransitions() {
        #expect(JobState.running.canTransition(to: .paused))
        #expect(JobState.stopped.canTransition(to: .running))
        #expect(!JobState.stopped.canTransition(to: .paused))
        #expect(!JobState.completed.canTransition(to: .scanning))
        #expect(!JobState.failed.canTransition(to: .completed))
        for state in JobState.allCases { #expect(!state.canTransition(to: state)) }
    }

    @Test(arguments: [(8, 8_589_934_592, 7), (12, 25_769_803_776, 11), (8, 4_000_000_000, 1), (4, 68_719_476_736, 3)])
    func workersRespectCoresAndMemory(cores: Int, memory: UInt64, expected: Int) {
        #expect(WorkerLimits.recommended(cores: cores, memory: memory) == expected)
    }
}

struct RunControlTests {
    @Test func pauseBlocksUntilResume() async {
        let control = RunControl()
        #expect(await control.checkpoint())
        control.pause(.user)
        control.pause(.diskFull)
        #expect(control.pauseReason == .user)
        async let passed = control.checkpoint()
        try? await Task.sleep(for: .milliseconds(30))
        control.resume()
        #expect(await passed)
    }

    @Test func stopReleasesWaiters() async {
        let control = RunControl()
        control.pause(.user)
        async let first = control.checkpoint()
        async let second = control.checkpoint()
        try? await Task.sleep(for: .milliseconds(30))
        control.stop()
        #expect(await [first, second] == [false, false])
        control.pause(.user)
        #expect(control.pauseReason == nil, "Nach dem Stopp gibt es keine Pause mehr")
    }
}
