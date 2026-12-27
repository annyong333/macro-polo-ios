import Foundation
import HealthKit

// Reads Apple Health and sends it to the website's /api/health, which turns it into one record per day.
//   - Sleep goes up as raw samples (start, end, stage); the server measures each night, so the rules
//     for overlaps and naps live in one place and can change without a new app build.
//   - Heart rate variability, resting heart rate, exercise minutes and active calories go up as one
//     number per day. Apple's daily totals already merge the Watch and the phone without double counting.
//   - Scale readings and workouts go up one by one with their Apple Health id; the server picks the day's
//     weight and merges a workout that both the Watch and the machine's app recorded.
// The first sync sends the last 90 days; after that, the days since the last sync plus a two-day overlap.
// Sending a day twice is harmless: the server merges, it never adds things up twice.
@MainActor
final class HealthSync: ObservableObject {
    static let shared = HealthSync()
    static let site = Shared.site

    enum Reason { case appOpened, background }
    enum SyncError: LocalizedError {
        case signedOut, server(Int)
        var errorDescription: String? {
            switch self {
            case .signedOut: return "the site's passcode was refused"
            case .server(let code): return "the site answered \(code)"
            }
        }
    }

    @Published var note: String?
    private let store = HKHealthStore()
    private let defaults = UserDefaults.standard
    private var running = false
    private var noteTask: Task<Void, Never>?

    var token: String? {
        get { defaults.string(forKey: "token") }
        set { defaults.set(newValue, forKey: "token") }
    }
    private var lastSync: Date? {
        get { defaults.object(forKey: "lastSync") as? Date }
        set { defaults.set(newValue, forKey: "lastSync") }
    }

    // Goes up when the app starts reading something new, so the next sync sends 90 days again and fills it in.
    private static let dataVersion = 2
    private var sentVersion: Int {
        get { defaults.integer(forKey: "sentVersion") }
        set { defaults.set(newValue, forKey: "sentVersion") }
    }

    private static let sleepType = HKCategoryType(.sleepAnalysis)
    private static let weightType = HKQuantityType(.bodyMass)
    private static let fatType = HKQuantityType(.bodyFatPercentage)
    private static let extraRead: [HKObjectType] = [weightType, fatType, HKObjectType.workoutType(),
        HKQuantityType(.distanceWalkingRunning), HKQuantityType(.distanceCycling)]
    private static let daily: [(type: HKQuantityType, options: HKStatisticsOptions, unit: HKUnit, key: String)] = [
        (HKQuantityType(.heartRateVariabilitySDNN), .discreteAverage, .secondUnit(with: .milli), "hrv"),
        (HKQuantityType(.restingHeartRate), .discreteAverage, .count().unitDivided(by: .minute()), "rhr"),
        (HKQuantityType(.appleExerciseTime), .cumulativeSum, .minute(), "exMin"),
        (HKQuantityType(.activeEnergyBurned), .cumulativeSum, .kilocalorie(), "activeKcal"),
    ]
    private static var readTypes: Set<HKObjectType> { Set([sleepType as HKObjectType] + daily.map { $0.type as HKObjectType } + extraRead) }

    func run(reason: Reason) async {
        guard HKHealthStore.isHealthDataAvailable(), let token, !running else { return }
        // Switching back to the app often shouldn't resend everything each time.
        if reason == .appOpened, sentVersion >= Self.dataVersion, let last = lastSync, Date().timeIntervalSince(last) < 10 * 60 { return }
        running = true
        defer { running = false }
        do {
            // Asks for permission the first time only; after that it returns straight away.
            if reason == .appOpened { try await store.requestAuthorization(toShare: [], read: Self.readTypes) }
            let cal = Calendar.current
            let upToDate = sentVersion >= Self.dataVersion ? lastSync : nil
            let days = upToDate.map { min(90, max(3, Int(Date().timeIntervalSince($0) / 86_400) + 2)) } ?? 90
            let start = cal.date(byAdding: .day, value: -days, to: cal.startOfDay(for: Date()))!
            let samples = try await sleepSamples(since: start)
            let numbers = await dailyNumbers(since: start)
            // No scale readings, no workouts or no permission just means an empty list.
            let weights = (try? await weightReadings(since: start)) ?? []
            let workouts = (try? await self.workouts(since: start)) ?? []
            let nights = try await upload(token: token, samples: samples, daily: numbers, weights: weights, workouts: workouts)
            lastSync = Date()
            // Only an open app can ask for the new permissions, so a background sync doesn't count as the refill.
            if reason == .appOpened { sentVersion = Self.dataVersion }
            if reason == .appOpened {
                show(nights > 0 ? "Apple Health synced · \(nights) night\(nights == 1 ? "" : "s") of sleep" : "Apple Health synced")
            }
        } catch {
            // With the phone locked, Health can't be read at all; that's expected in the background.
            if reason == .appOpened { show("Health sync didn't work: \(error.localizedDescription)") }
        }
    }

    // Wakes the app when Health gets new sleep, a new resting heart rate, a weigh-in or a finished workout.
    func startBackgroundDelivery() {
        guard HKHealthStore.isHealthDataAvailable() else { return }
        let types: [HKSampleType] = [Self.sleepType, HKQuantityType(.restingHeartRate), Self.weightType, HKObjectType.workoutType()]
        for type in types {
            let query = HKObserverQuery(sampleType: type, predicate: nil) { _, done, error in
                guard error == nil else { done(); return }
                Task { @MainActor in
                    await HealthSync.shared.run(reason: .background)
                    done()
                }
            }
            store.execute(query)
            store.enableBackgroundDelivery(for: type, frequency: .immediate) { _, _ in }
        }
    }

    private func sleepSamples(since start: Date) async throws -> [[String: String]] {
        // One extra day back, so a night that began before the window is sent whole.
        let from = Calendar.current.date(byAdding: .day, value: -1, to: start)!
        let query = HKSampleQueryDescriptor(
            predicates: [.categorySample(type: Self.sleepType, predicate: HKQuery.predicateForSamples(withStart: from, end: nil))],
            sortDescriptors: [SortDescriptor(\.startDate)])
        let rows = try await query.result(for: store)
        // Times keep the phone's own offset (2026-11-29T00:04:56-05:00); the server reads local dates from it.
        let iso = ISO8601DateFormatter()
        iso.timeZone = .current
        iso.formatOptions = [.withInternetDateTime]
        return rows.compactMap { s in
            guard let stage = Self.stageName(s.value) else { return nil }
            return ["type": "Sleep", "start": iso.string(from: s.startDate), "end": iso.string(from: s.endDate), "value": stage]
        }
    }

    // Times keep the phone's own offset, like the sleep samples; the server reads local dates from it.
    private static func localTime() -> ISO8601DateFormatter {
        let iso = ISO8601DateFormatter()
        iso.timeZone = .current
        iso.formatOptions = [.withInternetDateTime]
        return iso
    }

    private func weightReadings(since start: Date) async throws -> [[String: Any]] {
        let window = HKQuery.predicateForSamples(withStart: start, end: nil)
        let weights = try await HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: Self.weightType, predicate: window)],
            sortDescriptors: [SortDescriptor(\.startDate)]).result(for: store)
        let fats = (try? await HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: Self.fatType, predicate: window)],
            sortDescriptors: [SortDescriptor(\.startDate)]).result(for: store)) ?? []
        let iso = Self.localTime()
        return weights.map { w in
            var row: [String: Any] = ["id": w.uuid.uuidString, "start": iso.string(from: w.startDate),
                                      "lb": w.quantity.doubleValue(for: .pound())]
            // A smart scale saves body fat as its own reading, within moments of the weight.
            if let f = fats.first(where: { abs($0.startDate.timeIntervalSince(w.startDate)) < 120 }) {
                row["fatPct"] = f.quantity.doubleValue(for: .percent()) * 100
            }
            return row
        }
    }

    private func workouts(since start: Date) async throws -> [[String: Any]] {
        let rows = try await HKSampleQueryDescriptor(
            predicates: [.workout(HKQuery.predicateForSamples(withStart: start, end: nil))],
            sortDescriptors: [SortDescriptor(\.startDate)]).result(for: store)
        let iso = Self.localTime()
        return rows.map { w in
            var row: [String: Any] = ["id": w.uuid.uuidString, "start": iso.string(from: w.startDate), "end": iso.string(from: w.endDate),
                                      "minutes": w.duration / 60, "kind": Self.kindName(w.workoutActivityType),
                                      "source": w.sourceRevision.source.name]
            if let q = w.statistics(for: HKQuantityType(.activeEnergyBurned))?.sumQuantity() {
                row["kcal"] = q.doubleValue(for: .kilocalorie())
            }
            for type in [HKQuantityType(.distanceWalkingRunning), HKQuantityType(.distanceCycling)] {
                if let q = w.statistics(for: type)?.sumQuantity() { row["miles"] = q.doubleValue(for: .mile()) }
            }
            return row
        }
    }

    private static func kindName(_ type: HKWorkoutActivityType) -> String {
        switch type {
        case .traditionalStrengthTraining, .functionalStrengthTraining: return "Strength"
        case .cycling: return "Cycling"
        case .walking: return "Walking"
        case .running: return "Running"
        case .boxing, .kickboxing: return "Boxing"
        case .highIntensityIntervalTraining: return "HIIT"
        case .yoga: return "Yoga"
        case .coreTraining: return "Core"
        case .rowing: return "Rowing"
        case .swimming: return "Swimming"
        case .hiking: return "Hiking"
        case .cooldown: return "Cooldown"
        case .flexibility: return "Stretching"
        default: return "Workout"
        }
    }

    private static func stageName(_ raw: Int) -> String? {
        guard let v = HKCategoryValueSleepAnalysis(rawValue: raw) else { return nil }
        switch v {
        case .inBed: return "In Bed"
        case .awake: return "Awake"
        case .asleepCore: return "Core"
        case .asleepDeep: return "Deep"
        case .asleepREM: return "REM"
        case .asleepUnspecified: return "Asleep"
        @unknown default: return nil
        }
    }

    private func dailyNumbers(since start: Date) async -> [[String: Any]] {
        let cal = Calendar.current
        let fmt = DateFormatter()
        fmt.calendar = cal
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = .current
        fmt.dateFormat = "yyyy-MM-dd"
        var byDay: [String: [String: Any]] = [:]
        for item in Self.daily {
            let query = HKStatisticsCollectionQueryDescriptor(
                predicate: .quantitySample(type: item.type, predicate: HKQuery.predicateForSamples(withStart: start, end: nil)),
                options: item.options, anchorDate: cal.startOfDay(for: start), intervalComponents: DateComponents(day: 1))
            // A type with no data, or no permission, is just skipped.
            guard let stats = try? await query.result(for: store) else { continue }
            for s in stats.statistics() {
                let q = item.options == .cumulativeSum ? s.sumQuantity() : s.averageQuantity()
                guard let q else { continue }
                let day = fmt.string(from: s.startDate)
                byDay[day, default: ["date": day]][item.key] = q.doubleValue(for: item.unit)
            }
        }
        return Array(byDay.values)
    }

    private struct Reply: Decodable { let nights: [String]? }

    // Returns how many nights of sleep the server filled in.
    private func upload(token: String, samples: [[String: String]], daily: [[String: Any]],
                        weights: [[String: Any]], workouts: [[String: Any]]) async throws -> Int {
        var req = URLRequest(url: Self.site.appendingPathComponent("api/health"))
        req.httpMethod = "POST"
        req.timeoutInterval = 60
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(token, forHTTPHeaderField: "x-app-token")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["samples": samples, "daily": daily, "weights": weights, "workouts": workouts] as [String: Any])
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { throw SyncError.signedOut }
        guard code == 200 else { throw SyncError.server(code) }
        return (try? JSONDecoder().decode(Reply.self, from: data))?.nights?.count ?? 0
    }

    private func show(_ text: String) {
        note = text
        noteTask?.cancel()
        noteTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { note = nil }
        }
    }
}
