import Foundation
import HealthKit
import LogCore

final class HealthKitReader: @unchecked Sendable {
    let store = HKHealthStore()

    static var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    // MARK: Units

    enum Units {
        static let count = HKUnit.count()
        static let meter = HKUnit.meter()
        static let kcal = HKUnit.kilocalorie()
        static let perMinute = HKUnit.count().unitDivided(by: HKUnit.minute())
        static let kg = HKUnit.gramUnit(with: .kilo)
        static let percent = HKUnit.percent()
        static let ms = HKUnit.secondUnit(with: .milli)
        static let vo2 = HKUnit.literUnit(with: .milli).unitDivided(by: HKUnit.gramUnit(with: .kilo).unitMultiplied(by: HKUnit.minute()))
        static let mgdl = HKUnit.gramUnit(with: .milli).unitDivided(by: HKUnit.literUnit(with: .deci))
        static let celsius = HKUnit.degreeCelsius()
        static let cm = HKUnit.meterUnit(with: .centi)
        static let minute = HKUnit.minute()
        static let liter = HKUnit.liter()
        static let gram = HKUnit.gram()
        static let milligram = HKUnit.gramUnit(with: .milli)
        static let mmHg = HKUnit.millimeterOfMercury()
        static let metersPerSecond = HKUnit.meter().unitDivided(by: HKUnit.second())
        static let watt = HKUnit.watt()
    }

    // MARK: Authorization

    static func readTypes(core: Bool) -> Set<HKObjectType> {
        var types: Set<HKObjectType> = [HKObjectType.workoutType(), HKCategoryType(.appleStandHour), HKCategoryType(.sleepAnalysis)]
        let coreIds: [HKQuantityTypeIdentifier] = [
            .stepCount, .distanceWalkingRunning, .activeEnergyBurned, .appleExerciseTime, .restingHeartRate,
            .heartRateVariabilitySDNN, .vo2Max, .bodyMass, .bodyFatPercentage,
        ]
        for id in coreIds { types.insert(HKQuantityType(id)) }
        if core { return types }
        let moreIds: [HKQuantityTypeIdentifier] = [
            .heartRate, .respiratoryRate, .oxygenSaturation, .bloodPressureSystolic, .bloodPressureDiastolic,
            .bloodGlucose, .bodyTemperature, .basalBodyTemperature, .appleSleepingWristTemperature, .height,
            .flightsClimbed, .distanceCycling, .basalEnergyBurned, .dietaryWater, .dietaryEnergyConsumed,
            // Food from MyFitnessPal and other apps that write nutrition to Health.
            .dietaryProtein, .dietaryCarbohydrates, .dietaryFatTotal, .dietaryFiber,
            // Intake, cardio recovery, and running mechanics for deeper correlation & ML.
            .dietaryCaffeine, .dietarySodium, .dietarySugar, .numberOfAlcoholicBeverages,
            .walkingHeartRateAverage, .heartRateRecoveryOneMinute,
            .runningSpeed, .runningPower, .runningStrideLength,
        ]
        for id in moreIds { types.insert(HKQuantityType(id)) }
        if #available(iOS 17.0, *) {
            types.insert(HKQuantityType(.timeInDaylight))
        }
        types.insert(HKCategoryType(.mindfulSession))
        types.insert(HKCharacteristicType(.dateOfBirth))
        // Note: Do NOT add HKCorrelationType(.bloodPressure) — HealthKit throws NSInvalidArgumentException
        // in requestAuthorization/statusForAuthorizationRequest; systolic & diastolic quantity types suffice.
        if #available(iOS 18.0, *) {
            types.insert(HKObjectType.stateOfMindType())
        }
        return types
    }

    /// On-device chronological age in fractional years from Apple Health Date of Birth,
    /// never uploaded or logged. Returns nil when HealthKit DOB is unavailable or not shared.
    func chronologicalAge(now: Date = Date()) -> Double? {
        guard Self.isAvailable,
              let dob = try? store.dateOfBirthComponents(),
              let birthDate = Calendar(identifier: .gregorian).date(from: dob) else { return nil }
        let years = now.timeIntervalSince(birthDate) / (365.2425 * 86400)
        guard years >= 13 && years <= 120 else { return nil }
        return years
    }

    /// HealthKit shows the sheet for new types and returns without a prompt for existing choices.
    /// This must be called in the foreground.
    @MainActor
    func requestReadAccess() async throws {
        do {
            try await requestAuthorization(core: false)
        } catch is CancellationError {
            throw CancellationError()
        } catch HealthSyncError.authorizationTimedOut {
            throw HealthSyncError.authorizationTimedOut
        } catch {
            try await requestAuthorization(core: true)
        }
    }

    @MainActor
    private func requestAuthorization(core: Bool) async throws {
        try Task.checkCancellation()
        let (responses, reply) = AsyncThrowingStream<Void, Error>.makeStream(bufferingPolicy: .bufferingOldest(1))
        defer { reply.finish() }
        store.requestAuthorization(toShare: [], read: Self.readTypes(core: core)) { success, error in
            if success {
                reply.yield(())
                reply.finish()
            } else {
                reply.finish(throwing: error ?? HealthSyncError.notAllowedYet)
            }
        }
        try await waitForHealthResponse(responses, timeout: .seconds(120), timeoutError: .authorizationTimedOut)
    }

    // MARK: Reads

    struct Read: Sendable {
        var samples: [HealthSample] = []
        var raw = 0
    }

    private func execute<Value: Sendable>(
        _: Value.Type,
        _ query: (AsyncThrowingStream<Value, Error>.Continuation) -> HKQuery
    ) async throws -> Value {
        let store = self.store
        return try await awaitHealthResponse { reply in
            let query = query(reply)
            reply.onTermination = { _ in store.stop(query) }
            store.execute(query)
        }
    }

    func stats(_ id: HKQuantityTypeIdentifier, _ unit: HKUnit, _ options: HKStatisticsOptions,
               _ start: Date, _ end: Date, _ startKey: String, _ endKey: String, on: Bool = true) async throws -> [String: HealthDayStat] {
        guard on, end > start else { return [:] }
        let type = HKQuantityType(id)
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        var interval = DateComponents(day: 1)
        interval.calendar = LogTime.calendar
        return try await execute([String: HealthDayStat].self) { reply in
            let query = HKStatisticsCollectionQuery(quantityType: type, quantitySamplePredicate: predicate, options: options,
                                                    anchorDate: start, intervalComponents: interval)
            query.initialResultsHandler = { _, collection, error in
                var out: [String: HealthDayStat] = [:]
                if error == nil, let collection {
                    for s in collection.statistics() where s.startDate >= start && s.startDate < end {
                        var stat = HealthDayStat()
                        if options.contains(.cumulativeSum) { stat.sum = s.sumQuantity()?.doubleValue(for: unit) }
                        if options.contains(.discreteAverage) { stat.average = s.averageQuantity()?.doubleValue(for: unit) }
                        if options.contains(.discreteMin) { stat.min = s.minimumQuantity()?.doubleValue(for: unit) }
                        if options.contains(.discreteMax) { stat.max = s.maximumQuantity()?.doubleValue(for: unit) }
                        guard stat.hasValue else { continue }
                        let key = LogTime.dayKey(s.startDate)
                        if key >= startKey && key <= endKey { out[key] = stat }
                    }
                }
                reply.yield(out)
                reply.finish()
            }
            return query
        }
    }

    static let foodSampleLimit = 2000

    /// Food samples for one window. `complete` is false when a food type hit `foodSampleLimit`,
    /// so the caller must not treat the list as the whole window.
    struct FoodRead: Sendable {
        var samples: [HealthFoodSample] = []
        var complete = true
    }

    /// Food samples (energy and macros) that started in the window, with their meal names, for
    /// HealthMeals.group. Throws when HealthKit reports an error (a locked phone, say), so a failed
    /// read is never mistaken for "no meals" and never replaces the server's meals.
    func foodSamples(startKey: String, endKey: String, now: Date = Date()) async throws -> FoodRead {
        let start = LogTime.startOfDay(startKey)
        let end = min(now, LogTime.startOfDay(LogTime.shift(endKey, 1)))
        guard end > start else { return FoodRead() }
        let kinds: [(HKQuantityTypeIdentifier, HKUnit, HealthFoodSample.Kind)] = [
            (.dietaryEnergyConsumed, Units.kcal, .kcal), (.dietaryProtein, Units.gram, .protein),
            (.dietaryCarbohydrates, Units.gram, .carbs), (.dietaryFatTotal, Units.gram, .fat), (.dietaryFiber, Units.gram, .fiber),
        ]
        return try await withThrowingTaskGroup(of: (Int, FoodRead).self) { group in
            for (index, (id, unit, kind)) in kinds.enumerated() {
                group.addTask {
                    let raw = try await self.checkedSamples(HKQuantityType(id), start, end, limit: Self.foodSampleLimit)
                    var samples: [HealthFoodSample] = []
                    for case let q as HKQuantitySample in raw where q.startDate >= start && q.startDate < end {
                        let md = q.metadata ?? [:]
                        let meal = (md["Meal"] as? String) ?? (md["meal"] as? String) ?? (md[HKMetadataKeyFoodType] as? String)
                        let src = q.sourceRevision.source
                        samples.append(HealthFoodSample(kind: kind, start: q.startDate, value: q.quantity.doubleValue(for: unit),
                                                        meal: meal, sourceName: src.name, sourceBundle: src.bundleIdentifier))
                    }
                    return (index, FoodRead(samples: samples, complete: raw.count < Self.foodSampleLimit))
                }
            }
            var reads = Array(repeating: FoodRead(), count: kinds.count)
            for try await (index, read) in group { reads[index] = read }
            return FoodRead(samples: reads.flatMap(\.samples), complete: reads.allSatisfy(\.complete))
        }
    }

    /// Samples overlapping [start, end], oldest first, at most `limit`. Throws on a HealthKit error.
    func checkedSamples(_ type: HKSampleType, _ start: Date, _ end: Date, limit: Int) async throws -> [HKSample] {
        try await samples(type, start, end, limit: limit, requireComplete: true)
    }

    /// Samples overlapping [start, end], oldest first, at most `limit`. Throws on a HealthKit error.
    func checkedSamples(_ type: HKSampleType, _ start: Date, _ end: Date, limit: Int) async throws -> [HKSample] {
        guard end > start else { return [] }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: [])
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)
        let store = self.store
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[HKSample], Error>) in
            let query = HKSampleQuery(sampleType: type, predicate: predicate, limit: limit, sortDescriptors: [sort]) { _, results, error in
                if let error, (error as? HKError)?.code != .errorNoData {
                    cont.resume(throwing: HealthSyncError.readFailed)
                } else {
                    cont.resume(returning: results ?? [])
                }
            }
            store.execute(query)
        }
    }

    /// Samples overlapping [start, end], oldest first, at most `limit`.
    func samples(_ type: HKSampleType, _ start: Date, _ end: Date,
                 limit: Int = HealthAggregate.sampleLimit, requireComplete: Bool = false) async throws -> [HKSample] {
        guard end > start else { return [] }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: [])
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)
        return try await execute([HKSample].self) { reply in
            HKSampleQuery(sampleType: type, predicate: predicate, limit: limit, sortDescriptors: [sort]) { _, results, error in
                if requireComplete, let error, (error as? HKError)?.code != .errorNoData {
                    reply.finish(throwing: HealthSyncError.readFailed)
                } else {
                    reply.yield(results ?? [])
                    reply.finish()
                }
            }
        }
    }

    static func source(_ s: HKSample) -> String {
        let src = s.sourceRevision.source
        if !src.bundleIdentifier.isEmpty { return src.bundleIdentifier }
        return src.name.isEmpty ? "?" : src.name
    }

    func quantity(_ id: HKQuantityTypeIdentifier, _ unit: HKUnit, _ unitName: String,
                  _ start: Date, _ end: Date, on: Bool = true) async throws -> Read {
        guard on else { return Read() }
        let raw = try await samples(HKQuantityType(id), start, end)
        var out = Read(raw: raw.count)
        for case let q as HKQuantitySample in raw where q.quantity.is(compatibleWith: unit) {
            let v = q.quantity.doubleValue(for: unit)
            guard v.isFinite else { continue }
            out.samples.append(HealthSample(start: q.startDate, end: q.endDate, value: v, unit: unitName, source: Self.source(q)))
        }
        return out
    }

    /// Core sleep is "light".
    static func sleepState(_ value: Int) -> String? {
        switch value {
        case HKCategoryValueSleepAnalysis.inBed.rawValue: return "inBed"
        case HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue: return "asleep"
        case HKCategoryValueSleepAnalysis.awake.rawValue: return "awake"
        case HKCategoryValueSleepAnalysis.asleepCore.rawValue: return "light"
        case HKCategoryValueSleepAnalysis.asleepDeep.rawValue: return "deep"
        case HKCategoryValueSleepAnalysis.asleepREM.rawValue: return "rem"
        default: return nil
        }
    }

    func sleep(_ start: Date, _ end: Date) async throws -> Read {
        let raw = try await samples(HKCategoryType(.sleepAnalysis), start, end)
        var out = Read(raw: raw.count)
        for case let c as HKCategorySample in raw {
            let minutes = c.endDate.timeIntervalSince(c.startDate) / 60
            guard minutes.isFinite else { continue }
            out.samples.append(HealthSample(start: c.startDate, end: c.endDate, value: minutes, unit: "minute",
                                            source: Self.source(c), sleepState: Self.sleepState(c.value)))
        }
        return out
    }

    /// Stand hours: 1 for an hour you stood, 0 otherwise (summed per day per source).
    func standHours(_ start: Date, _ end: Date, on: Bool) async throws -> Read {
        guard on else { return Read() }
        let raw = try await samples(HKCategoryType(.appleStandHour), start, end)
        var out = Read(raw: raw.count)
        for case let c as HKCategorySample in raw {
            let stood = c.value == HKCategoryValueAppleStandHour.stood.rawValue
            out.samples.append(HealthSample(start: c.startDate, end: c.endDate, value: stood ? 1 : 0, unit: "count", source: Self.source(c)))
        }
        return out
    }

    /// Mindful sessions as minutes.
    func mindful(_ start: Date, _ end: Date) async throws -> Read {
        let raw = try await samples(HKCategoryType(.mindfulSession), start, end)
        var out = Read(raw: raw.count)
        for case let c as HKCategorySample in raw {
            let minutes = c.endDate.timeIntervalSince(c.startDate) / 60
            guard minutes.isFinite else { continue }
            out.samples.append(HealthSample(start: c.startDate, end: c.endDate, value: minutes, unit: "minute", source: Self.source(c)))
        }
        return out
    }

    /// Blood pressure correlations that have both parts.
    func bloodPressure(_ start: Date, _ end: Date) async throws -> Read {
        let raw = try await samples(HKCorrelationType(.bloodPressure), start, end)
        var out = Read(raw: raw.count)
        let sysType = HKQuantityType(.bloodPressureSystolic)
        let diaType = HKQuantityType(.bloodPressureDiastolic)
        for case let c as HKCorrelation in raw {
            guard let sysSample = c.objects(for: sysType).first as? HKQuantitySample,
                  let diaSample = c.objects(for: diaType).first as? HKQuantitySample else { continue }
            let sys = sysSample.quantity.doubleValue(for: Units.mmHg)
            let dia = diaSample.quantity.doubleValue(for: Units.mmHg)
            guard sys.isFinite, dia.isFinite else { continue }
            out.samples.append(HealthSample(start: c.startDate, end: c.endDate, value: sys, unit: "mmHg", source: Self.source(c),
                                            systolic: sys, diastolic: dia))
        }
        return out
    }

    /// State of Mind valences (-1 to 1), iOS 18 and later.
    func stateOfMind(_ start: Date, _ end: Date) async throws -> Read {
        if #available(iOS 18.0, *) {
            let raw = try await samples(HKObjectType.stateOfMindType(), start, end)
            var out = Read(raw: raw.count)
            for case let m as HKStateOfMind in raw where m.valence.isFinite {
                out.samples.append(HealthSample(start: m.startDate, end: m.endDate, value: m.valence, unit: "valence", source: Self.source(m)))
            }
            return out
        }
        return Read()
    }

    func workouts(_ start: Date, _ end: Date) async throws -> [HealthWorkoutSample] {
        let raw = try await samples(HKObjectType.workoutType(), start, end, limit: HealthAggregate.workoutLimit)
        let walk = HKQuantityType(.distanceWalkingRunning)
        let cycle = HKQuantityType(.distanceCycling)
        let energy = HKQuantityType(.activeEnergyBurned)
        var out: [HealthWorkoutSample] = []
        for case let w as HKWorkout in raw {
            out.append(HealthWorkoutSample(
                start: w.startDate,
                end: w.endDate,
                type: Self.workoutName(w.workoutActivityType),
                durationSeconds: w.duration.isFinite ? Int(w.duration) : 0,
                distanceMeters: w.statistics(for: walk)?.sumQuantity()?.doubleValue(for: Units.meter)
                    ?? w.statistics(for: cycle)?.sumQuantity()?.doubleValue(for: Units.meter),
                energyKcal: w.statistics(for: energy)?.sumQuantity()?.doubleValue(for: Units.kcal),
                indoor: Self.metadataText(w.metadata?[HKMetadataKeyIndoorWorkout])
            ))
        }
        return out
    }

    static func metadataText(_ value: Any?) -> String? {
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return n.stringValue }
        return nil
    }

    // MARK: A window

    ///   includeDays  read the per-day totals for log.daily_health
    ///   weightStart  read weigh-ins and body fat from this time (a scale may only sync weekly)
    ///   skipWeights  leave weigh-ins and body fat out
    func collect(startKey: String, endKey: String, includeDays: Bool, weightStart: Date?, skipWeights: Bool,
                 now: Date = Date()) async throws -> HealthBatch {
        let start = LogTime.startOfDay(startKey)
        let end = min(now, LogTime.startOfDay(LogTime.shift(endKey, 1)))
        // Sleep is read a little past both edges so a night is never cut in half.
        let sleepFrom = start.addingTimeInterval(-18 * 3600)
        let sleepTo = min(now, end.addingTimeInterval(14 * 3600))
        let weightFrom = weightStart ?? start
        let d = includeDays
        let w = !skipWeights
        let a = startKey
        let b = endKey

        // One group keeps all reads concurrent and cancels the rest when any read times out.
        typealias Update = @Sendable (inout HealthWindowSamples) -> Void
        let s = try await withThrowingTaskGroup(of: Update.self) { group in
            func read<Value: Sendable>(
                _ field: WritableKeyPath<HealthWindowSamples, Value> & Sendable,
                _ load: @escaping @Sendable () async throws -> Value
            ) {
                group.addTask {
                    let value = try await load()
                    return { $0[keyPath: field] = value }
                }
            }
            func readSamples(
                _ field: WritableKeyPath<HealthWindowSamples, [HealthSample]> & Sendable,
                _ load: @escaping @Sendable () async throws -> Read
            ) {
                group.addTask {
                    let result = try await load()
                    return {
                        $0[keyPath: field] = result.samples
                        $0.maxCount = max($0.maxCount, result.raw)
                    }
                }
            }

            read(\.steps) { try await self.stats(.stepCount, Units.count, [.cumulativeSum], start, end, a, b, on: d) }
            read(\.distance) { try await self.stats(.distanceWalkingRunning, Units.meter, [.cumulativeSum], start, end, a, b, on: d) }
            read(\.active) { try await self.stats(.activeEnergyBurned, Units.kcal, [.cumulativeSum], start, end, a, b) }
            read(\.restingHr) { try await self.stats(.restingHeartRate, Units.perMinute, [.discreteAverage], start, end, a, b, on: d) }
            read(\.heartRate) { try await self.stats(.heartRate, Units.perMinute, [.discreteAverage, .discreteMin, .discreteMax], start, end, a, b) }
            read(\.water) { try await self.stats(.dietaryWater, Units.liter, [.cumulativeSum], start, end, a, b) }
            read(\.dietary) { try await self.stats(.dietaryEnergyConsumed, Units.kcal, [.cumulativeSum], start, end, a, b) }
            read(\.protein) { try await self.stats(.dietaryProtein, Units.gram, [.cumulativeSum], start, end, a, b) }
            read(\.carbs) { try await self.stats(.dietaryCarbohydrates, Units.gram, [.cumulativeSum], start, end, a, b) }
            read(\.fat) { try await self.stats(.dietaryFatTotal, Units.gram, [.cumulativeSum], start, end, a, b) }
            read(\.fiber) { try await self.stats(.dietaryFiber, Units.gram, [.cumulativeSum], start, end, a, b) }
            read(\.caffeine) { try await self.stats(.dietaryCaffeine, Units.milligram, [.cumulativeSum], start, end, a, b) }
            read(\.sodium) { try await self.stats(.dietarySodium, Units.milligram, [.cumulativeSum], start, end, a, b) }
            read(\.sugar) { try await self.stats(.dietarySugar, Units.gram, [.cumulativeSum], start, end, a, b) }
            read(\.alcohol) { try await self.stats(.numberOfAlcoholicBeverages, Units.count, [.cumulativeSum], start, end, a, b) }
            read(\.daylight) { try await self.daylightStats(start, end, a, b) }
            read(\.hrRecovery) { try await self.stats(.heartRateRecoveryOneMinute, Units.perMinute, [.discreteAverage], start, end, a, b) }
            read(\.walkingHr) { try await self.stats(.walkingHeartRateAverage, Units.perMinute, [.discreteAverage], start, end, a, b) }
            read(\.runningSpeed) { try await self.stats(.runningSpeed, Units.metersPerSecond, [.discreteAverage], start, end, a, b) }
            read(\.runningPower) { try await self.stats(.runningPower, Units.watt, [.discreteAverage], start, end, a, b) }
            read(\.runningStride) { try await self.stats(.runningStrideLength, Units.meter, [.discreteAverage], start, end, a, b) }
            readSamples(\.exercise) { try await self.quantity(.appleExerciseTime, Units.minute, "minute", start, end, on: d) }
            readSamples(\.stand) { try await self.standHours(start, end, on: d) }
            readSamples(\.vo2) { try await self.quantity(.vo2Max, Units.vo2, "mL/min/kg", start, end, on: d) }
            readSamples(\.hrv) { try await self.quantity(.heartRateVariabilitySDNN, Units.ms, "millisecond", start, end, on: d) }
            readSamples(\.sleep) { try await self.sleep(sleepFrom, sleepTo) }
            readSamples(\.basal) { try await self.quantity(.basalEnergyBurned, Units.kcal, "kilocalorie", start, end) }
            readSamples(\.flights) { try await self.quantity(.flightsClimbed, Units.count, "count", start, end) }
            readSamples(\.cycling) { try await self.quantity(.distanceCycling, Units.meter, "meter", start, end) }
            readSamples(\.glucose) { try await self.quantity(.bloodGlucose, Units.mgdl, "mg/dL", start, end) }
            readSamples(\.bodyTemp) { try await self.quantity(.bodyTemperature, Units.celsius, "celsius", start, end) }
            readSamples(\.basalTemp) { try await self.quantity(.basalBodyTemperature, Units.celsius, "celsius", start, end) }
            readSamples(\.wristTemp) { try await self.quantity(.appleSleepingWristTemperature, Units.celsius, "celsius", start, end) }
            readSamples(\.resp) { try await self.quantity(.respiratoryRate, Units.perMinute, "bpm", start, end) }
            readSamples(\.spo2) { try await self.quantity(.oxygenSaturation, Units.percent, "percent", start, end) }
            readSamples(\.bloodPressure) { try await self.bloodPressure(start, end) }
            readSamples(\.mindful) { try await self.mindful(start, end) }
            readSamples(\.mood) { try await self.stateOfMind(start, end) }
            readSamples(\.height) { try await self.quantity(.height, Units.cm, "centimeter", start, end) }
            readSamples(\.weights) { try await self.quantity(.bodyMass, Units.kg, "kilogram", weightFrom, end, on: w) }
            readSamples(\.bodyFat) { try await self.quantity(.bodyFatPercentage, Units.percent, "percent", weightFrom, end, on: w) }
            read(\.workouts) { try await self.workouts(start, end) }

            var samples = HealthWindowSamples()
            for try await update in group { update(&samples) }
            samples.truncated = samples.maxCount >= HealthAggregate.sampleLimit
            return samples
        }
        return HealthAggregate.collect(s, startKey: startKey, endKey: endKey, includeDays: includeDays)
    }

    // MARK: Workout names

    private func daylightStats(_ start: Date, _ end: Date, _ startKey: String, _ endKey: String) async throws -> [String: HealthDayStat] {
        if #available(iOS 17.0, *) {
            return try await self.stats(.timeInDaylight, Units.minute, [.cumulativeSum], start, end, startKey, endKey)
        }
        return [:]
    }

    static func workoutName(_ t: HKWorkoutActivityType) -> String {
        switch t {
        case .running: return "running"
        case .cycling: return "cycling"
        case .walking: return "walking"
        case .swimming: return "swimming"
        case .yoga: return "yoga"
        case .traditionalStrengthTraining: return "strength training"
        case .hiking: return "hiking"
        case .tennis: return "tennis"
        case .basketball: return "basketball"
        case .soccer: return "soccer"
        case .americanFootball: return "american football"
        case .archery: return "archery"
        case .australianFootball: return "australian football"
        case .badminton: return "badminton"
        case .barre: return "barre"
        case .baseball: return "baseball"
        case .bowling: return "bowling"
        case .boxing: return "boxing"
        case .climbing: return "climbing"
        case .cooldown: return "cooldown"
        case .coreTraining: return "core training"
        case .cricket: return "cricket"
        case .crossCountrySkiing: return "cross country skiing"
        case .crossTraining: return "cross training"
        case .curling: return "curling"
        case .discSports: return "disc sports"
        case .downhillSkiing: return "downhill skiing"
        case .elliptical: return "elliptical"
        case .equestrianSports: return "equestrian sports"
        case .fencing: return "fencing"
        case .fishing: return "fishing"
        case .fitnessGaming: return "fitness gaming"
        case .flexibility: return "flexibility"
        case .functionalStrengthTraining: return "functional strength training"
        case .golf: return "golf"
        case .gymnastics: return "gymnastics"
        case .handball: return "handball"
        case .handCycling: return "hand cycling"
        case .highIntensityIntervalTraining: return "high intensity interval training"
        case .hockey: return "hockey"
        case .hunting: return "hunting"
        case .jumpRope: return "jump rope"
        case .kickboxing: return "kickboxing"
        case .lacrosse: return "lacrosse"
        case .martialArts: return "martial arts"
        case .mindAndBody: return "mind and body"
        case .mixedCardio: return "mixed cardio"
        case .paddleSports: return "paddle sports"
        case .pickleball: return "pickleball"
        case .pilates: return "pilates"
        case .play: return "play"
        case .preparationAndRecovery: return "preparation and recovery"
        case .racquetball: return "racquetball"
        case .rowing: return "rowing"
        case .rugby: return "rugby"
        case .sailing: return "sailing"
        case .skatingSports: return "skating sports"
        case .snowboarding: return "snowboarding"
        case .snowSports: return "snow sports"
        case .softball: return "softball"
        case .squash: return "squash"
        case .stairs: return "stairs"
        case .stepTraining: return "step training"
        case .surfingSports: return "surfing sports"
        case .tableTennis: return "table tennis"
        case .taiChi: return "tai chi"
        case .trackAndField: return "track and field"
        case .volleyball: return "volleyball"
        case .waterFitness: return "water fitness"
        case .waterPolo: return "water polo"
        case .waterSports: return "water sports"
        case .wheelchairRunPace: return "wheelchair run pace"
        case .wheelchairWalkPace: return "wheelchair walk pace"
        case .wrestling: return "wrestling"
        case .cardioDance: return "cardio dance"
        case .socialDance: return "social dance"
        case .transition: return "transition"
        case .underwaterDiving: return "underwater diving"
        default:
            // The deprecated .dance has no non-deprecated spelling; compare its raw value (14).
            return t.rawValue == 14 ? "dance" : "other"
        }
    }
}
