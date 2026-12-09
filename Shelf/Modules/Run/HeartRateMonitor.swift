import Foundation
import HealthKit

/// Live heart rate from AirPods Pro 3 (or a paired Apple Watch).
///
/// iOS only streams AirPods heart rate to an app that runs an `HKWorkoutSession`
/// (available on iPhone since iOS 26), so this starts one for the duration of the run
/// and reads heart rate off its live builder. The workout is discarded at the end:
/// nothing is saved to Apple Health by this app.
@MainActor
final class HeartRateMonitor: NSObject {
    /// HealthKit can only be signed by a paid Apple Developer account, so live heart rate is
    /// off unless `LIVE_HEART_RATE` is set in project.yml. Without it, see `HeartRateImport`.
    static let isEnabled: Bool = {
        #if LIVE_HEART_RATE
        return true
        #else
        return false
        #endif
    }()

    var onHeartRate: (@MainActor (Double) -> Void)?

    private let store = HKHealthStore()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?

    /// Asks for Health permission the first time. Without it (or in the simulator)
    /// the run still works, just without heart rate.
    func start() async {
        guard Self.isEnabled, HKHealthStore.isHealthDataAvailable() else { return }
        do {
            // Starting a workout session requires write access to workouts, even though we never save one.
            try await store.requestAuthorization(
                toShare: [HKWorkoutType.workoutType()],
                read: [HKQuantityType(.heartRate)]
            )
            let configuration = HKWorkoutConfiguration()
            configuration.activityType = .running
            configuration.locationType = .outdoor

            let session = try HKWorkoutSession(healthStore: store, configuration: configuration)
            let builder = session.associatedWorkoutBuilder()
            builder.dataSource = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: configuration)
            session.delegate = self
            builder.delegate = self
            self.session = session
            self.builder = builder

            let now = Date()
            session.startActivity(with: now)
            try await builder.beginCollection(at: now)
        } catch {
            print("Heart rate unavailable: \(error)")
        }
    }

    func pause() { session?.pause() }
    func resume() { session?.resume() }

    func stop() async {
        guard let session, let builder else { return }
        session.end()
        try? await builder.endCollection(at: .now)
        builder.discardWorkout()
        self.session = nil
        self.builder = nil
    }
}

extension HeartRateMonitor: HKLiveWorkoutBuilderDelegate {
    nonisolated func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>) {
        let heartRate = HKQuantityType(.heartRate)
        guard collectedTypes.contains(heartRate),
              let quantity = workoutBuilder.statistics(for: heartRate)?.mostRecentQuantity()
        else { return }
        let bpm = quantity.doubleValue(for: .count().unitDivided(by: .minute()))
        Task { @MainActor in self.onHeartRate?(bpm) }
    }

    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}
}

extension HeartRateMonitor: HKWorkoutSessionDelegate {
    nonisolated func workoutSession(
        _ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState,
        from fromState: HKWorkoutSessionState, date: Date
    ) {}

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: any Error) {
        print("Workout session failed: \(error)")
    }
}
