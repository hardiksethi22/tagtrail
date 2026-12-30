import SwiftUI
import TagTrailCore

struct SightingTimelineView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @FocusState.Binding var searchFocused: Bool

    private enum FeedState: Equatable {
        case emptyNoData
        case emptyWindow
        case noMatches
        case list
    }

    private var feedState: FeedState {
        if model.observations.isEmpty {
            return model.latestObservation != nil ? .emptyWindow : .emptyNoData
        }
        if model.filteredGroups.isEmpty {
            return .noMatches
        }
        return .list
    }

    private var hasSearchQuery: Bool {
        !model.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var compactCountLabel: String {
        if hasSearchQuery {
            return "\(model.filteredGroups.count) of \(model.visibleGroups.count)"
        }
        return "\(model.visibleGroups.count) · \(model.historyWindow.rawValue)"
    }

    var body: some View {
        VStack(spacing: 0) {
            filterHeader
            TrailHairline()
            feedContent
        }
        .background(TrailStyle.canvas)
    }

    // MARK: Filter header

    private var filterHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Sightings")
                    .font(.headline)
                    .foregroundStyle(TrailStyle.ink)
                Spacer(minLength: 4)
                Text(compactCountLabel)
                    .font(.subheadline.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(TrailStyle.inkMuted)
                    .lineLimit(1)
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    .animation(TrailMotion.resolved(TrailMotion.fade, reduceMotion: reduceMotion), value: compactCountLabel)
                    .help(model.filteredCountLabel)
                    .accessibilityLabel(model.filteredCountLabel)
            }

            HistoryWindowPicker(
                selection: model.historyWindow,
                onSelect: model.setHistoryWindow
            )

            HStack(spacing: 8) {
                searchField

                GroupingToggleButton(isGrouped: model.simplified) {
                    let nextValue = !model.simplified
                    Task { await model.setSimplified(nextValue) }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(TrailStyle.surface)
    }

    private var searchField: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)

        return SearchFieldSurface(
            searchFocused: $searchFocused,
            query: Binding(
                get: { model.searchQuery },
                set: { model.setSearchQuery($0) }
            ),
            shape: shape,
            onClear: { model.setSearchQuery("") }
        )
    }

    // MARK: Feed

    private var feedContent: some View {
        ScrollView {
            Group {
                switch feedState {
                case .emptyNoData:
                    emptyNoDataState
                        .transition(.opacity)
                case .emptyWindow:
                    if let latest = model.latestObservation {
                        emptyOutOfWindowState(latest: latest)
                            .transition(.opacity)
                    }
                case .noMatches:
                    noSearchResults
                        .transition(.opacity)
                case .list:
                    let sections = Self.daySections(
                        groups: model.filteredGroups,
                        latestID: model.latestObservation?.id
                    )
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                        ForEach(sections) { section in
                            Section {
                                ForEach(section.rows) { row in
                                    SightingTimelineRow(
                                        group: row.group,
                                        resolvedAddress: model.addresses[row.group.representative.id],
                                        selected: row.group.representative.id == model.selectedSightingID,
                                        isLatest: row.isLatest,
                                        upperSegment: row.upperSegment,
                                        lowerSegment: row.lowerSegment,
                                        onSelect: {
                                            if model.selectedSightingID != row.group.representative.id {
                                                model.selectSighting(row.group.representative.id)
                                            }
                                        },
                                        onFocus: {
                                            if model.selectedSightingID != row.group.representative.id {
                                                model.selectSighting(row.group.representative.id)
                                            }
                                            model.focusSelectedSighting()
                                        }
                                    )
                                }
                            } header: {
                                stickyDayHeader(section.title)
                            }
                        }
                    }
                    .padding(.bottom, 10)
                    .transition(.opacity)
                }
            }
            .animation(TrailMotion.resolved(TrailMotion.fade, reduceMotion: reduceMotion), value: feedState)
        }
        .scrollIndicators(.automatic)
        .background(TrailStyle.canvas)
    }

    private func stickyDayHeader(_ title: String) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(TrailStyle.inkMuted)
                .tracking(0.25)
                .lineLimit(1)
            TrailHairline()
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 5)
        .background {
            if reduceTransparency {
                TrailStyle.canvas
            } else {
                Rectangle()
                    .fill(.thinMaterial)
                    .overlay(TrailStyle.canvas.opacity(0.84))
            }
        }
    }

    // MARK: Empty states (unified, borderless on canvas)

    private var noSearchResults: some View {
        VStack(spacing: 10) {
            EmptyStateIllustration(systemImage: "magnifyingglass", tint: TrailStyle.inkMuted, size: 20)
            Text("No matching sightings")
                .font(.body.weight(.semibold))
                .foregroundStyle(TrailStyle.ink)
            Text("Nothing in \(model.historyWindow.rawValue) matched “\(model.searchQuery)”.")
                .font(.callout)
                .foregroundStyle(TrailStyle.inkSecondary)
                .multilineTextAlignment(.center)
            Button("Clear Search") { model.setSearchQuery("") }
                .buttonStyle(.trailSecondary)
                .controlSize(.small)
                .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.vertical, 36)
    }

    private func emptyOutOfWindowState(latest: Sighting) -> some View {
        VStack(spacing: 10) {
            EmptyStateIllustration(
                systemImage: "clock.badge.questionmark",
                tint: TrailStyle.warningBadgeInk,
                size: 20
            )
            Text("No sightings in \(model.historyWindow.rawValue)")
                .font(.body.weight(.semibold))
                .foregroundStyle(TrailStyle.ink)
            LatestReportTimeText(timestampMS: latest.effectiveTimeMS)
            HStack(spacing: 8) {
                Button("Jump to Latest") {
                    Task { await model.jumpToLatestSightingWindow() }
                }
                .buttonStyle(.trailProminent)
                .controlSize(.small)

                Button("Show All") {
                    model.setHistoryWindow(.all)
                }
                .buttonStyle(.trailSecondary)
                .controlSize(.small)
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.vertical, 36)
    }

    private var emptyNoDataState: some View {
        VStack(spacing: 10) {
            EmptyStateIllustration(systemImage: "mappin.slash", tint: TrailStyle.inkMuted, size: 20)
            Text("No sightings yet")
                .font(.body.weight(.semibold))
                .foregroundStyle(TrailStyle.ink)
            Text("Locate Now asks Google Find Hub for your tracker's latest report.")
                .font(.callout)
                .foregroundStyle(TrailStyle.inkSecondary)
                .multilineTextAlignment(.center)
            Button("Locate Now", action: model.startPollNow)
                .buttonStyle(.trailProminent)
                .controlSize(.small)
                .disabled(!model.canPollNow)
                .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.vertical, 36)
    }

    // MARK: Section grouping

    private static let gapThresholdMS: Int64 = 3_600_000

    private static func daySections(groups: [ObservationGroup], latestID: String?) -> [TimelineDaySection] {
        guard !groups.isEmpty else { return [] }
        let calendar = Calendar.current
        var bucketed: [(day: Date, groups: [ObservationGroup])] = []

        for group in groups {
            let day = calendar.startOfDay(for: Date(timeIntervalSince1970: Double(group.endMS) / 1000))
            if let lastIndex = bucketed.indices.last, bucketed[lastIndex].day == day {
                bucketed[lastIndex].groups.append(group)
            } else {
                bucketed.append((day: day, groups: [group]))
            }
        }

        return bucketed.map { entry in
            let dayGroups = entry.groups
            let title = dayGroups.first.map { TrailFormatters.absoluteDay($0.endMS) } ?? ""
            let rows = dayGroups.indices.map { idx -> TimelineRowItem in
                let group = dayGroups[idx]
                let upper: SpineSegment
                if idx == 0 {
                    upper = .none
                } else {
                    let delta = abs(dayGroups[idx - 1].representative.effectiveTimeMS - group.representative.effectiveTimeMS)
                    upper = delta > gapThresholdMS ? .dashed : .solid
                }

                let lower: SpineSegment
                if idx == dayGroups.count - 1 {
                    lower = .none
                } else {
                    let delta = abs(group.representative.effectiveTimeMS - dayGroups[idx + 1].representative.effectiveTimeMS)
                    lower = delta > gapThresholdMS ? .dashed : .solid
                }

                return TimelineRowItem(
                    group: group,
                    isLatest: group.representative.id == latestID,
                    upperSegment: upper,
                    lowerSegment: lower
                )
            }
            return TimelineDaySection(id: entry.day, title: title, rows: rows)
        }
    }
}

// MARK: - Section & Spine Models

private enum SpineSegment: Equatable {
    case none
    case solid
    case dashed
}

private struct TimelineRowItem: Identifiable {
    var id: String { group.id }
    let group: ObservationGroup
    let isLatest: Bool
    let upperSegment: SpineSegment
    let lowerSegment: SpineSegment
}

private struct TimelineDaySection: Identifiable {
    let id: Date
    let title: String
    let rows: [TimelineRowItem]
}

// MARK: - Timeline Spine

private struct TimelineSpine: View {
    let upperSegment: SpineSegment
    let lowerSegment: SpineSegment
    let isSemantic: Bool
    let isSelected: Bool
    let isLatest: Bool
    let isHovered: Bool

    private let nodeCenterY: CGFloat = 17
    private let connectorGap: CGFloat = 6

    var body: some View {
        ZStack(alignment: .top) {
            if upperSegment != .none {
                VerticalSpineLine(dashed: upperSegment == .dashed)
                    .frame(width: 2, height: max(0, nodeCenterY - connectorGap))
                    .frame(maxWidth: .infinity, alignment: .center)
            }

            if lowerSegment != .none {
                VerticalSpineLine(dashed: lowerSegment == .dashed)
                    .frame(width: 2)
                    .frame(maxHeight: .infinity)
                    .padding(.top, nodeCenterY + connectorGap)
                    .frame(maxWidth: .infinity, alignment: .center)
            }

            nodeMarker
                .frame(width: 16, height: 16)
                .offset(y: nodeCenterY - 8)
                .frame(maxWidth: .infinity, alignment: .center)
        }
        .frame(width: 18)
        .frame(maxHeight: .infinity, alignment: .top)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var nodeMarker: some View {
        if isSemantic {
            ZStack {
                if isSelected {
                    Circle()
                        .fill(TrailStyle.landmark.opacity(0.20))
                        .frame(width: 16, height: 16)
                }
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(TrailStyle.landmark)
                    .frame(width: 6, height: 6)
                    .rotationEffect(.degrees(45))
            }
        } else if isSelected || isLatest {
            ZStack {
                if isSelected {
                    Circle()
                        .fill(TrailStyle.accent.opacity(0.18))
                        .frame(width: 16, height: 16)
                }
                Circle()
                    .fill(TrailStyle.accent)
                    .frame(width: 8, height: 8)
            }
        } else {
            Circle()
                .strokeBorder(
                    isHovered ? TrailStyle.accent : TrailStyle.inkMuted,
                    lineWidth: 1.5
                )
                .frame(width: 7.5, height: 7.5)
        }
    }
}

private struct VerticalSpineLine: View {
    let dashed: Bool

    var body: some View {
        VerticalLineShape()
            .stroke(
                TrailStyle.hairline,
                style: StrokeStyle(
                    lineWidth: 1.5,
                    lineCap: .round,
                    dash: dashed ? [2.5, 3.5] : []
                )
            )
    }
}

private struct VerticalLineShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let x = rect.midX
        path.move(to: CGPoint(x: x, y: rect.minY))
        path.addLine(to: CGPoint(x: x, y: rect.maxY))
        return path
    }
}

// MARK: - Timeline Row

private struct SightingTimelineRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let group: ObservationGroup
    let resolvedAddress: String?
    let selected: Bool
    let isLatest: Bool
    let upperSegment: SpineSegment
    let lowerSegment: SpineSegment
    let onSelect: () -> Void
    let onFocus: () -> Void

    @State private var hovering = false

    private var isSemantic: Bool { group.representative.kind == .semantic }

    private var titleText: String {
        if let resolvedAddress, !resolvedAddress.isEmpty { return resolvedAddress }
        if let label = group.representative.semanticLabel, !label.isEmpty { return label }
        return TrailFormatters.coordinate(group.representative)
    }

    private var detailText: String {
        var parts = [TrailFormatters.absoluteDate(group.representative.effectiveTimeMS)]
        if isSemantic {
            parts.append("Semantic")
        } else if let accuracy = group.representative.accuracy {
            parts.append("±\(Int(accuracy.rounded())) m")
        }
        if group.representative.providerTimestampMS == nil {
            parts.append("recorded")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(titleText)
                    .font(.callout.weight(selected ? .semibold : .medium))
                    .foregroundStyle(TrailStyle.ink)
                    .lineLimit(1)

                if group.count > 1 {
                    Text("×\(group.count)")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1)
                        .background(
                            selected ? TrailStyle.surface.opacity(0.85) : TrailStyle.surfaceSubtle,
                            in: Capsule(style: .continuous)
                        )
                        .foregroundStyle(TrailStyle.inkSecondary)
                }

                Spacer(minLength: 4)

                LiveRelativeTimeText(
                    timestampMS: group.representative.effectiveTimeMS,
                    font: .subheadline,
                    color: TrailStyle.inkMuted,
                    monospacedDigits: true
                )
                .lineLimit(1)
            }

            Text(detailText)
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(TrailStyle.inkMuted)
                .lineLimit(1)
        }
        .padding(.leading, 30)
        .padding(.trailing, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .trailRow(isSelected: selected, isHovered: hovering)
        .padding(.vertical, 1)
        .padding(.horizontal, 6)
        .overlay(alignment: .leading) {
            TimelineSpine(
                upperSegment: upperSegment,
                lowerSegment: lowerSegment,
                isSemantic: isSemantic,
                isSelected: selected,
                isLatest: isLatest,
                isHovered: hovering
            )
            .padding(.leading, 12)
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            onFocus()
        }
        .onTapGesture(count: 1) {
            onSelect()
        }
        .onHover { over in
            withAnimation(TrailMotion.resolved(TrailMotion.hover, reduceMotion: reduceMotion)) {
                hovering = over
            }
        }
        .animation(TrailMotion.resolved(TrailMotion.hover, reduceMotion: reduceMotion), value: selected)
        .contextMenu {
            Button("Focus on Map", action: onFocus)
            if let lat = group.representative.latitude, let lon = group.representative.longitude {
                Button("Copy Coordinates") {
                    TrailFormatters.copyToPasteboard(TrailFormatters.decimalCoordinate(latitude: lat, longitude: lon))
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : [.isButton])
        .accessibilityLabel("\(titleText), \(TrailFormatters.reportTime(group.representative))")
        .accessibilityAction(.default, onSelect)
        .accessibilityAction(named: Text("Focus on Map"), onFocus)
    }
}

// MARK: - Leaf Live Timestamp (empty out-of-window state)

private struct LatestReportTimeText: View {
    let timestampMS: Int64

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let relative = TrailFormatters.relativeDate(timestampMS, now: context.date)
            Text("Latest known report was \(relative).")
                .font(.callout)
                .monospacedDigit()
                .foregroundStyle(TrailStyle.inkSecondary)
                .multilineTextAlignment(.center)
        }
    }
}

// MARK: - Search Field

private struct SearchFieldSurface: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @FocusState.Binding var searchFocused: Bool
    @Binding var query: String
    let shape: RoundedRectangle
    let onClear: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.callout.weight(.medium))
                .foregroundStyle(searchFocused ? TrailStyle.accent : TrailStyle.inkMuted)
                .accessibilityHidden(true)

            TextField("Search places or coords…", text: $query)
                .textFieldStyle(.plain)
                .font(.callout)
                .foregroundStyle(TrailStyle.ink)
                .focused($searchFocused)
                .accessibilityLabel("Search sightings")

            if !query.isEmpty {
                Button(action: onClear) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(TrailStyle.inkMuted)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.82)))
            }
        }
        .padding(.horizontal, 9)
        .frame(minHeight: 30)
        .background(TrailStyle.surfaceSubtle, in: shape)
        .overlay {
            if differentiateWithoutColor {
                shape.strokeBorder(TrailStyle.borderStrong, lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            shape
                .strokeBorder(TrailStyle.accent, lineWidth: 1.5)
                .opacity(searchFocused ? 1 : 0)
                .animation(TrailMotion.resolved(TrailMotion.hover, reduceMotion: reduceMotion), value: searchFocused)
                .allowsHitTesting(false)
        }
        .animation(TrailMotion.resolved(TrailMotion.hover, reduceMotion: reduceMotion), value: query.isEmpty)
    }
}

// MARK: - Filter Controls

private struct HistoryWindowPicker: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var activePillNamespace

    let selection: HistoryWindow
    let onSelect: (HistoryWindow) -> Void

    @State private var hoveredWindow: HistoryWindow?

    private var trackFill: Color {
        colorScheme == .dark ? TrailStyle.canvas : TrailStyle.surfaceSubtle
    }

    private var activePillFill: Color {
        colorScheme == .dark ? TrailStyle.surfaceSubtle : TrailStyle.surface
    }

    private var activePillShadow: Color {
        Color.black.opacity(colorScheme == .dark ? 0.30 : 0.08)
    }

    private var hoverFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.05) : Color.black.opacity(0.035)
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(HistoryWindow.allCases) { window in
                let isSelected = selection == window
                let isHovered = hoveredWindow == window

                Button {
                    if reduceMotion {
                        onSelect(window)
                    } else {
                        withAnimation(TrailMotion.control) {
                            onSelect(window)
                        }
                    }
                } label: {
                    Text(window.rawValue)
                        .font(.subheadline.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(isSelected || isHovered ? TrailStyle.ink : TrailStyle.inkSecondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 24)
                        .padding(.horizontal, 6)
                        .background {
                            ZStack {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(hoverFill)
                                    .opacity(isHovered && !isSelected ? 1 : 0)

                                if isSelected {
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(activePillFill)
                                        .overlay {
                                            if differentiateWithoutColor {
                                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                    .strokeBorder(TrailStyle.borderStrong, lineWidth: 1)
                                            }
                                        }
                                        .shadow(color: activePillShadow, radius: 2, x: 0, y: 1)
                                        .matchedGeometryEffect(id: "activeHistoryWindow", in: activePillNamespace)
                                }
                            }
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    withAnimation(TrailMotion.resolved(TrailMotion.hover, reduceMotion: reduceMotion)) {
                        if hovering {
                            hoveredWindow = window
                        } else if hoveredWindow == window {
                            hoveredWindow = nil
                        }
                    }
                }
                .accessibilityLabel(accessibilityTitle(for: window))
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            }
        }
        .padding(3)
        .background(trackFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            if differentiateWithoutColor {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(TrailStyle.borderStrong, lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .animation(TrailMotion.resolved(TrailMotion.control, reduceMotion: reduceMotion), value: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Time window")
    }

    private func accessibilityTitle(for window: HistoryWindow) -> String {
        switch window {
        case .hour: "Last 1 hour"
        case .day: "Last 24 hours"
        case .week: "Last 7 days"
        case .all: "All time"
        }
    }
}

private struct GroupingToggleButton: View {
    let isGrouped: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: isGrouped ? "square.stack.3d.up.fill" : "list.bullet")
                    .font(.caption.weight(.semibold))
                Text(isGrouped ? "Grouped" : "Raw")
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
            }
        }
        .buttonStyle(GroupingToggleButtonStyle(isGrouped: isGrouped))
        .fixedSize()
        .accessibilityLabel("Group nearby sightings")
        .accessibilityValue(isGrouped ? "Grouped" : "Raw list")
        .accessibilityAddTraits(isGrouped ? [.isSelected] : [])
        .help(
            isGrouped
                ? "Grouped nearby sightings — click for raw list"
                : "Raw sightings — click to group nearby points"
        )
    }
}

private struct GroupingToggleButtonStyle: ButtonStyle {
    let isGrouped: Bool

    func makeBody(configuration: Configuration) -> some View {
        GroupingToggleButtonBody(configuration: configuration, isGrouped: isGrouped)
    }
}

private struct GroupingToggleButtonBody: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @State private var hovering = false

    let configuration: ButtonStyle.Configuration
    let isGrouped: Bool

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
    }

    private var fillColor: Color {
        if isGrouped {
            return hovering ? TrailStyle.accentSoft.opacity(0.88) : TrailStyle.accentSoft
        }
        return hovering ? TrailStyle.border.opacity(0.55) : TrailStyle.surfaceSubtle
    }

    private var foregroundColor: Color {
        if isGrouped { return TrailStyle.accent }
        return hovering ? TrailStyle.ink : TrailStyle.inkSecondary
    }

    var body: some View {
        configuration.label
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, 9)
            .frame(minHeight: 30)
            .background(fillColor, in: shape)
            .overlay {
                if isGrouped {
                    shape.strokeBorder(
                        differentiateWithoutColor ? TrailStyle.accent : TrailStyle.accentBorder,
                        lineWidth: differentiateWithoutColor ? 1.5 : 1
                    )
                } else if differentiateWithoutColor {
                    shape.strokeBorder(TrailStyle.borderStrong, lineWidth: 1)
                }
            }
            .contentShape(shape)
            .opacity(configuration.isPressed ? 0.80 : 1)
            .scaleEffect(reduceMotion || !configuration.isPressed ? 1 : 0.96)
            .animation(TrailMotion.resolved(TrailMotion.press, reduceMotion: reduceMotion), value: configuration.isPressed)
            .animation(TrailMotion.resolved(TrailMotion.hover, reduceMotion: reduceMotion), value: hovering)
            .animation(TrailMotion.resolved(TrailMotion.control, reduceMotion: reduceMotion), value: isGrouped)
            .onHover { hovering = $0 }
    }
}
