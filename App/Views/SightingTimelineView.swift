import SwiftUI
import TagTrailCore

struct SightingTimelineView: View {
    @Environment(AppModel.self) private var model
    @FocusState.Binding var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            filterHeader
            Divider()
            feedContent
        }
    }

    private var filterHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Time window", selection: Binding(
                get: { model.historyWindow },
                set: { model.setHistoryWindow($0) }
            )) {
                ForEach(HistoryWindow.allCases) { window in
                    Text(window.rawValue).tag(window)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("History time window")

            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField(
                        "Search address, place, coords…",
                        text: Binding(
                            get: { model.searchQuery },
                            set: { model.setSearchQuery($0) }
                        )
                    )
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .focused($searchFocused)

                    if !model.searchQuery.isEmpty {
                        Button {
                            model.setSearchQuery("")
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(.quinary, in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                Toggle(isOn: Binding(
                    get: { model.simplified },
                    set: { value in Task { await model.setSimplified(value) } }
                )) {
                    Image(systemName: "square.stack.3d.up")
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .help(model.simplified ? "Showing grouped nearby sightings (click for raw)" : "Showing raw sightings (click to group)")
            }

            HStack {
                Text(model.filteredCountLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(model.simplified ? "Grouped" : "Raw")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(12)
    }

    private var feedContent: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                if model.observations.isEmpty {
                    emptyWindowState
                } else if model.filteredGroups.isEmpty {
                    ContentUnavailableView {
                        Label("No matching sightings", systemImage: "magnifyingglass")
                    } description: {
                        Text("Nothing in \(model.historyWindow.rawValue) matched “\(model.searchQuery)”.")
                    } actions: {
                        Button("Clear Search") { model.setSearchQuery("") }
                            .controlSize(.small)
                    }
                    .padding(.vertical, 28)
                } else {
                    let groups = model.filteredGroups
                    ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                        VStack(alignment: .leading, spacing: 2) {
                            if index == 0 || !Calendar.current.isDate(
                                Date(timeIntervalSince1970: Double(groups[index - 1].endMS) / 1000),
                                inSameDayAs: Date(timeIntervalSince1970: Double(group.endMS) / 1000)
                            ) {
                                Text(TrailFormatters.absoluteDay(group.endMS))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 10)
                                    .padding(.top, index == 0 ? 4 : 10)
                                    .padding(.bottom, 2)
                            }

                            SightingTimelineRow(
                                group: group,
                                resolvedAddress: model.addresses[group.representative.id],
                                selected: group.representative.id == model.selectedSightingID,
                                onSelect: {
                                    model.selectSighting(group.representative.id)
                                },
                                onDoubleClick: {
                                    model.selectSighting(group.representative.id)
                                    model.focusSelectedSighting()
                                }
                            )
                        }
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
        }
    }

    @ViewBuilder
    private var emptyWindowState: some View {
        if let latest = model.latestObservation {
            VStack(spacing: 10) {
                Image(systemName: "clock.badge.questionmark")
                    .font(.system(size: 26))
                    .foregroundStyle(.secondary)
                Text("No sightings in \(model.historyWindow.rawValue)")
                    .font(.subheadline.weight(.semibold))
                Text("Latest known report was \(TrailFormatters.relativeDate(latest.effectiveTimeMS)).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                HStack(spacing: 8) {
                    Button("Jump to Latest") {
                        Task { await model.jumpToLatestSightingWindow() }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(TrailStyle.indigo)
                    .controlSize(.small)

                    Button("Show All") {
                        model.setHistoryWindow(.all)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(20)
            .background(.quinary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(8)
        } else {
            VStack(spacing: 10) {
                Image(systemName: "mappin.slash")
                    .font(.system(size: 26))
                    .foregroundStyle(.secondary)
                Text("No sightings recorded yet")
                    .font(.subheadline.weight(.semibold))
                Text("Poll now or wait for the next scheduled check.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Poll Now", action: model.startPollNow)
                    .buttonStyle(.borderedProminent)
                    .tint(TrailStyle.indigo)
                    .controlSize(.small)
                    .disabled(model.isBusy || model.selectedDevice == nil || model.cooldownRemainingSeconds > 0)
            }
            .frame(maxWidth: .infinity)
            .padding(24)
        }
    }
}

private struct SightingTimelineRow: View {
    let group: ObservationGroup
    let resolvedAddress: String?
    let selected: Bool
    let onSelect: () -> Void
    let onDoubleClick: () -> Void

    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var titleText: String {
        if let resolvedAddress, !resolvedAddress.isEmpty { return resolvedAddress }
        if let label = group.representative.semanticLabel, !label.isEmpty { return label }
        return TrailFormatters.coordinate(group.representative)
    }

    private var detailText: String {
        var parts = [TrailFormatters.absoluteDate(group.representative.effectiveTimeMS)]
        if group.representative.kind == .semantic {
            parts.append("Semantic")
        } else if let accuracy = group.representative.accuracy {
            parts.append("±\(Int(accuracy.rounded())) m")
        }
        if group.representative.providerTimestampMS == nil {
            parts.append("ingestion time")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: group.representative.kind == .semantic ? "text.bubble.fill" : "mappin.circle.fill")
                .font(.system(size: 14))
                .foregroundStyle(selected ? .white : (group.representative.kind == .semantic ? .orange : TrailStyle.teal))
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(titleText)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(selected ? .white : .primary)
                        .lineLimit(1)
                    if group.count > 1 {
                        Text("×\(group.count)")
                            .font(.caption2.weight(.semibold))
                            .monospacedDigit()
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(selected ? AnyShapeStyle(.white.opacity(0.22)) : AnyShapeStyle(.quaternary), in: Capsule())
                            .foregroundStyle(selected ? .white : .secondary)
                    }
                    Spacer(minLength: 4)
                    Text(TrailFormatters.relativeDate(group.representative.effectiveTimeMS))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(selected ? .white.opacity(0.9) : .secondary)
                }

                Text(detailText)
                    .font(.caption2)
                    .foregroundStyle(selected ? .white.opacity(0.85) : .secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(backgroundStyle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { hovering = $0 }
        .onTapGesture(count: 2, perform: onDoubleClick)
        .onTapGesture(perform: onSelect)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: selected)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(titleText), \(TrailFormatters.reportTime(group.representative))")
    }

    private var backgroundStyle: AnyShapeStyle {
        if selected { return AnyShapeStyle(TrailStyle.indigo) }
        return hovering ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear)
    }
}
