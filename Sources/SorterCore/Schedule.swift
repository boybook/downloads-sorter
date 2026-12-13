import Foundation

// MARK: - 定时调度计算

/// 定时整理的时间计算与对账逻辑（纯函数，便于单元测试）。
public enum ScheduleCalculator {
    /// 把时间对齐到整分钟（秒数归零）。
    /// `roundingUp` 为 true 时，只要包含非零秒或小数秒，就向上进位到下一整分钟。
    public static func alignToMinute(_ date: Date, roundingUp: Bool = false) -> Date {
        let t = date.timeIntervalSinceReferenceDate
        let aligned = roundingUp ? ceil(t / 60.0) * 60.0 : floor(t / 60.0) * 60.0
        return Date(timeIntervalSinceReferenceDate: aligned)
    }

    /// 严格晚于 `now` 的最早整分钟（用作手动调整时间的下限）。
    public static func minimumNextRun(after now: Date) -> Date {
        let t = now.timeIntervalSinceReferenceDate
        let nextMinute = (floor(t / 60.0) + 1.0) * 60.0
        return Date(timeIntervalSinceReferenceDate: nextMinute)
    }

    /// 按当前间隔计算默认的下次触发时间（从 `now` 起至少间隔 `intervalMinutes` 分钟，并对齐到整分钟）。
    public static func defaultNextRun(from now: Date, intervalMinutes: Int) -> Date {
        let interval = TimeInterval(max(1, intervalMinutes) * 60)
        return alignToMinute(now.addingTimeInterval(interval), roundingUp: true)
    }

    /// 校验并规范化用户手动选择的下次触发时间：归零秒数，且保证严格晚于 `now`。
    public static func normalizedManualNextRun(_ chosen: Date, now: Date) -> Date {
        let aligned = alignToMinute(chosen, roundingUp: false)
        return max(aligned, minimumNextRun(after: now))
    }

    /// 以 `scheduled` 为锚点，按 `intervalMinutes` 向后推进到严格晚于 `now` 的最早时间点。
    /// 当间隔为整天（如 24 小时）时按日历天数推进，避免跨夏令时偏移时间点。
    public static func advance(from scheduled: Date, now: Date, intervalMinutes: Int,
                               calendar: Calendar = .current) -> Date {
        let minutes = max(1, intervalMinutes)
        if minutes % 1440 == 0 {
            let dayStep = minutes / 1440
            if scheduled > now {
                return calendar.date(byAdding: .day, value: dayStep, to: scheduled)
                    ?? scheduled.addingTimeInterval(TimeInterval(minutes * 60))
            }
            let elapsedDays = max(0, Int(floor(now.timeIntervalSince(scheduled) / 86_400)))
            let steps = (elapsedDays / dayStep) + 1
            var candidate = calendar.date(byAdding: .day, value: steps * dayStep, to: scheduled)
                ?? scheduled.addingTimeInterval(TimeInterval(steps * minutes * 60))
            // 跨夏令时边界时，日历天可能比 86400s 略短或略长，微调确保严格 > now 且不跳过合法周期
            while candidate <= now {
                candidate = calendar.date(byAdding: .day, value: dayStep, to: candidate)
                    ?? candidate.addingTimeInterval(TimeInterval(minutes * 60))
            }
            while let earlier = calendar.date(byAdding: .day, value: -dayStep, to: candidate),
                  earlier > now, earlier > scheduled {
                candidate = earlier
            }
            return candidate
        }

        let interval = TimeInterval(minutes * 60)
        let elapsed = now.timeIntervalSince(scheduled)
        let steps = elapsed < 0 ? 1.0 : floor(elapsed / interval) + 1.0
        return scheduled.addingTimeInterval(steps * interval)
    }

    /// 对账结果：保证 `nextRun` 严格晚于 `now`，并指出是否错过了已到期的触发。
    public struct ReconcileResult: Equatable, Sendable {
        public let nextRun: Date
        public let missedDueRun: Bool

        public init(nextRun: Date, missedDueRun: Bool) {
            self.nextRun = nextRun
            self.missedDueRun = missedDueRun
        }
    }

    /// 在应用启动、系统唤醒、或系统时间变化时对账已保存的下次触发时间。
    public static func reconcile(savedNextRun: Date?, now: Date, intervalMinutes: Int,
                                 calendar: Calendar = .current) -> ReconcileResult {
        guard let saved = savedNextRun else {
            return ReconcileResult(nextRun: defaultNextRun(from: now, intervalMinutes: intervalMinutes),
                                   missedDueRun: false)
        }
        if saved > now {
            return ReconcileResult(nextRun: saved, missedDueRun: false)
        }
        return ReconcileResult(nextRun: advance(from: saved, now: now, intervalMinutes: intervalMinutes, calendar: calendar),
                               missedDueRun: true)
    }

    /// 把下次整理时间延后指定分钟数（若原时间已过期则以当前时间为基准）。
    public static func snooze(currentNextRun: Date?, byMinutes minutes: Int, now: Date) -> Date {
        let base = max(currentNextRun ?? now, now)
        let target = base.addingTimeInterval(TimeInterval(max(1, minutes) * 60))
        return max(alignToMinute(target, roundingUp: true), minimumNextRun(after: now))
    }

    /// 计算下一个指定整点（例如 09:00、23:00）：若今天的该时刻仍在未来则返回今天，否则返回明天。
    public static func nextTimeOfDay(hour: Int, minute: Int = 0, after now: Date,
                                     calendar: Calendar = .current) -> Date {
        let minAllowed = minimumNextRun(after: now)
        var comps = calendar.dateComponents([.year, .month, .day], from: now)
        comps.hour = hour
        comps.minute = minute
        comps.second = 0
        if let today = calendar.date(from: comps), today >= minAllowed {
            return today
        }
        if let tomorrowBase = calendar.date(byAdding: .day, value: 1, to: now) {
            var nextComps = calendar.dateComponents([.year, .month, .day], from: tomorrowBase)
            nextComps.hour = hour
            nextComps.minute = minute
            nextComps.second = 0
            if let tomorrow = calendar.date(from: nextComps) {
                return tomorrow
            }
        }
        return minAllowed
    }
}

// MARK: - 时间展示格式

/// 统一格式化“上次”与“下次”时间点，跨天时带日期前缀，避免把昨天或明天误看成今天。
public enum ScheduleFormatter {
    public static func format(_ date: Date, relativeTo now: Date = Date(),
                              includeToday: Bool = false,
                              calendar: Calendar = .current,
                              locale: Locale = .autoupdatingCurrent) -> String {
        let timeFormat = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        let time = date.formatted(timeFormat)

        if calendar.isDate(date, inSameDayAs: now) {
            return includeToday ? "今天 \(time)" : time
        }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
           calendar.isDate(date, inSameDayAs: tomorrow) {
            return "明天 \(time)"
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "昨天 \(time)"
        }

        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let nowYear = calendar.component(.year, from: now)
        let month = comps.month ?? 1
        let day = comps.day ?? 1
        if let year = comps.year, year != nowYear {
            return "\(year)年\(month)月\(day)日 \(time)"
        }
        return "\(month)月\(day)日 \(time)"
    }
}
