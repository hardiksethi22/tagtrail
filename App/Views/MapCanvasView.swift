import MapKit
import SwiftUI
import TagTrailCore

// MARK: - Snapshot Models (single-pass trail preparation)

private struct TrailLegRun: Identifiable {
    let id: String
    let coordinates: [CLLocationCoordinate2D]
    let tier: Int // 0 (oldest) ... 3 (newest)

    var opacity: Double {
        switch tier {
        case 0: 0.38
        case 1: 0.58
        case 2: 0.78
        default: 1.0
        }
    }

    var lineWidth: CGFloat {
        switch tier {
        case 0: 2.3
        case 1: 2.55
        case 2: 2.8
        default: 3.1
        }
    }
}

private struct TrailSegment: Identifiable {
    let id: String
    let coordinates: [CLLocationCoordinate2D]
    let legRuns: [TrailLegRun]
}

private struct TrailGapConnector: Identifiable {
    let id: String
    let coordinates: [CLLocationCoordinate2D]
}

private struct TrailPointEntry: Identifiable {
    let id: String
    let sighting: Sighting
    let coordinate: CLLocationCoordinate2D
    let recency: Double // 0.0 (oldest) ... 1.0 (newest)
    let isLatest: Bool
}

private struct TrailMapSnapshot {
    let pointEntries: [TrailPointEntry]
    let segments: [TrailSegment]
    let gapConnectors: [TrailGapConnector]
    let latestSemanticIDByLabel: [String: String]
    let allLatitudes: [Double]
    let allLongitudes: [Double]

    var pointCount: Int { pointEntries.count }

    static func build(
        observations: [Sighting],
        selectedSightingID: String?,
        hardLimit: Int
    ) -> TrailMapSnapshot {
        var geographic: [Sighting] = []
        geographic.reserveCapacity(observations.count)
        var latestSemanticIDByLabel: [String: String] = [:]

        for observation in observations {
            if observation.kind == .geographic,
               observation.latitude != nil,
               observation.longitude != nil {
                geographic.append(observation)
            } else if observation.kind == .semantic,
                      let label = observation.semanticLabel {
                latestSemanticIDByLabel[label] = observation.id
            }
        }

        let trailing = Array(geographic.suffix(hardLimit))
        let trailingIDs = Set(trailing.map(\.id))
        let points: [Sighting]
        if let selectedID = selectedSightingID,
           !trailingIDs.contains(selectedID),
           let selected = geographic.first(where: { $0.id == selectedID }) {
            points = (Array(geographic.suffix(max(0, hardLimit - 1))) + [selected])
                .sorted { ($0.effectiveTimeMS, $0.id) < ($1.effectiveTimeMS, $1.id) }
        } else {
            points = trailing
        }

        let totalPoints = points.count
        let recencyDenominator = Double(max(1, totalPoints - 1))
        let latestID = points.last?.id

        var pointEntries: [TrailPointEntry] = []
        pointEntries.reserveCapacity(totalPoints)
        var indexByID: [String: Int] = [:]
        indexByID.reserveCapacity(totalPoints)
        var allLatitudes: [Double] = []
        var allLongitudes: [Double] = []
        allLatitudes.reserveCapacity(totalPoints)
        allLongitudes.reserveCapacity(totalPoints)

        for (index, sighting) in points.enumerated() {
            guard let latitude = sighting.latitude, let longitude = sighting.longitude else { continue }
            let coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
            let recency = totalPoints <= 1 ? 1.0 : Double(index) / recencyDenominator
            pointEntries.append(
                TrailPointEntry(
                    id: sighting.id,
                    sighting: sighting,
                    coordinate: coordinate,
                    recency: recency,
                    isLatest: sighting.id == latestID
                )
            )
            indexByID[sighting.id] = index
            allLatitudes.append(latitude)
            allLongitudes.append(longitude)
        }

        let rawSegments = Simplifier.segments(points).filter { !$0.isEmpty }
        var segments: [TrailSegment] = []
        segments.reserveCapacity(rawSegments.count)
        var gapConnectors: [TrailGapConnector] = []

        for (segmentIndex, rawSegment) in rawSegments.enumerated() {
            guard let first = rawSegment.first, let last = rawSegment.last else { continue }
            let segmentID = "\(first.id)->\(last.id)"
            let coordinates: [CLLocationCoordinate2D] = rawSegment.compactMap { sighting in
                guard let latitude = sighting.latitude, let longitude = sighting.longitude else { return nil }
                return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
            }

            var legRuns: [TrailLegRun] = []
            if coordinates.count > 1 {
                var currentTier: Int?
                var runCoordinates: [CLLocationCoordinate2D] = []
                var runStartIndex = 0

                for edgeIndex in 0..<(rawSegment.count - 1) {
                    guard edgeIndex + 1 < coordinates.count else { break }
                    let endSighting = rawSegment[edgeIndex + 1]
                    let endGlobalIndex = indexByID[endSighting.id] ?? (totalPoints - 1)
                    let recency = totalPoints <= 1 ? 1.0 : Double(endGlobalIndex) / recencyDenominator
                    let tier = min(3, max(0, Int(recency * 4)))

                    if currentTier == tier {
                        runCoordinates.append(coordinates[edgeIndex + 1])
                    } else {
                        if let existingTier = currentTier, runCoordinates.count > 1 {
                            legRuns.append(
                                TrailLegRun(
                                    id: "\(segmentID)-t\(existingTier)-\(runStartIndex)",
                                    coordinates: runCoordinates,
                                    tier: existingTier
                                )
                            )
                        }
                        currentTier = tier
                        runStartIndex = edgeIndex
                        runCoordinates = [coordinates[edgeIndex], coordinates[edgeIndex + 1]]
                    }
                }

                if let existingTier = currentTier, runCoordinates.count > 1 {
                    legRuns.append(
                        TrailLegRun(
                            id: "\(segmentID)-t\(existingTier)-\(runStartIndex)",
                            coordinates: runCoordinates,
                            tier: existingTier
                        )
                    )
                }
            }

            segments.append(
                TrailSegment(
                    id: segmentID,
                    coordinates: coordinates,
                    legRuns: legRuns
                )
            )

            if segmentIndex > 0,
               let prevLast = rawSegments[segmentIndex - 1].last,
               let prevLat = prevLast.latitude,
               let prevLon = prevLast.longitude,
               let nextLat = first.latitude,
               let nextLon = first.longitude,
               first.effectiveTimeMS - prevLast.effectiveTimeMS > 3_600_000 {
                gapConnectors.append(
                    TrailGapConnector(
                        id: "gap-\(prevLast.id)->\(first.id)",
                        coordinates: [
                            CLLocationCoordinate2D(latitude: prevLat, longitude: prevLon),
                            CLLocationCoordinate2D(latitude: nextLat, longitude: nextLon),
                        ]
                    )
                )
            }
        }

        return TrailMapSnapshot(
            pointEntries: pointEntries,
            segments: segments,
            gapConnectors: gapConnectors,
            latestSemanticIDByLabel: latestSemanticIDByLabel,
            allLatitudes: allLatitudes,
            allLongitudes: allLongitudes
        )
    }
}

// MARK: - Main Map Canvas

struct MapCanvasView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var mapScope

    @State private var position: MapCameraPosition = .automatic

    private static let hardMapPointLimit = 200
    private static let coarseAccuracyThresholdMeters: Double = 100

    private var outOfWindowMarker: Sighting? {
        guard model.isShowingOutOfWindowEmptyState,
              let latest = model.latestObservation,
              latest.kind == .geographic,
              latest.latitude != nil,
              latest.longitude != nil else { return nil }
        return latest
    }

    private var activeMapStyle: MapStyle {
        switch model.mapStyle {
        case .standard: .standard(elevation: .flat, emphasis: .muted)
        case .hybrid: .hybrid(elevation: .realistic)
        case .imagery: .imagery(elevation: .realistic)
        }
    }

    var body: some View {
        let snapshot = TrailMapSnapshot.build(
            observations: model.observations,
            selectedSightingID: model.selectedSightingID,
            hardLimit: Self.hardMapPointLimit
        )
        let fallbackMarker = outOfWindowMarker
        let hasPlacesOrFallback = !model.semanticPlaces.isEmpty || fallbackMarker != nil
        let showLegend = snapshot.pointCount > 1 || hasPlacesOrFallback
        let canFitOrFocus = snapshot.pointCount > 0 || hasPlacesOrFallback
        let isDark = colorScheme == .dark
        let selectedDevice = model.selectedDevice
        let selectedDeviceID = model.selectedDeviceID
        let isPollingSelectedDevice = selectedDeviceID != nil && model.pollingDeviceID == selectedDeviceID
        let isRingingSelectedDevice = selectedDeviceID != nil && model.ringingDeviceID == selectedDeviceID

        ZStack {
            Map(position: $position, interactionModes: [.pan, .zoom, .pitch], scope: mapScope) {
                // Gap connectors across >1h splits between consecutive segments.
                ForEach(snapshot.gapConnectors) { gap in
                    MapPolyline(coordinates: gap.coordinates)
                        .stroke(
                            TrailStyle.surface.opacity(isDark ? 0.52 : 0.72),
                            style: StrokeStyle(lineWidth: 3.4, lineCap: .round, dash: [4, 6])
                        )
                    MapPolyline(coordinates: gap.coordinates)
                        .stroke(
                            TrailStyle.accent.opacity(0.48),
                            style: StrokeStyle(lineWidth: 1.6, lineCap: .round, dash: [4, 6])
                        )
                }

                // Continuous cartographic casing + recency-weighted cobalt segments.
                ForEach(snapshot.segments) { segment in
                    if segment.coordinates.count > 1 {
                        MapPolyline(coordinates: segment.coordinates)
                            .stroke(
                                TrailStyle.surface.opacity(isDark ? 0.82 : 0.92),
                                style: StrokeStyle(lineWidth: 5.2, lineCap: .round, lineJoin: .round)
                            )
                        ForEach(segment.legRuns) { run in
                            MapPolyline(coordinates: run.coordinates)
                                .stroke(
                                    TrailStyle.accent.opacity(run.opacity),
                                    style: StrokeStyle(
                                        lineWidth: run.lineWidth,
                                        lineCap: .round,
                                        lineJoin: .round
                                    )
                                )
                        }
                    }
                }

                ForEach(snapshot.pointEntries) { entry in
                    let isSelected = model.selectedSightingID == entry.id
                    let showAccuracyCircle = isSelected || (model.selectedSightingID == nil && entry.isLatest)

                    if showAccuracyCircle, let accuracy = entry.sighting.accuracy, accuracy > 0 {
                        let isCoarse = accuracy >= Self.coarseAccuracyThresholdMeters
                        MapCircle(center: entry.coordinate, radius: max(accuracy, 8))
                            .foregroundStyle(TrailStyle.accent.opacity(isCoarse ? 0.07 : 0.10))
                            .stroke(
                                TrailStyle.accent.opacity(isCoarse ? 0.52 : 0.44),
                                style: isCoarse
                                    ? StrokeStyle(lineWidth: 1.25, dash: [5, 4])
                                    : StrokeStyle(lineWidth: 1.2)
                            )
                    }

                    if entry.isLatest {
                        Annotation(
                            selectedDevice?.name ?? "Tracker",
                            coordinate: entry.coordinate,
                            anchor: .center
                        ) {
                            FeaturedDevicePin(
                                deviceName: selectedDevice?.name ?? "Tracker",
                                deviceIcon: TrailDeviceIcon.symbol(for: selectedDevice?.name ?? ""),
                                timestampMS: entry.sighting.effectiveTimeMS,
                                isSelected: isSelected,
                                isPolling: isPollingSelectedDevice,
                                isRinging: isRingingSelectedDevice
                            ) {
                                model.selectSighting(entry.id)
                            }
                        }
                    } else {
                        Annotation(
                            "Historical sighting",
                            coordinate: entry.coordinate,
                            anchor: .center
                        ) {
                            HistoricalDotPin(
                                recency: entry.recency,
                                timestampMS: entry.sighting.effectiveTimeMS,
                                isSelected: isSelected
                            ) {
                                model.selectSighting(entry.id)
                            }
                        }
                    }
                }

                if let fallback = fallbackMarker, let coordinate = coordinateValue(fallback) {
                    if let accuracy = fallback.accuracy, accuracy > 0 {
                        MapCircle(center: coordinate, radius: max(accuracy, 8))
                            .foregroundStyle(TrailStyle.statusWarning.opacity(0.08))
                            .stroke(
                                TrailStyle.statusWarning.opacity(0.56),
                                style: StrokeStyle(lineWidth: 1.3, dash: [5, 4])
                            )
                    }
                    Annotation("Last known", coordinate: coordinate, anchor: .bottom) {
                        JumpToLatestButton(
                            deviceName: selectedDevice?.name ?? "",
                            windowLabel: model.historyWindow.rawValue
                        ) {
                            Task { await model.jumpToLatestSightingWindow() }
                        }
                    }
                }

                ForEach(model.semanticPlaces) { place in
                    let matchingSightingID = snapshot.latestSemanticIDByLabel[place.label]
                    let isPlaceSelected = isSemanticPlaceSelected(place)
                    Annotation(
                        "Mapped place: \(place.label)",
                        coordinate: CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude),
                        anchor: .bottom
                    ) {
                        SemanticPlacePinLabel(
                            place: place,
                            isPlaceSelected: isPlaceSelected
                        ) {
                            if let matchingSightingID {
                                model.selectSighting(matchingSightingID)
                            }
                        }
                    }
                }
            }
            .mapStyle(activeMapStyle)
        }
        .overlay(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 8) {
                MapScaleView(scope: mapScope)
                OfflineBannerOverlay()
            }
            .padding(.top, 12)
            .padding(.leading, 16)
        }
        .overlay(alignment: .topTrailing) {
            VStack(alignment: .trailing, spacing: 8) {
                MapOverlayControls(canFitOrFocus: canFitOrFocus)
                if showLegend {
                    MapLegendView(showPlace: hasPlacesOrFallback)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96, anchor: .topTrailing)))
                }
            }
            .padding(.top, 12)
            .padding(.trailing, 16)
        }
        .overlay(alignment: .bottomLeading) {
            Group {
                if let device = selectedDevice {
                    TrackerHeroCard(device: device)
                } else {
                    ChooseTrackerPrompt()
                }
            }
            .padding(.leading, 16)
            .padding(.bottom, 16)
        }
        .overlay(alignment: .bottomTrailing) {
            VStack(spacing: 8) {
                MapPitchToggle(scope: mapScope)
                MapCompass(scope: mapScope)
            }
            .padding(.trailing, 16)
            .padding(.bottom, 34)
        }
        .mapScope(mapScope)
        .onAppear { fitAll(animated: false) }
        .onChange(of: model.mapFitToken) { _, _ in fitAll(animated: !reduceMotion) }
        .onChange(of: model.mapFocusToken) { _, _ in focusSelected(animated: !reduceMotion) }
    }

    // MARK: Semantic place helper

    private func isSemanticPlaceSelected(_ place: SemanticPlace) -> Bool {
        model.selectedSighting?.kind == .semantic
            && model.selectedSighting?.semanticLabel == place.label
    }

    // MARK: Camera positioning

    private func fitAll(animated: Bool) {
        let snapshot = TrailMapSnapshot.build(
            observations: model.observations,
            selectedSightingID: model.selectedSightingID,
            hardLimit: Self.hardMapPointLimit
        )
        var latitudes = snapshot.allLatitudes + model.semanticPlaces.map(\.latitude)
        var longitudes = snapshot.allLongitudes + model.semanticPlaces.map(\.longitude)
        if latitudes.isEmpty,
           let fallback = outOfWindowMarker,
           let latitude = fallback.latitude,
           let longitude = fallback.longitude {
            latitudes = [latitude]
            longitudes = [longitude]
        }
        guard !latitudes.isEmpty,
              let minLat = latitudes.min(),
              let maxLat = latitudes.max() else { return }

        let anchor = longitudes[0]
        let adjusted = longitudes.map { value -> Double in
            var delta = value - anchor
            if delta > 180 { delta -= 360 }
            if delta < -180 { delta += 360 }
            return anchor + delta
        }
        guard let minLon = adjusted.min(), let maxLon = adjusted.max() else { return }
        let centerLon = (minLon + maxLon) / 2
        let normalizedCenter = ((centerLon + 540).truncatingRemainder(dividingBy: 360)) - 180
        let latitudeSpan = max(0.01, (maxLat - minLat) * 1.75)
        let longitudeSpan = max(0.01, (maxLon - minLon) * 1.75)

        let target = MapCameraPosition.region(
            MKCoordinateRegion(
                center: CLLocationCoordinate2D(
                    latitude: (minLat + maxLat) / 2,
                    longitude: normalizedCenter
                ),
                span: MKCoordinateSpan(
                    latitudeDelta: min(170, latitudeSpan),
                    longitudeDelta: min(350, longitudeSpan)
                )
            )
        )
        if animated {
            withAnimation(TrailMotion.camera) { position = target }
        } else {
            position = target
        }
    }

    private func focusSelected(animated: Bool) {
        guard let sighting = model.selectedSighting else { return }
        let coordinate: CLLocationCoordinate2D?
        if let direct = coordinateValue(sighting) {
            coordinate = direct
        } else if let label = sighting.semanticLabel,
                  let mapped = model.semanticPlaces.first(where: { $0.label == label }) {
            coordinate = CLLocationCoordinate2D(latitude: mapped.latitude, longitude: mapped.longitude)
        } else {
            coordinate = nil
        }
        guard let coordinate else { return }

        let spanMeters = max((sighting.accuracy ?? 0) * 4.5, 450)
        let target = MapCameraPosition.region(
            MKCoordinateRegion(
                center: coordinate,
                latitudinalMeters: spanMeters,
                longitudinalMeters: spanMeters
            )
        )
        if animated {
            withAnimation(TrailMotion.camera) { position = target }
        } else {
            position = target
        }
    }

    private func coordinateValue(_ sighting: Sighting) -> CLLocationCoordinate2D? {
        guard let latitude = sighting.latitude, let longitude = sighting.longitude else { return nil }
        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

// MARK: - Top Overlay Chrome (isolated from Map body invalidations)

private struct OfflineBannerOverlay: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme

    private var isOffline: Bool {
        !model.networkAvailable || model.connectionState == .offline
    }

    var body: some View {
        if isOffline {
            HStack(spacing: 7) {
                Image(systemName: "wifi.slash")
                    .font(.callout.weight(.semibold))
                    .accessibilityHidden(true)
                Text("Offline — showing saved sightings")
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
            }
            .foregroundStyle(TrailStyle.warningBadgeInk)
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(
                TrailStyle.warningBadgeFill,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(TrailStyle.warningBadgeBorder, lineWidth: 1)
            }
            .shadow(
                color: TrailStyle.elevationShadow(isDark: colorScheme == .dark),
                radius: 10,
                x: 0,
                y: 3
            )
        }
    }
}

private struct MapOverlayControls: View {
    @Environment(AppModel.self) private var model
    let canFitOrFocus: Bool

    var body: some View {
        HStack(spacing: 4) {
            MapStyleSwitcher(selection: model.mapStyle) { option in
                model.setMapStyle(option)
            }

            TrailHairline(axis: .vertical)
                .frame(height: 16)
                .padding(.horizontal, 2)

            Button {
                model.focusSelectedSighting()
            } label: {
                Image(systemName: "scope")
                    .font(.callout.weight(.semibold))
            }
            .buttonStyle(.trailIcon)
            .help("Focus selected sighting (⌘L)")
            .accessibilityLabel("Focus selected sighting")
            .disabled(!model.canFocusSelectedSighting)

            Button {
                model.requestMapFit()
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.callout.weight(.semibold))
            }
            .buttonStyle(.trailIcon)
            .help("Fit trail to sightings (⌘0)")
            .accessibilityLabel("Fit trail to sightings")
            .disabled(!canFitOrFocus)
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 4)
        .trailMapChrome(cornerRadius: 16)
    }
}

private struct MapStyleSwitcher: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var thumbNamespace
    @State private var animatedSelection: MapStyleOption

    let selection: MapStyleOption
    let onSelect: (MapStyleOption) -> Void

    init(selection: MapStyleOption, onSelect: @escaping (MapStyleOption) -> Void) {
        self.selection = selection
        self.onSelect = onSelect
        self._animatedSelection = State(initialValue: selection)
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(MapStyleOption.allCases) { option in
                MapStyleSegmentButton(
                    title: displayLabel(for: option),
                    accessibilityTitle: option.label,
                    isSelected: animatedSelection == option,
                    thumbNamespace: thumbNamespace
                ) {
                    // Animate only the local switcher thumb; never wrap Map style switching in withAnimation.
                    if animatedSelection != option {
                        withAnimation(TrailMotion.resolved(TrailMotion.control, reduceMotion: reduceMotion)) {
                            animatedSelection = option
                        }
                    }
                    onSelect(option)
                }
            }
        }
        .onChange(of: selection) { _, newValue in
            guard animatedSelection != newValue else { return }
            withAnimation(TrailMotion.resolved(TrailMotion.control, reduceMotion: reduceMotion)) {
                animatedSelection = newValue
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Map style")
    }

    private func displayLabel(for option: MapStyleOption) -> String {
        switch option {
        case .standard: "Map"
        case .hybrid: "Hybrid"
        case .imagery: "Satellite"
        }
    }
}

private struct MapStyleSegmentButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    let title: String
    let accessibilityTitle: String
    let isSelected: Bool
    let thumbNamespace: Namespace.ID
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(
                    isSelected
                        ? TrailStyle.accent
                        : (isHovered ? TrailStyle.ink : TrailStyle.inkSecondary)
                )
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 10)
                .frame(minHeight: 26)
                .background {
                    if isSelected {
                        Capsule(style: .continuous)
                            .fill(TrailStyle.accentSoft)
                            .overlay {
                                Capsule(style: .continuous)
                                    .strokeBorder(TrailStyle.accentBorder, lineWidth: 0.75)
                            }
                            .matchedGeometryEffect(id: "mapStyleThumb", in: thumbNamespace)
                    } else if isHovered {
                        Capsule(style: .continuous)
                            .fill(TrailStyle.ink.opacity(0.06))
                    }
                }
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(TrailMotion.resolved(TrailMotion.hover, reduceMotion: reduceMotion)) {
                isHovered = hovering
            }
        }
        .help("Map style: \(accessibilityTitle)")
        .accessibilityLabel(accessibilityTitle)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct MapLegendView: View {
    let showPlace: Bool

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 5) {
                Capsule(style: .continuous)
                    .fill(TrailStyle.accent)
                    .frame(width: 12, height: 2.5)
                    .accessibilityHidden(true)
                Text("Trail")
            }

            HStack(spacing: 5) {
                Circle()
                    .fill(TrailStyle.surface)
                    .frame(width: 7.5, height: 7.5)
                    .overlay {
                        Circle()
                            .strokeBorder(TrailStyle.accent, lineWidth: 1.6)
                    }
                    .accessibilityHidden(true)
                Text("Sighting")
            }

            if showPlace {
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(TrailStyle.landmark)
                        .frame(width: 6.5, height: 6.5)
                        .rotationEffect(.degrees(45))
                        .accessibilityHidden(true)
                    Text("Place")
                }
            }
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(TrailStyle.inkSecondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .trailMapChrome(cornerRadius: 10)
    }
}

// MARK: - Bottom Floating Hero Card (isolated leaves prevent Map redraws)

private struct TrackerHeroCard: View {
    @Environment(AppModel.self) private var model
    let device: TrackerDevice

    var body: some View {
        let sighting = model.selectedSighting ?? model.activeLatestSighting
        let isRinging = model.ringingDeviceID == device.id
        let isSoundBusy = model.soundBusyDeviceID == device.id

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 11) {
                ZStack {
                    Circle()
                        .fill(isRinging ? TrailStyle.statusError.opacity(0.16) : TrailStyle.accentSoft)
                        .frame(width: 38, height: 38)
                    Image(systemName: isRinging ? "speaker.wave.2.fill" : TrailDeviceIcon.symbol(for: device.name))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isRinging ? TrailStyle.statusError : TrailStyle.accent)
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(device.name)
                            .font(.headline)
                            .foregroundStyle(TrailStyle.ink)
                            .lineLimit(1)
                        if let sighting {
                            LiveRelativeTimeText(
                                timestampMS: sighting.effectiveTimeMS,
                                prefix: sighting.providerTimestampMS == nil ? "Recorded" : "Reported",
                                font: .callout,
                                color: TrailStyle.inkMuted,
                                monospacedDigits: true
                            )
                            .lineLimit(1)
                        }
                    }

                    HeroAddressSubtitle(sighting: sighting)
                }

                Spacer(minLength: 4)
                trackingStatusDot(for: device)
            }

            HeroMetadataRow(sighting: sighting)

            PollStageBanner()

            HStack(spacing: 8) {
                LocateHeroButton()

                SoundHeroButton(
                    isRinging: isRinging,
                    isBusy: isSoundBusy,
                    canPlay: model.canPlaySound || isRinging,
                    action: model.toggleSoundForSelectedDevice
                )

                Spacer(minLength: 0)

                Menu {
                    Button {
                        model.openSelectedInAppleMaps()
                    } label: {
                        Label("Open in Apple Maps", systemImage: "map")
                    }
                    .disabled(!model.canFocusSelectedSighting)

                    Button {
                        model.copySelectedCoordinates()
                    } label: {
                        Label("Copy Coordinates", systemImage: "doc.on.doc")
                    }
                    .disabled(!model.canFocusSelectedSighting)

                    ResolveAddressMenuButton(sighting: sighting)

                    Divider()

                    HistoryMenuButton()
                } label: {
                    TrailEllipsisButtonLabel(size: 32, surfaceFilled: true)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("More tracker actions")
                .accessibilityLabel("More tracker actions")
            }
        }
        .padding(14)
        .frame(minWidth: 288, maxWidth: 376, alignment: .leading)
        .trailMapChrome(cornerRadius: 16)
    }

    private func trackingStatusDot(for device: TrackerDevice) -> some View {
        let color = device.trackingEnabled ? TrailStyle.statusSuccess : TrailStyle.inkMuted
        return ZStack {
            if device.trackingEnabled {
                Circle()
                    .fill(color.opacity(0.22))
                    .frame(width: 14, height: 14)
            }
            Circle()
                .fill(color)
                .frame(width: 7.5, height: 7.5)
        }
        .frame(width: 16, height: 16)
        .help(device.trackingEnabled ? "Auto-polling enabled" : "Auto-polling paused")
        .accessibilityLabel(device.trackingEnabled ? "Auto-polling enabled" : "Auto-polling paused")
    }
}

private struct HeroAddressSubtitle: View {
    @Environment(AppModel.self) private var model
    let sighting: Sighting?

    var body: some View {
        let label = model.selectedAddress ?? model.activeLatestLabel

        if let label, !label.isEmpty {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(TrailStyle.inkSecondary)
                .lineLimit(2)
        } else if let sighting, sighting.kind == .geographic, sighting.latitude != nil, sighting.longitude != nil {
            CopyableCoordinatesButton(text: TrailFormatters.coordinate(sighting), font: .subheadline.monospacedDigit(), color: TrailStyle.inkSecondary)
        } else if model.isShowingOutOfWindowEmptyState {
            HStack(spacing: 6) {
                Text("No sightings in \(model.historyWindow.rawValue).")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(TrailStyle.warningBadgeInk)
                Button("Show Latest") {
                    Task { await model.jumpToLatestSightingWindow() }
                }
                .buttonStyle(.link)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(TrailStyle.accent)
            }
        } else {
            Text("No sightings recorded yet.")
                .font(.subheadline)
                .foregroundStyle(TrailStyle.inkMuted)
        }
    }
}

private struct HeroMetadataRow: View {
    @Environment(AppModel.self) private var model
    let sighting: Sighting?

    var body: some View {
        if let sighting, sighting.kind == .geographic, sighting.latitude != nil {
            let showCoords = (model.selectedAddress ?? model.activeLatestLabel).map { !$0.isEmpty } ?? false
            let showAccuracy = sighting.accuracy != nil
            let showGeocodeStatus = model.geocodingStatus != .idle

            if showCoords || showAccuracy || showGeocodeStatus {
                HStack(spacing: 6) {
                    if showCoords {
                        CopyableCoordinatesButton(
                            text: TrailFormatters.coordinate(sighting),
                            font: .caption.monospacedDigit(),
                            color: TrailStyle.inkMuted
                        )
                    }
                    if showCoords && showAccuracy {
                        Text("·")
                            .font(.caption)
                            .foregroundStyle(TrailStyle.inkMuted.opacity(0.65))
                            .accessibilityHidden(true)
                    }
                    if let accuracy = sighting.accuracy {
                        Text("±\(Int(accuracy.rounded())) m")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(TrailStyle.inkMuted)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    GeocodeStatusBadge()
                }
            }
        }
    }
}

private struct CopyableCoordinatesButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    let text: String
    let font: Font
    let color: Color

    var body: some View {
        Button {
            model.copySelectedCoordinates()
        } label: {
            Text(text)
                .font(font)
                .foregroundStyle(isHovered ? TrailStyle.accent : color)
                .lineLimit(1)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(TrailMotion.resolved(TrailMotion.hover, reduceMotion: reduceMotion)) {
                isHovered = hovering
            }
        }
        .help("Copy coordinates")
        .accessibilityLabel("Copy coordinates: \(text)")
    }
}

private struct GeocodeStatusBadge: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.geocodingStatus {
        case .resolving:
            HStack(spacing: 4) {
                ProgressView().controlSize(.mini)
                Text("Resolving…")
                    .font(.caption)
                    .foregroundStyle(TrailStyle.inkMuted)
            }
        case .rateLimited:
            Text("Lookup paused")
                .font(.caption.weight(.medium))
                .foregroundStyle(TrailStyle.warningBadgeInk)
                .help("Reverse geocoding is temporarily rate-limited.")
        case .unavailable:
            Text("Address unavailable")
                .font(.caption)
                .foregroundStyle(TrailStyle.inkMuted)
        case .failed(let message):
            Text("Address failed")
                .font(.caption)
                .foregroundStyle(TrailStyle.statusError)
                .help(message)
        case .idle:
            EmptyView()
        }
    }
}

private struct PollStageBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.connectionState == .polling {
            VStack(alignment: .leading, spacing: 5) {
                ProgressView()
                    .progressViewStyle(.linear)
                    .tint(TrailStyle.accent)
                if let stage = model.pollStageMessage {
                    Text(stage)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(TrailStyle.inkSecondary)
                        .lineLimit(1)
                }
            }
        }
    }
}

private struct ResolveAddressMenuButton: View {
    @Environment(AppModel.self) private var model
    let sighting: Sighting?

    var body: some View {
        if !model.isGeocodingEnabled
            && !model.isDemoMode
            && model.selectedAddress == nil
            && sighting?.kind == .geographic {
            Button {
                Task { await model.enableGeocodingAndResolve() }
            } label: {
                Label("Resolve Address", systemImage: "mappin.and.ellipse")
            }
            .disabled(model.geocodingStatus == .resolving)
        }
    }
}

private struct HistoryMenuButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            withAnimation(TrailMotion.resolved(TrailMotion.surface, reduceMotion: reduceMotion)) {
                model.toggleInspector()
            }
        } label: {
            Label(
                model.isInspectorPresented
                    ? "Hide History (\(model.filteredGroups.count))"
                    : "History (\(model.filteredGroups.count))",
                systemImage: "clock.arrow.circlepath"
            )
        }
    }
}

/// Isolates 1-second cooldown ticks so only this button re-renders, with locked width.
private struct LocateHeroButton: View {
    @Environment(AppModel.self) private var model

    private var title: String {
        if model.isBusy { return "Locating…" }
        if model.cooldownRemainingSeconds > 0 { return "Wait \(model.cooldownRemainingSeconds)s" }
        return "Locate Now"
    }

    var body: some View {
        Button(action: model.startPollNow) {
            Label(
                title,
                systemImage: model.isBusy ? "dot.radiowaves.left.and.right" : "location.fill"
            )
            .font(.callout.weight(.semibold))
            .monospacedDigit()
            .lineLimit(1)
            .frame(minWidth: 102, alignment: .center)
        }
        .buttonStyle(.trailProminent)
        .disabled(!model.canPollNow)
    }
}

private struct SoundHeroButton: View {
    let isRinging: Bool
    let isBusy: Bool
    let canPlay: Bool
    let action: () -> Void

    var body: some View {
        if isRinging {
            Button(role: .destructive, action: action) {
                HStack(spacing: 5) {
                    if isBusy {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "stop.fill")
                    }
                    Text("Stop Sound")
                }
                .font(.callout.weight(.semibold))
                .lineLimit(1)
            }
            .buttonStyle(.trailProminent)
            .disabled(isBusy)
            .help("Stop ringing the tracker (⌘⇧S)")
        } else {
            Button(action: action) {
                HStack(spacing: 5) {
                    if isBusy {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "speaker.wave.2.fill")
                    }
                    Text("Play Sound")
                }
                .font(.callout.weight(.medium))
                .lineLimit(1)
            }
            .buttonStyle(.trailSecondary)
            .disabled(!canPlay || isBusy)
            .help("Ring the selected tracker (⌘⇧S)")
        }
    }
}

private struct ChooseTrackerPrompt: View {
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            EmptyStateIllustration(systemImage: "location.slash", tint: TrailStyle.inkMuted, size: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text("Choose a tracker")
                    .font(.headline)
                    .foregroundStyle(TrailStyle.ink)
                Text("Pick a tracker from the sidebar or sign in with Google to view locations.")
                    .font(.subheadline)
                    .foregroundStyle(TrailStyle.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(minWidth: 260, maxWidth: 360, alignment: .leading)
        .trailMapChrome(cornerRadius: 16)
    }
}

// MARK: - Map Annotation Shapes & Button Style

private struct PinPointerStem: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// Strokes only the two diagonal sides so the stem merges cleanly with the pill fill.
private struct PinPointerSides: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        return path
    }
}

private struct AtlasPinButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(reduceMotion || !configuration.isPressed ? 1.0 : 0.95)
            .animation(
                TrailMotion.resolved(TrailMotion.press, reduceMotion: reduceMotion),
                value: configuration.isPressed
            )
    }
}

// MARK: - Map Annotation Views (Plain inputs only — NO @Environment(AppModel.self))

private struct JumpToLatestButton: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    let deviceName: String
    let windowLabel: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: TrailDeviceIcon.symbol(for: deviceName))
                        .font(.caption.weight(.semibold))
                        .accessibilityHidden(true)
                    Text("Jump to latest")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(TrailStyle.onAccent)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(isHovered ? TrailStyle.accentHover : TrailStyle.accent, in: Capsule(style: .continuous))
                .overlay {
                    Capsule(style: .continuous)
                        .strokeBorder(TrailStyle.surface, lineWidth: 1.5)
                }

                PinPointerStem()
                    .fill(isHovered ? TrailStyle.accentHover : TrailStyle.accent)
                    .frame(width: 10, height: 6.5)
                    .overlay {
                        PinPointerSides()
                            .stroke(TrailStyle.surface, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
                    }
                    .offset(y: -1.8)
                    .zIndex(1)
            }
            .shadow(
                color: TrailStyle.elevationShadow(isDark: colorScheme == .dark, emphasized: isHovered),
                radius: isHovered ? 9 : 6,
                x: 0,
                y: isHovered ? 4 : 2
            )
            .offset(y: isHovered && !reduceMotion ? -2 : 0)
        }
        .buttonStyle(AtlasPinButtonStyle())
        .onHover { hovering in
            withAnimation(TrailMotion.resolved(TrailMotion.hover, reduceMotion: reduceMotion)) {
                isHovered = hovering
            }
        }
        .help("Latest sighting is outside the \(windowLabel) filter — widen the window to view it")
    }
}

private struct SemanticPlacePinLabel: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    let place: SemanticPlace
    let isPlaceSelected: Bool
    let action: () -> Void

    private var strokeColor: Color {
        isPlaceSelected || isHovered ? TrailStyle.landmark : TrailStyle.landmarkBorder
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 0) {
                HStack(spacing: 5) {
                    Image(systemName: "diamond.fill")
                        .font(.system(size: 7.5, weight: .bold))
                        .foregroundStyle(TrailStyle.landmark)
                        .accessibilityHidden(true)
                    Text(place.label)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(TrailStyle.landmark)
                        .lineLimit(1)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(TrailStyle.landmarkSoft.opacity(0.96), in: Capsule(style: .continuous))
                .overlay {
                    Capsule(style: .continuous)
                        .strokeBorder(strokeColor, lineWidth: isPlaceSelected ? 1.8 : 1.0)
                }

                PinPointerStem()
                    .fill(TrailStyle.landmark)
                    .frame(width: 8, height: 5)
                    .offset(y: -0.5)
            }
            .shadow(
                color: TrailStyle.elevationShadow(
                    isDark: colorScheme == .dark,
                    emphasized: isPlaceSelected || isHovered
                ),
                radius: isPlaceSelected || isHovered ? 8 : 4,
                x: 0,
                y: isHovered ? 3 : 2
            )
            .offset(y: isHovered && !reduceMotion ? -2 : 0)
        }
        .buttonStyle(AtlasPinButtonStyle())
        .onHover { hovering in
            withAnimation(TrailMotion.resolved(TrailMotion.hover, reduceMotion: reduceMotion)) {
                isHovered = hovering
            }
        }
        .accessibilityLabel("User-mapped approximate place: \(place.label)")
        .accessibilityAddTraits(isPlaceSelected ? .isSelected : [])
    }
}

private struct FeaturedDevicePin: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    let deviceName: String
    let deviceIcon: String
    let timestampMS: Int64
    let isSelected: Bool
    let isPolling: Bool
    let isRinging: Bool
    let action: () -> Void

    private var isActiveSignal: Bool { isPolling || isRinging }
    private var shouldPulse: Bool { isActiveSignal && !reduceMotion }
    private var pinFill: Color { isRinging ? TrailStyle.statusError : TrailStyle.accent }
    private var pinForeground: Color { isRinging ? TrailStyle.onStatusError : TrailStyle.onAccent }
    private var isDark: Bool { colorScheme == .dark }

    private var accessibilityText: String {
        var parts = [deviceName, "latest sighting \(TrailFormatters.absoluteDate(timestampMS))"]
        if isRinging { parts.append("ringing") }
        else if isPolling { parts.append("locating") }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        // Root 88x88 ZStack keeps Annotation(anchor: .center) strictly on the pin disc center.
        ZStack {
            if isActiveSignal && reduceMotion {
                Circle()
                    .fill(pinFill.opacity(0.16))
                    .frame(width: 54, height: 54)
                    .allowsHitTesting(false)
                Circle()
                    .stroke(pinFill.opacity(0.46), lineWidth: 1.5)
                    .frame(width: 54, height: 54)
                    .allowsHitTesting(false)
            } else if shouldPulse {
                FixedStrokePulseRing(color: pinFill)
                    .allowsHitTesting(false)
            }

            Button(action: action) {
                pinDisc
                    .overlay(alignment: .top) {
                        captionPill
                            .fixedSize()
                            .offset(y: 40)
                    }
            }
            .buttonStyle(AtlasPinButtonStyle())
            .onHover { hovering in
                withAnimation(TrailMotion.resolved(TrailMotion.hover, reduceMotion: reduceMotion)) {
                    isHovered = hovering
                }
            }
            .accessibilityLabel(accessibilityText)
            .accessibilityHint("Selects the latest sighting")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
        .frame(width: 88, height: 88)
    }

    private var pinDisc: some View {
        ZStack {
            Circle()
                .fill(pinFill)
                .overlay {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [Color.white.opacity(0.24), Color.clear],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                }
                .overlay {
                    Circle()
                        .strokeBorder(TrailStyle.surface, lineWidth: isSelected ? 3 : 2.25)
                }
                .overlay {
                    Circle()
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(isDark ? 0.24 : 0.45), TrailStyle.ink.opacity(0.12)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.75
                        )
                }
                .shadow(
                    color: pinFill.opacity(isDark ? 0.45 : 0.30),
                    radius: isActiveSignal ? 10 : 7,
                    x: 0,
                    y: 3
                )
                .shadow(
                    color: Color.black.opacity(isDark ? 0.42 : 0.18),
                    radius: 4,
                    x: 0,
                    y: 2
                )

            Image(systemName: isRinging ? "speaker.wave.2.fill" : deviceIcon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(pinForeground)
        }
        .frame(width: 34, height: 34)
        .scaleEffect(isHovered ? 1.07 : 1.0)
    }

    private var captionPill: some View {
        HStack(spacing: 4) {
            Text(deviceName)
                .font(.caption.weight(.semibold))
                .foregroundStyle(TrailStyle.ink)
                .lineLimit(1)
                .truncationMode(.tail)
            Text("·")
                .font(.caption.weight(.semibold))
                .foregroundStyle(TrailStyle.inkMuted)
                .accessibilityHidden(true)
            LiveRelativeTimeText(
                timestampMS: timestampMS,
                font: .caption.weight(.medium),
                color: TrailStyle.inkSecondary,
                monospacedDigits: true
            )
            .lineLimit(1)
            .layoutPriority(1)
        }
        .frame(maxWidth: 196)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background {
            Capsule(style: .continuous)
                .fill(.regularMaterial)
                .overlay {
                    Capsule(style: .continuous)
                        .fill(TrailStyle.surface.opacity(isDark ? 0.56 : 0.74))
                }
        }
        .overlay {
            Capsule(style: .continuous)
                .strokeBorder(TrailStyle.hairline, lineWidth: 0.75)
        }
        .shadow(
            color: TrailStyle.elevationShadow(isDark: isDark),
            radius: 4,
            x: 0,
            y: 1
        )
    }
}

/// Fixed-stroke pulse circle animating strictly compositor opacity and scale.
private struct FixedStrokePulseRing: View {
    let color: Color
    @State private var pulse = false

    var body: some View {
        Circle()
            .stroke(color, lineWidth: 2)
            .frame(width: 34, height: 34)
            .scaleEffect(pulse ? 2.4 : 1.0)
            .opacity(pulse ? 0.0 : 0.56)
            .onAppear { start() }
            .onChange(of: color) { _, _ in start() }
            .onDisappear { reset() }
    }

    private func start() {
        reset()
        withAnimation(.easeOut(duration: 1.5).repeatForever(autoreverses: false)) {
            pulse = true
        }
    }

    private func reset() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            pulse = false
        }
    }
}

private struct HistoricalDotPin: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    let recency: Double
    let timestampMS: Int64
    let isSelected: Bool
    let action: () -> Void

    private var dotScale: CGFloat {
        let base: CGFloat = isSelected ? 1.24 : (0.68 + 0.32 * recency)
        return base * (isHovered ? 1.18 : 1.0)
    }

    private var dotOpacity: Double {
        isSelected || isHovered ? 1.0 : (0.50 + 0.50 * recency)
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                // Cobalt halo ring composited smoothly via scale + opacity.
                Circle()
                    .fill(TrailStyle.accent.opacity(0.18))
                    .overlay {
                        Circle()
                            .strokeBorder(TrailStyle.accent.opacity(0.52), lineWidth: 1.25)
                    }
                    .frame(width: 22, height: 22)
                    .scaleEffect(isSelected ? 1.0 : 0.55)
                    .opacity(isSelected ? 1.0 : 0.0)

                Circle()
                    .fill(isSelected ? TrailStyle.accent : TrailStyle.surface)
                    .frame(width: 12, height: 12)
                    .overlay {
                        Circle()
                            .strokeBorder(
                                isSelected ? TrailStyle.surface : TrailStyle.accent,
                                lineWidth: isSelected ? 2.2 : 1.75
                            )
                    }
                    .shadow(
                        color: Color.black.opacity(colorScheme == .dark ? 0.38 : 0.16),
                        radius: isSelected || isHovered ? 4 : 2,
                        x: 0,
                        y: 1
                    )
                    .scaleEffect(dotScale)
                    .opacity(dotOpacity)
            }
            .frame(width: 28, height: 28)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(TrailMotion.resolved(TrailMotion.hover, reduceMotion: reduceMotion)) {
                isHovered = hovering
            }
        }
        .animation(TrailMotion.resolved(TrailMotion.control, reduceMotion: reduceMotion), value: isSelected)
        .help(TrailFormatters.absoluteDate(timestampMS))
        .accessibilityLabel(
            isSelected
                ? "Selected historical sighting, \(TrailFormatters.absoluteDate(timestampMS))"
                : "Historical sighting, \(TrailFormatters.absoluteDate(timestampMS))"
        )
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
