import CoreLocation
import Foundation
import Observation

/// One run in progress: GPS distance and pace, heart rate, stepping through
/// the plan, and the voice cues that keep you on pace.
@MainActor @Observable
final class RunSession: Identifiable {
    enum State { case ready, running, paused, finished }
    enum PaceStatus { case onPace, tooSlow, tooFast }
    enum PaceSource: String { case speed, position }

    /// How far (s/km) live pace may drift from the target before the screen shows it as off pace.
    /// The voice never cues live pace (GPS speed is too jumpy for that): it only reports finished kilometers and steps.
    static let paceTolerance = 10.0
    /// Pace is averaged over this many seconds to smooth out GPS noise.
    private static let paceWindow = 20.0
    /// Run steps at least this long also get a cue at every kilometer inside the step.
    private static let stepKilometerCuesFrom = 2000
    /// No kilometer cue this close to the end of a step; the step's own result comes right after.
    private static let stepKilometerCueMargin = 300.0
    /// GPS speed readings less certain than this (m/s) are left out of the speed-based pace.
    /// 1.0 dropped a quarter of the readings on a real run; 1.5 keeps nearly all of them.
    private static let maxSpeedAccuracy = 1.5
    /// Speed readings needed in the window before speed-based pace is trusted over position-based pace.
    private static let minSpeedSamples = 5
    /// Heart rate older than this is treated as gone (AirPods taken out).
    private static let heartRateTimeout = 15.0

    let id = UUID()
    let planName: String?
    let steps: [PlanStep]
    /// Target for a free run (no plan).
    let freeTargetPace: Int?

    private(set) var state = State.ready
    private(set) var elapsed: TimeInterval = 0
    private(set) var distance: Double = 0
    /// Distance from integrating GPS speed over time; only logged, to compare against `distance`.
    private(set) var speedDistance: Double = 0
    /// Rolling pace in s/km; nil while standing still or before there's enough data.
    private(set) var pace: Double?
    private(set) var paceSource: PaceSource?
    /// Both pace calculations, kept side by side for debugging.
    private(set) var positionPace: Double?
    private(set) var windowSpeed: Double?
    private(set) var lastGPS: RunDebugLog.GPS?
    private(set) var lastEvent: String?
    private(set) var heartRate: Double?
    private(set) var stepIndex = 0
    private(set) var stepStartElapsed: TimeInterval = 0
    private(set) var stepStartDistance: Double = 0

    // Wall-clock times, so heart rate imported later can be matched to splits and steps.
    @ObservationIgnored private var startDate = Date()
    @ObservationIgnored private var endDate: Date?
    @ObservationIgnored private var stepStartedAt = Date()
    @ObservationIgnored private var activeBeforePause: TimeInterval = 0
    @ObservationIgnored private var resumedAt = Date()
    @ObservationIgnored private var tracker = DistanceTracker()
    @ObservationIgnored private var lastSpeedReading: (time: TimeInterval, speed: Double)?
    @ObservationIgnored private var heartRateAt = Date.distantPast
    @ObservationIgnored private var paceSamples: [(elapsed: TimeInterval, distance: Double)] = []
    @ObservationIgnored private var speedSamples: [(elapsed: TimeInterval, speed: Double)] = []
    @ObservationIgnored private var log = RunDebugLog()
    @ObservationIgnored private var route: [RoutePoint] = []
    @ObservationIgnored private var splits: [RunSplit] = []
    @ObservationIgnored private var stepResults: [StepResult] = []
    @ObservationIgnored private var lastSplitElapsed: TimeInterval = 0
    @ObservationIgnored private var splitHeartRate = Average()
    @ObservationIgnored private var stepHeartRate = Average()
    @ObservationIgnored private var totalHeartRate = Average()
    @ObservationIgnored private var maxHeartRate: Double?
    @ObservationIgnored private var stepEndAnnounced = false
    /// Kilometers announced inside the current step, and when the last one ended.
    @ObservationIgnored private var stepKilometers = 0
    @ObservationIgnored private var lastStepKilometerElapsed: TimeInterval = 0

    @ObservationIgnored private let coach = VoiceCoach()
    @ObservationIgnored private let heart = HeartRateMonitor()
    @ObservationIgnored private var locationTask: Task<Void, Never>?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var serviceSession: CLServiceSession?
    @ObservationIgnored private var backgroundSession: CLBackgroundActivitySession?

    init(plan: RunPlan) {
        planName = plan.name
        steps = plan.steps
        freeTargetPace = nil
    }

    init(targetPace: Int?) {
        planName = nil
        steps = []
        freeTargetPace = targetPace
    }

    // MARK: - Derived state

    var currentStep: PlanStep? { steps.indices.contains(stepIndex) ? steps[stepIndex] : nil }
    var nextStep: PlanStep? { steps.indices.contains(stepIndex + 1) ? steps[stepIndex + 1] : nil }
    var isPlanComplete: Bool { !steps.isEmpty && stepIndex >= steps.count }
    var stepElapsed: TimeInterval { elapsed - stepStartElapsed }
    var stepDistance: Double { distance - stepStartDistance }

    var targetPace: Int? {
        if steps.isEmpty { return freeTargetPace }
        guard let step = currentStep, step.kind == .run else { return nil }
        return step.targetPace
    }

    /// Seconds left in the current rest step, nil when not resting.
    var restRemaining: TimeInterval? {
        guard let step = currentStep, step.kind == .rest else { return nil }
        return max(0, Double(step.restSeconds) - stepElapsed)
    }

    var stepProgress: Double? {
        guard let step = currentStep else { return nil }
        switch step.kind {
        case .run: return min(1, stepDistance / Double(step.meters))
        case .rest: return min(1, stepElapsed / Double(max(step.restSeconds, 1)))
        }
    }

    var paceStatus: PaceStatus? {
        guard let target = targetPace, let pace else { return nil }
        let diff = pace - Double(target)
        if diff > Self.paceTolerance { return .tooSlow }
        if diff < -Self.paceTolerance { return .tooFast }
        return .onPace
    }

    // MARK: - Control

    func start() async {
        guard state == .ready else { return }
        heart.onHeartRate = { [weak self] bpm in self?.record(heartRate: bpm) }
        await heart.start()
        guard state == .ready else { return } // ended while the Health prompt was up

        serviceSession = CLServiceSession(authorization: .whenInUse)
        // Keeps GPS running with the screen locked.
        backgroundSession = CLBackgroundActivitySession()
        state = .running
        startDate = .now
        stepStartedAt = startDate
        resumedAt = startDate
        startLocationUpdates()
        startTicker()

        record("start: plan=\(planName ?? "-") steps=\(steps.map(\.summary).joined(separator: " | ")) freeTarget=\(freeTargetPace.map(String.init) ?? "-") "
            + "tolerance=\(Self.paceTolerance) window=\(Self.paceWindow) stepKmCuesFrom=\(Self.stepKilometerCuesFrom) "
            + "maxSpeedAccuracy=\(Self.maxSpeedAccuracy) minSpeedSamples=\(Self.minSpeedSamples) smoothingPoints=\(DistanceTracker.smoothingPoints)")
        if let step = currentStep {
            say("Starting \(planName ?? "workout"). \(announcement(for: step))")
        } else if let freeTargetPace {
            say("Starting. Target pace \(RunFormat.pace(Double(freeTargetPace))).")
        } else {
            say("Starting.")
        }
    }

    func pause() {
        guard state == .running else { return }
        tick()
        activeBeforePause = elapsed
        state = .paused
        heart.pause()
        say("Paused.", interrupting: true)
    }

    func resume() {
        guard state == .paused else { return }
        resumedAt = .now
        // Don't count the distance covered while paused.
        tracker.restart()
        lastSpeedReading = nil
        paceSamples = []
        speedSamples = []
        state = .running
        heart.resume()
        say("Resumed.", interrupting: true)
    }

    func skipStep() {
        guard state == .running, currentStep != nil else { return }
        finishStep(completed: false)
    }

    func end() async {
        guard state != .finished else { return }
        if state == .running { tick() }
        state = .finished
        endDate = .now
        locationTask?.cancel()
        ticker?.cancel()
        backgroundSession?.invalidate()
        serviceSession?.invalidate()
        await heart.stop()
        record("end: distance=\(Int(distance)) speedDistance=\(Int(speedDistance)) elapsed=\(Int(elapsed))")
        do {
            try log.write(to: RunDebugLog.directory(for: startDate), start: startDate)
        } catch {
            print("Couldn't write run log: \(error)")
        }
    }

    /// The finished run, ready to insert. Call after `end()`.
    func makeRecord() -> RunRecord {
        var results = stepResults
        if let step = currentStep, stepElapsed > 0 {
            results.append(StepResult(
                step: step, seconds: stepElapsed, meters: stepDistance,
                avgHeartRate: stepHeartRate.value, completed: false,
                startedAt: stepStartedAt, endedAt: endDate
            ))
        }
        return RunRecord(
            date: startDate, endDate: endDate ?? .now, duration: elapsed, distance: distance,
            avgHeartRate: totalHeartRate.value, maxHeartRate: maxHeartRate,
            planName: planName, targetPace: freeTargetPace,
            details: RunDetails(splits: splits, steps: results, route: route)
        )
    }

    // MARK: - Inputs

    private func startLocationUpdates() {
        locationTask = Task { [weak self] in
            do {
                for try await update in CLLocationUpdate.liveUpdates(.fitness) {
                    if let location = update.location { self?.record(location: location) }
                }
            } catch {
                print("Location updates stopped: \(error)")
            }
        }
    }

    private func startTicker() {
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                self?.tick()
            }
        }
    }

    private func record(location: CLLocation) {
        guard state == .running else { return }
        let time = activeTime
        var verdict = "used"
        defer {
            let sample = RunDebugLog.GPS(
                time: time, date: location.timestamp,
                lat: location.coordinate.latitude, lon: location.coordinate.longitude,
                accuracy: location.horizontalAccuracy, speed: location.speed, speedAccuracy: location.speedAccuracy,
                course: location.course, altitude: location.altitude, verdict: verdict
            )
            log.gps.append(sample)
            lastGPS = sample
        }

        // The first update can be a cached position from before the run started.
        guard Date.now.timeIntervalSince(location.timestamp) <= 10 else {
            verdict = "stale"
            return
        }
        // Speed is measured by the GPS chip itself (Doppler), so it can be good even when the position isn't.
        if location.speed >= 0, location.speedAccuracy >= 0, location.speedAccuracy <= Self.maxSpeedAccuracy {
            speedSamples.append((time, location.speed))
            // Gaps over 5 s (GPS lost) aren't bridged.
            if let last = lastSpeedReading, time - last.time <= 5 {
                speedDistance += (last.speed + location.speed) / 2 * (time - last.time)
            }
            lastSpeedReading = (time, location.speed)
        }

        let result = tracker.add(location)
        verdict = result.rawValue
        if result == .used || result == .first { route.append(RoutePoint(location.coordinate)) }
        distance = tracker.distance
    }

    private func record(heartRate bpm: Double) {
        heartRate = bpm
        heartRateAt = .now
        maxHeartRate = max(maxHeartRate ?? 0, bpm)
    }

    // MARK: - Every second

    /// Active seconds right now, pauses excluded. `elapsed` is this as of the last tick.
    private var activeTime: TimeInterval {
        state == .running ? activeBeforePause + Date.now.timeIntervalSince(resumedAt) : elapsed
    }

    private func tick() {
        guard state == .running else { return }
        elapsed = activeTime
        if Date.now.timeIntervalSince(heartRateAt) > Self.heartRateTimeout { heartRate = nil }
        if let heartRate {
            splitHeartRate.add(heartRate)
            stepHeartRate.add(heartRate)
            totalHeartRate.add(heartRate)
        }
        updatePace()
        checkSplit()
        advanceStepIfDone()

        log.ticks.append(RunDebugLog.Tick(
            time: elapsed, date: .now, distance: distance, speedDistance: speedDistance, positionPace: positionPace,
            windowSpeed: windowSpeed, speedSamples: speedSamples.count,
            pace: pace, source: paceSource?.rawValue, target: targetPace,
            status: paceStatus.map { "\($0)" }, step: stepIndex + 1, heartRate: heartRate
        ))
    }

    /// Two pace calculations over the last `paceWindow` seconds:
    /// - speed: average of the GPS chip's own speed readings (smooth, preferred);
    /// - position: distance covered between GPS points (zig-zags with position noise; the fallback).
    private func updatePace() {
        paceSamples.append((elapsed, distance))
        paceSamples.removeAll { $0.elapsed < elapsed - Self.paceWindow }
        speedSamples.removeAll { $0.elapsed < elapsed - Self.paceWindow }

        positionPace = nil
        if let first = paceSamples.first, distance - first.distance >= 10, elapsed - first.elapsed >= 5 {
            positionPace = (elapsed - first.elapsed) / (distance - first.distance) * 1000
        }

        windowSpeed = speedSamples.isEmpty ? nil : speedSamples.map(\.speed).reduce(0, +) / Double(speedSamples.count)
        if let windowSpeed, speedSamples.count >= Self.minSpeedSamples {
            paceSource = .speed
            // Below walking speed counts as standing still: no pace.
            pace = windowSpeed >= 0.5 ? 1000 / windowSpeed : nil
        } else {
            paceSource = positionPace == nil ? nil : .position
            pace = positionPace
        }
    }

    private func checkSplit() {
        guard distance >= Double(splits.count + 1) * 1000 else { return }
        let seconds = elapsed - lastSplitElapsed
        splits.append(RunSplit(seconds: seconds, avgHeartRate: splitHeartRate.value, endedAt: .now))
        lastSplitElapsed = elapsed
        splitHeartRate = Average()

        // In a plan, kilometers of the whole run mix intervals and rests, so only free runs hear them.
        guard steps.isEmpty else { return }
        var text = "Kilometer \(splits.count), \(RunFormat.pace(seconds))"
        if let freeTargetPace { text += ", " + RunFormat.paceVerdict(seconds: seconds, meters: 1000, targetPace: freeTargetPace) }
        say(text + ".")
    }

    private func advanceStepIfDone() {
        guard let step = currentStep else { return }
        switch step.kind {
        case .run:
            let left = Double(step.meters) - stepDistance
            if left <= 0 {
                finishStep(completed: true)
            } else if step.meters >= Self.stepKilometerCuesFrom, left > Self.stepKilometerCueMargin,
                      stepDistance >= Double(stepKilometers + 1) * 1000 {
                // A long steady step is plain pace holding: report each kilometer of it.
                let seconds = stepElapsed - lastStepKilometerElapsed
                stepKilometers += 1
                lastStepKilometerElapsed = stepElapsed
                var text = "\(RunFormat.spokenDistance(stepKilometers * 1000)), \(RunFormat.pace(seconds))"
                if let pace = step.targetPace { text += ", " + RunFormat.paceVerdict(seconds: seconds, meters: 1000, targetPace: pace) }
                say(text + ".")
            }
        case .rest:
            let left = Double(step.restSeconds) - stepElapsed
            if left <= 0 {
                finishStep(completed: true)
            } else if left <= 10, step.restSeconds > 20, !stepEndAnnounced {
                stepEndAnnounced = true
                say("10 seconds.")
            }
        }
    }

    private func finishStep(completed: Bool) {
        guard let step = currentStep else { return }
        record("step \(stepIndex + 1) \(completed ? "done" : "skipped"): \(step.summary) meters=\(Int(stepDistance)) seconds=\(Int(stepElapsed))")
        stepResults.append(StepResult(
            step: step, seconds: stepElapsed, meters: stepDistance,
            avgHeartRate: stepHeartRate.value, completed: completed,
            startedAt: stepStartedAt, endedAt: .now
        ))
        // The step's result leads into what's next, as one cue.
        var result = ""
        if completed, step.kind == .run {
            result = "Done, \(RunFormat.duration(stepElapsed))"
            if let pace = step.targetPace {
                result += ", " + RunFormat.paceVerdict(seconds: stepElapsed, meters: stepDistance, targetPace: pace)
            }
            result += ". "
        }
        stepIndex += 1
        stepStartedAt = .now
        stepStartElapsed = elapsed
        stepStartDistance = distance
        stepHeartRate = Average()
        stepEndAnnounced = false
        stepKilometers = 0
        lastStepKilometerElapsed = 0
        // Start the pace window fresh so a rest doesn't drag down the next interval's pace.
        paceSamples = [(elapsed, distance)]
        speedSamples = []
        pace = nil
        paceSource = nil

        if let next = currentStep {
            say(result + announcement(for: next), interrupting: true)
        } else {
            say(result + "Workout complete.", interrupting: true)
        }
    }

    // MARK: - Speaking and logging

    private func say(_ text: String, interrupting: Bool = false) {
        record("say: \(text)")
        coach.say(text, interrupting: interrupting)
    }

    private func record(_ event: String) {
        log.events.append(RunDebugLog.Event(time: activeTime, date: .now, text: event))
        lastEvent = event
    }

    private func announcement(for step: PlanStep) -> String {
        switch step.kind {
        case .run:
            let distance = RunFormat.spokenDistance(step.meters)
            guard let pace = step.targetPace else { return "Run \(distance), no target pace." }
            return "Run \(distance) at \(RunFormat.pace(Double(pace)))."
        case .rest:
            return "Rest, \(RunFormat.spokenDuration(step.restSeconds))."
        }
    }
}
