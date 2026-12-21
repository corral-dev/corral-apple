// swiftc -swift-version 6 -default-isolation MainActor macOS/Updates/MacUpdateCheckSchedule.swift scripts/test_mac_startup_updates.swift -o <temporary executable>
import Foundation

@main
struct StartupUpdateChecks {
    static func main() {
        let start = Date(timeIntervalSince1970: 10_000)
        let recentBeforeLaunch = start - 60
        var schedule = MacUpdateCheckSchedule(launchedAt: start)
        precondition(schedule.takeCheck(now: start, lastSparkleCheck: recentBeforeLaunch, enabled: true, canCheck: true))
        precondition(!schedule.takeCheck(now: start, lastSparkleCheck: recentBeforeLaunch, enabled: true, canCheck: true))
        precondition(!schedule.takeCheck(now: start + 1_799, lastSparkleCheck: start, enabled: true, canCheck: true))
        precondition(schedule.takeCheck(now: start + 1_800, lastSparkleCheck: start, enabled: true, canCheck: true))
        precondition(!schedule.takeCheck(now: start + 1_800, lastSparkleCheck: start, enabled: true, canCheck: true))
        print("PASS real restart despite previous recent check, activation/wake dedupe, exact 30-minute repeat")

        var manual = MacUpdateCheckSchedule(launchedAt: start)
        precondition(!manual.takeCheck(now: start + 1, lastSparkleCheck: start, enabled: true, canCheck: true))
        precondition(!manual.takeCheck(now: start + 1_800, lastSparkleCheck: start + 5, enabled: true, canCheck: true))
        precondition(manual.takeCheck(now: start + 1_805, lastSparkleCheck: start + 5, enabled: true, canCheck: true))
        print("PASS existing check in this process satisfies launch; later manual check resets cadence")

        var paused = MacUpdateCheckSchedule(launchedAt: start)
        precondition(!paused.takeCheck(now: start, lastSparkleCheck: nil, enabled: false, canCheck: true))
        precondition(!paused.takeCheck(now: start + 10, lastSparkleCheck: nil, enabled: true, canCheck: false))
        precondition(paused.delayAfterProbe(now: start + 10, lastSparkleCheck: nil) == 60)
        precondition(paused.takeCheck(now: start + 70, lastSparkleCheck: nil, enabled: true, canCheck: true))
        precondition(!paused.takeCheck(now: start + 1_870, lastSparkleCheck: nil, enabled: false, canCheck: true))
        print("PASS explicit automatic-check opt-out and busy session issue no network check")

        var cold = MacUpdateCheckSchedule(launchedAt: start)
        precondition(cold.takeCheck(now: start, lastSparkleCheck: nil, enabled: true, canCheck: true))
        precondition(cold.delayAfterProbe(now: start, lastSparkleCheck: nil) == 1_800)
        var clockRollback = MacUpdateCheckSchedule(launchedAt: start)
        precondition(clockRollback.takeCheck(now: start, lastSparkleCheck: start + 3_600, enabled: true, canCheck: true))
        print("PASS no-prior-check launch and future wall-clock sample")
    }
}
