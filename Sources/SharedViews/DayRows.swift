//
//  DayRows.swift
//  BocchiPlayer
//
//  The days of Schedule and History: the date in a column on the left, what the day holds beside it.
//

import SwiftUI
import KitaCore

/// A day and what it holds.
struct DayRow<Content: View>: View {
    let day: Date
    /// Said over the number instead of the weekday ("Yesterday").
    var name: String? = nil
    /// A line under the last day would separate it from nothing.
    var isLast = false
    @ViewBuilder let content: Content

    private var isToday: Bool { Calendar.current.isDateInToday(day) }

    var body: some View {
        // The date is laid over the cards' margin.
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, DayList.dateWidth + DayList.columnSpacing)
            .overlay(alignment: .topLeading) { date }
            // Part of the row, so scrolling to it leaves the gap above it.
            .padding(.vertical, DayList.spacing)
            .overlay(alignment: .bottom) {
                // Faint, and only as wide as the cards, as a list's lines leave out its icons.
                if !isLast { Divider().opacity(0.6).padding(.leading, DayList.dateWidth + DayList.columnSpacing) }
            }
    }

    /// The day's circle, which its number has to fit in.
    @ScaledMetric(relativeTo: .title2) private var circle: CGFloat = 32

    private var date: some View {
        VStack(spacing: 2) {
            Text(name ?? day.formatted(.dateTime.weekday(.abbreviated)))
                .font(.caption.weight(.medium))
                .foregroundStyle(isToday ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .fixedSize()
            Text(day.formatted(.dateTime.day()))
                .font(.title2.weight(isToday ? .semibold : .regular))
                .monospacedDigit()
                .foregroundStyle(isToday ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                .fixedSize()
                .frame(width: circle, height: circle)
                .background { if isToday { Circle().fill(.tint) } }
        }
        // As large as the column has room for.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .frame(width: DayList.dateWidth)
        .padding(.top, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(DayList.spokenDate(day))
        .accessibilityAddTraits(.isHeader)
    }
}

enum DayList {
    static let spacing: CGFloat = 14
    static let dateWidth: CGFloat = 52
    static let columnSpacing: CGFloat = 12

    /// "Today, Monday, December 21"
    static func spokenDate(_ day: Date, calendar: Calendar = .current) -> String {
        let date = day.formatted(.dateTime.weekday(.wide).month(.wide).day())
        if calendar.isDateInToday(day) { return "Today, \(date)" }
        return calendar.isDateInYesterday(day) ? "Yesterday, \(date)" : date
    }
}
