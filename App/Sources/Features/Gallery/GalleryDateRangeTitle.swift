import Foundation

/// 图库顶栏副标题：把当前可见项的最早 / 最晚日期格式化为简短范围文案。
/// 同一天：`今天` / `昨天` / `12月3日`；同月跨日：`12月1日 – 3日`；跨月：`11月28日 – 12月3日`；
/// 范围不在 `now` 所在年份时起点带年份（`2025年11月3日 – 15日`、`2025年10月3日 – 11月15日`），
/// 跨年时两端都带年份（`2025年12月28日 – 2026年1月2日`）。
nonisolated func galleryDateRangeTitle(
    _ range: ClosedRange<Date>,
    calendar: Calendar,
    now: Date
) -> String {
    let currentYear = calendar.component(.year, from: now)
    let lower = calendar.dateComponents([.year, .month, .day], from: range.lowerBound)
    let upper = calendar.dateComponents([.year, .month, .day], from: range.upperBound)
    let lowerYear = lower.year ?? currentYear
    let upperYear = upper.year ?? currentYear
    let lowerMonth = lower.month ?? 1
    let upperMonth = upper.month ?? 1
    let lowerDay = lower.day ?? 1
    let upperDay = upper.day ?? 1

    func dateText(year: Int, month: Int, day: Int, includesYear: Bool) -> String {
        let yearText = String(year)
        let monthText = String(month)
        let dayText = String(day)
        if includesYear {
            return String(localized: "\(yearText)年\(monthText)月\(dayText)日")
        }
        return String(localized: "\(monthText)月\(dayText)日")
    }

    if calendar.isDate(range.lowerBound, inSameDayAs: range.upperBound) {
        let startOfToday = calendar.startOfDay(for: now)
        if calendar.isDate(range.lowerBound, inSameDayAs: startOfToday) {
            return String(localized: "今天")
        }
        if let startOfYesterday = calendar.date(byAdding: .day, value: -1, to: startOfToday),
            calendar.isDate(range.lowerBound, inSameDayAs: startOfYesterday)
        {
            return String(localized: "昨天")
        }
        return dateText(year: lowerYear, month: lowerMonth, day: lowerDay, includesYear: lowerYear != currentYear)
    }

    let separator = " – "
    let crossesYears = lowerYear != upperYear
    let start = dateText(
        year: lowerYear,
        month: lowerMonth,
        day: lowerDay,
        includesYear: crossesYears || lowerYear != currentYear
    )
    if !crossesYears && lowerMonth == upperMonth {
        let endDayText = String(upperDay)
        return start + separator + String(localized: "\(endDayText)日")
    }
    return start + separator + dateText(year: upperYear, month: upperMonth, day: upperDay, includesYear: crossesYears)
}
