import MapKit
import SwiftUI
import TagTrailCore

private enum TrailMapStyle: String, CaseIterable, Identifiable {
    case standard = "Standard"
    case hybrid = "Hybrid"
    case imagery = "Satellite"

    var id: String { rawValue }

    var mapStyle: MapStyle {
        switch self {
        case .standard: .standard(elevation: .flat, emphasis: .muted)
        case .hybrid: .hybrid(elevation: .flat)
        case .imagery: .imagery(elevation: .flat)
        }
    }
}

struct MapCanvasView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var position: MapCameraPosition = .automatic
    @State private var style: TrailMapStyle = .standard

    /// Hard cap on map annotations. MapKit materializes an NSImage-backed
    /// annotation view per point; bounding keeps CoreUI caches lean.
    private static let hardMapPointLimit = 150

    private var geographic: [Sighting] {
        model.observations.filter { $0.kind == .geographic && $0.latitude != nil && $0.longitude != nil }
    }

    private var points: [Sighting] {
        let trailing = Array(geographic.suffix(Self.hardMapPointLimit))
        if let selectedID = model.selectedSightingID,
           let selected = geographic.first(where: { $0.id == selectedID }),
           !trailing.contains(where: { $0.id == selectedID }) {
            return (Array(geographic.suffix(max(0, Self.hardMapPointLimit - 1))) + [selected])
                .sorted { ($0.effectiveTimeMS, $0.id) < ($1.effectiveTimeMS, $1.id) }
        }
        return trailing
    }

    private var segments: [[Sighting]] {
        let visibleIDs = Set(points.map(\.id))
        return Simplifier.segments(points)
            .map { $0.filter { visibleIDs.contains($0.id) } }
            .filter { !$0.isEmpty }
    }

    private var outOfWindowMarker: Sighting? {
        guard model.isShowingOutOfWindowEmptyState,
              let latest = model.latestObservation,
              latest.kind == .geographic,
              latest.latitude != nil,
              latest.longitude != nil else { return nil }
        return latest
    }

    private var canFitOrFocus: Bool {
        !points.isEmpty || !model.semanticPlaces.isEmpty || outOfWindowMarker != nil
    }

    var body: some View {
        ZStack {
            if !canFitOrFocus {
                ContentUnavailableView {
                    Label("No map coordinates in view", systemImage: "map")
                } description: {
                    if model.isShowingOutOfWindowEmptyState {
                        Text("No sightings fall within \(model.historyWindow.rawValue). Jump to the latest sighting or widen the filter.")
                    } else {
                        Text("Geographic sightings and user-mapped semantic places appear here once collected.")
                    }
                } actions: {
                    if model.isShowingOutOfWindowEmptyState {
                        Button("Jump to Latest Sighting") {
                            Task { await model.jumpToLatestSightingWindow() }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(TrailStyle.indigo)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .controlBackgroundColor))
            } else {
                Map(position: $position, interactionModes: [.pan, .zoom, .pitch]) {
                    ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                        if segment.count > 1 {
                            MapPolyline(coordinates: segment.compactMap(coordinateValue))
                                .stroke(
                                    TrailStyle.gradient,
                                    style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [6, 5])
                                )
                        }
                    }

                    ForEach(points) { sighting in
                        if let coordinate = coordinateValue(sighting) {
                            let isLatest = sighting.id == points.last?.id
                            let isSelected = sighting.id == model.selectedSightingID

                            if (isSelected || (model.selectedSightingID == nil && isLatest)),
                               let accuracy = sighting.accuracy, accuracy > 0 {
                                MapCircle(center: coordinate, radius: accuracy)
                                    .foregroundStyle(TrailStyle.indigo.opacity(0.11))
                                    .stroke(TrailStyle.indigo.opacity(0.28), lineWidth: 1.2)
                            }

                            Annotation(
                                isLatest ? "Latest in window" : "Historical sighting",
                                coordinate: coordinate,
                                anchor: .center
                            ) {
                                SightingMapPin(isLatest: isLatest, isSelected: isSelected) {
                                    model.selectSighting(sighting.id)
                                }
                            }
                        }
                    }

                    if let fallback = outOfWindowMarker, let coordinate = coordinateValue(fallback) {
                        if let accuracy = fallback.accuracy, accuracy > 0 {
                            MapCircle(center: coordinate, radius: accuracy)
                                .foregroundStyle(Color.orange.opacity(0.08))
                                .stroke(Color.orange.opacity(0.25), lineWidth: 1)
                        }
                        Annotation("Last known (outside filter)", coordinate: coordinate, anchor: .bottom) {
                            Button {
                                Task { await model.jumpToLatestSightingWindow() }
                            } label: {
                                Label("Last known", systemImage: "clock.arrow.circlepath")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(.orange, in: Capsule())
                                    .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
                            }
                            .buttonStyle(.plain)
                            .help("Latest sighting is outside the \(model.historyWindow.rawValue) filter. Click to widen window.")
                        }
                    }

                    ForEach(model.semanticPlaces) { place in
                        Annotation(
                            "Mapped place: \(place.label)",
                            coordinate: CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude),
                            anchor: .bottom
                        ) {
                            let matchingSighting = model.observations.last {
                                $0.kind == .semantic && $0.semanticLabel == place.label
                            }
                            Button {
                                if let matchingSighting {
                                    model.selectSighting(matchingSighting.id)
                                }
                            } label: {
                                Label(place.label, systemImage: "mappin.and.ellipse")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(.orange.gradient, in: Capsule())
                                    .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("User-mapped approximate place: \(place.label)")
                        }
                    }
                }
                .mapStyle(style.mapStyle)
                .mapControlVisibility(.automatic)
                .onAppear { fitAll(animated: false) }
                .overlay(alignment: .topTrailing) {
                    mapOverlayControls
                        .padding(12)
                }
                .overlay(alignment: .bottomLeading) {
                    mapLegend
                        .padding(12)
                }
            }
        }
        .onAppear { fitAll(animated: false) }
        .onChange(of: model.mapFitToken) { _, _ in fitAll(animated: !reduceMotion) }
        .onChange(of: model.mapFocusToken) { _, _ in focusSelected(animated: !reduceMotion) }
    }

    private var mapOverlayControls: some View {
        HStack(spacing: 6) {
            Picker("Map style", selection: $style) {
                ForEach(TrailMapStyle.allCases) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 190)

            Button {
                model.focusSelectedSighting()
            } label: {
                Image(systemName: "scope")
            }
            .help("Focus selected sighting (⌘L)")
            .disabled(!model.canFocusSelectedSighting)

            Button {
                model.requestMapFit()
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
            }
            .help("Fit trail to sightings (⌘0)")
            .disabled(!canFitOrFocus)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .padding(6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .shadow(color: .black.opacity(0.1), radius: 6, y: 2)
    }

    private var mapLegend: some View {
        HStack(spacing: 10) {
            legendItem(color: AnyShapeStyle(TrailStyle.gradient), title: "Latest / Selected")
            legendItem(color: AnyShapeStyle(Color.white), title: "Historical", border: true)
            if !model.semanticPlaces.isEmpty || outOfWindowMarker != nil {
                legendItem(color: AnyShapeStyle(Color.orange), title: "Mapped / Outside")
            }
        }
        .font(.caption2.weight(.medium))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.1), radius: 5, y: 2)
    }

    private func legendItem(color: AnyShapeStyle, title: String, border: Bool = false) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
                .overlay {
                    if border { Circle().strokeBorder(.black.opacity(0.25), lineWidth: 0.5) }
                }
            Text(title)
                .foregroundStyle(.primary)
        }
    }

    private func fitAll(animated: Bool) {
        var latitudes = points.compactMap(\.latitude) + model.semanticPlaces.map(\.latitude)
        var longitudes = points.compactMap(\.longitude) + model.semanticPlaces.map(\.longitude)
        if latitudes.isEmpty, let fallback = outOfWindowMarker,
           let lat = fallback.latitude, let lon = fallback.longitude {
            latitudes = [lat]
            longitudes = [lon]
        }
        guard !latitudes.isEmpty, let minLat = latitudes.min(), let maxLat = latitudes.max() else { return }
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
        let latitudeSpan = max(0.006, (maxLat - minLat) * 1.6)
        let longitudeSpan = max(0.006, (maxLon - minLon) * 1.6)
        let target = MapCameraPosition.region(MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: normalizedCenter),
            span: MKCoordinateSpan(latitudeDelta: min(170, latitudeSpan), longitudeDelta: min(350, longitudeSpan))
        ))
        if animated {
            withAnimation(.easeInOut(duration: 0.35)) { position = target }
        } else {
            position = target
        }
    }

    private func focusSelected(animated: Bool) {
        guard let sighting = model.selectedSighting else { return }
        let coord: CLLocationCoordinate2D?
        if let c = coordinateValue(sighting) {
            coord = c
        } else if let label = sighting.semanticLabel,
                  let mapped = model.semanticPlaces.first(where: { $0.label == label }) {
            coord = CLLocationCoordinate2D(latitude: mapped.latitude, longitude: mapped.longitude)
        } else {
            coord = nil
        }
        guard let coord else { return }
        let target = MapCameraPosition.region(MKCoordinateRegion(
            center: coord,
            span: MKCoordinateSpan(latitudeDelta: 0.006, longitudeDelta: 0.006)
        ))
        if animated {
            withAnimation(.easeInOut(duration: 0.3)) { position = target }
        } else {
            position = target
        }
    }

    private func coordinateValue(_ sighting: Sighting) -> CLLocationCoordinate2D? {
        guard let latitude = sighting.latitude, let longitude = sighting.longitude else { return nil }
        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

private struct SightingMapPin: View {
    let isLatest: Bool
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                if isLatest {
                    Circle()
                        .stroke(TrailStyle.teal.opacity(0.45), lineWidth: 2)
                        .frame(width: 24, height: 24)
                }
                Circle()
                    .fill(isLatest || isSelected ? AnyShapeStyle(TrailStyle.gradient) : AnyShapeStyle(Color.white))
                    .frame(width: (isLatest || isSelected) ? 15 : 9, height: (isLatest || isSelected) ? 15 : 9)
                    .overlay {
                        Circle()
                            .strokeBorder(isSelected ? Color.white : Color.black.opacity(0.22), lineWidth: isSelected ? 2 : 0.75)
                    }
                    .shadow(color: .black.opacity(isLatest || isSelected ? 0.3 : 0.14), radius: 3, y: 1)
            }
            .padding(4)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isLatest ? "Latest sighting" : "Historical sighting")
    }
}
