import SwiftUI
import TagTrailCore

struct SightingInspectorView: View {
    private enum MapperField: Hashable {
        case label
        case coordinate
    }

    private enum DetailRowID: Hashable {
        case coordinates
        case mapped
        case address
        case timestamp
        case source
        case accuracy
        case altitude
    }

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focusedMapperField: MapperField?

    @State private var copiedField: String?
    @State private var copyResetTask: Task<Void, Never>?
    @State private var hoveredRow: DetailRowID?
    @State private var showingSemanticMapper = false
    @State private var mapperLabel = ""
    @State private var mapperCoordinate = ""
    @State private var mapperError: String?
    @State private var isSavingPlace = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let sighting = model.selectedSighting {
                    VStack(alignment: .leading, spacing: 14) {
                        inspectorHeader(for: sighting)
                        detailsTable(for: sighting)
                        actions(for: sighting)
                    }
                    .transition(.opacity)
                } else {
                    placeholder
                        .transition(.opacity)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(
                TrailMotion.resolved(TrailMotion.fade, reduceMotion: reduceMotion),
                value: model.selectedSighting?.id
            )
        }
        .scrollIndicators(.automatic)
        .background(TrailStyle.canvas)
        .onDisappear {
            copyResetTask?.cancel()
            copyResetTask = nil
        }
    }

    // MARK: Header

    private func inspectorHeader(for sighting: Sighting) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                if let device = model.selectedDevice {
                    Text("\(device.name) · \(device.network)")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(TrailStyle.inkMuted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 4)
                statusBadge(for: sighting)
            }

            Text(headerTitle(for: sighting))
                .font(.title3.weight(.semibold))
                .foregroundStyle(TrailStyle.ink)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

            if sighting.kind == .semantic {
                let isMapped = sighting.semanticLabel.map { label in
                    model.semanticPlaces.contains { $0.label == label }
                } ?? false
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(TrailStyle.landmark)
                        .frame(width: 5.5, height: 5.5)
                        .rotationEffect(.degrees(45))
                        .accessibilityHidden(true)
                    Text(isMapped ? "Mapped semantic place" : "Semantic place")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(TrailStyle.landmark)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(TrailStyle.landmarkSoft, in: Capsule(style: .continuous))
                .overlay {
                    Capsule(style: .continuous)
                        .strokeBorder(TrailStyle.landmarkBorder, lineWidth: 1)
                }
            }
        }
    }

    private func headerTitle(for sighting: Sighting) -> String {
        if let address = model.selectedAddress, !address.isEmpty { return address }
        if let semantic = sighting.semanticLabel, !semantic.isEmpty { return semantic }
        return TrailFormatters.coordinate(sighting)
    }

    @ViewBuilder
    private func statusBadge(for sighting: Sighting) -> some View {
        if model.isShowingOutOfWindowEmptyState {
            badge(
                "Outside filter",
                dotColor: TrailStyle.warningBadgeInk,
                foreground: TrailStyle.warningBadgeInk,
                background: TrailStyle.warningBadgeFill,
                border: TrailStyle.warningBadgeBorder
            )
        } else if sighting.id == model.latestObservation?.id {
            badge(
                "Latest",
                dotColor: TrailStyle.accent,
                foreground: TrailStyle.accent,
                background: TrailStyle.accentSoft,
                border: TrailStyle.accentBorder
            )
        } else {
            badge(
                "Historical",
                dotColor: TrailStyle.inkMuted,
                foreground: TrailStyle.inkSecondary,
                background: TrailStyle.surfaceSubtle,
                border: nil
            )
        }
    }

    private func badge(
        _ text: String,
        dotColor: Color,
        foreground: Color,
        background: Color,
        border: Color?
    ) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(dotColor)
                .frame(width: 5.5, height: 5.5)
                .accessibilityHidden(true)
            Text(text)
                .font(.caption.weight(.semibold))
                .foregroundStyle(foreground)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(background, in: Capsule(style: .continuous))
        .overlay {
            if let border {
                Capsule(style: .continuous)
                    .strokeBorder(border, lineWidth: 1)
            }
        }
        .fixedSize()
    }

    // MARK: Editorial Details Table (Grid / GridRow)

    private func detailRowIDs(for sighting: Sighting) -> [DetailRowID] {
        var rows: [DetailRowID] = []
        if sighting.latitude != nil && sighting.longitude != nil {
            rows.append(.coordinates)
        } else if sighting.kind == .semantic,
                  let label = sighting.semanticLabel,
                  model.semanticPlaces.contains(where: { $0.label == label }) {
            rows.append(.mapped)
        }

        if sighting.kind == .geographic {
            rows.append(.address)
        }

        rows.append(.timestamp)
        rows.append(.source)

        if sighting.accuracy != nil {
            rows.append(.accuracy)
        }
        if sighting.altitude != nil {
            rows.append(.altitude)
        }
        return rows
    }

    private func detailsTable(for sighting: Sighting) -> some View {
        let rows = detailRowIDs(for: sighting)

        return VStack(alignment: .leading, spacing: 0) {
            TrailHairline()
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element) { index, row in
                    detailGridRow(for: row, sighting: sighting)
                        .transition(.opacity)
                    if index < rows.count - 1 {
                        TrailHairline()
                            .gridCellColumns(3)
                            .gridCellUnsizedAxes(.horizontal)
                    }
                }
            }
            .animation(TrailMotion.resolved(TrailMotion.fade, reduceMotion: reduceMotion), value: rows)
            .animation(TrailMotion.resolved(TrailMotion.fade, reduceMotion: reduceMotion), value: model.selectedAddress)
            .animation(TrailMotion.resolved(TrailMotion.fade, reduceMotion: reduceMotion), value: model.geocodingStatus)
            TrailHairline()
        }
    }

    @ViewBuilder
    private func detailGridRow(for row: DetailRowID, sighting: Sighting) -> some View {
        switch row {
        case .coordinates:
            if let lat = sighting.latitude, let lon = sighting.longitude {
                copyableGridRow(
                    id: .coordinates,
                    label: "Coordinates",
                    value: TrailFormatters.coordinate(latitude: lat, longitude: lon),
                    valueColor: TrailStyle.ink,
                    monospacedDigits: true,
                    isCopied: copiedField == "coordinates",
                    onCopy: {
                        copy(TrailFormatters.decimalCoordinate(latitude: lat, longitude: lon), field: "coordinates")
                    }
                )
            }
        case .mapped:
            if sighting.kind == .semantic,
               let label = sighting.semanticLabel,
               let mapped = model.semanticPlaces.first(where: { $0.label == label }) {
                copyableGridRow(
                    id: .mapped,
                    label: "Mapped",
                    value: TrailFormatters.coordinate(latitude: mapped.latitude, longitude: mapped.longitude),
                    valueColor: TrailStyle.landmark,
                    monospacedDigits: true,
                    isCopied: copiedField == "mapped",
                    onCopy: {
                        copy(TrailFormatters.decimalCoordinate(latitude: mapped.latitude, longitude: mapped.longitude), field: "mapped")
                    }
                )
            }
        case .address:
            addressDetailRow
        case .timestamp:
            plainGridRow(
                label: sighting.providerTimestampMS == nil ? "Recorded" : "Reported",
                value: TrailFormatters.absoluteDate(sighting.effectiveTimeMS),
                valueColor: TrailStyle.ink,
                monospacedDigits: true,
                selectable: true
            )
        case .source:
            plainGridRow(
                label: "Source",
                value: "\(sighting.timestampProvenance) · \(sighting.source)",
                valueColor: TrailStyle.inkSecondary,
                monospacedDigits: false,
                selectable: false
            )
        case .accuracy:
            if let accuracy = sighting.accuracy {
                plainGridRow(
                    label: "Accuracy",
                    value: "±\(Int(accuracy.rounded())) m",
                    valueColor: TrailStyle.ink,
                    monospacedDigits: true,
                    selectable: false
                )
            }
        case .altitude:
            if let altitude = sighting.altitude {
                plainGridRow(
                    label: "Altitude",
                    value: "\(Int(altitude.rounded())) m",
                    valueColor: TrailStyle.ink,
                    monospacedDigits: true,
                    selectable: false
                )
            }
        }
    }

    private func copyableGridRow(
        id: DetailRowID,
        label: String,
        value: String,
        valueColor: Color,
        monospacedDigits: Bool,
        isCopied: Bool,
        onCopy: @escaping () -> Void
    ) -> some View {
        let isHovered = hoveredRow == id

        return GridRow(alignment: .firstTextBaseline) {
            Text(label)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(isHovered || isCopied ? TrailStyle.inkSecondary : TrailStyle.inkMuted)
                .padding(.trailing, 12)
                .padding(.vertical, 8)
                .gridColumnAlignment(.leading)
                .onHover { setHovered(id, hovering: $0) }

            Text(value)
                .font(monospacedDigits ? .callout.weight(.medium).monospacedDigit() : .callout.weight(.medium))
                .foregroundStyle(valueColor)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 6)
                .padding(.vertical, 8)
                .gridColumnAlignment(.leading)
                .onHover { setHovered(id, hovering: $0) }
                .accessibilityAction(named: Text("Copy \(label)")) {
                    onCopy()
                }

            InlineCopyButton(
                label: label,
                isCopied: isCopied,
                rowHovered: isHovered,
                onCopy: onCopy
            )
            .padding(.vertical, 4)
            .onHover { setHovered(id, hovering: $0) }
            .gridColumnAlignment(.trailing)
        }
        .animation(TrailMotion.resolved(TrailMotion.hover, reduceMotion: reduceMotion), value: isHovered)
        .animation(TrailMotion.resolved(TrailMotion.fade, reduceMotion: reduceMotion), value: isCopied)
    }

    @ViewBuilder
    private var addressDetailRow: some View {
        if let address = model.selectedAddress, !address.isEmpty {
            copyableGridRow(
                id: .address,
                label: "Address",
                value: address,
                valueColor: TrailStyle.ink,
                monospacedDigits: false,
                isCopied: copiedField == "address",
                onCopy: {
                    copy(address, field: "address")
                }
            )
            .transition(.opacity)
        } else {
            GridRow(alignment: .firstTextBaseline) {
                Text("Address")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(TrailStyle.inkMuted)
                    .padding(.trailing, 12)
                    .padding(.vertical, 8)
                    .gridColumnAlignment(.leading)

                Group {
                    switch model.geocodingStatus {
                    case .resolving:
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            Text("Resolving via Apple Maps…")
                                .font(.callout)
                                .foregroundStyle(TrailStyle.inkSecondary)
                        }
                    case .rateLimited:
                        Text("Paused — geocoding rate limit reached")
                            .font(.callout)
                            .foregroundStyle(TrailStyle.warningBadgeInk)
                    case .unavailable:
                        Text("Address lookup unavailable")
                            .font(.callout)
                            .foregroundStyle(TrailStyle.inkMuted)
                    case .failed(let message):
                        Text("Lookup failed")
                            .font(.callout)
                            .foregroundStyle(TrailStyle.statusError)
                            .help(message)
                    case .idle:
                        Text(model.isDemoMode ? "Synthetic demo place" : (model.isGeocodingEnabled ? "No street address found" : "Off"))
                            .font(.callout)
                            .foregroundStyle(TrailStyle.inkMuted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8)
                .gridCellColumns(2)
                .gridColumnAlignment(.leading)
            }
            .transition(.opacity)
        }
    }

    private func plainGridRow(
        label: String,
        value: String,
        valueColor: Color,
        monospacedDigits: Bool,
        selectable: Bool
    ) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(label)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(TrailStyle.inkMuted)
                .padding(.trailing, 12)
                .padding(.vertical, 8)
                .gridColumnAlignment(.leading)

            Group {
                if selectable {
                    Text(value)
                        .textSelection(.enabled)
                } else {
                    Text(value)
                }
            }
            .font(monospacedDigits ? .callout.weight(.medium).monospacedDigit() : .callout.weight(.medium))
            .foregroundStyle(valueColor)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
            .gridCellColumns(2)
            .gridColumnAlignment(.leading)
        }
    }

    private func setHovered(_ row: DetailRowID, hovering: Bool) {
        if hovering {
            hoveredRow = row
        } else if hoveredRow == row {
            hoveredRow = nil
        }
    }

    private func copy(_ text: String, field: String) {
        TrailFormatters.copyToPasteboard(text)
        let apply = { copiedField = field }
        if reduceMotion {
            apply()
        } else {
            withAnimation(TrailMotion.fade, apply)
        }
        copyResetTask?.cancel()
        copyResetTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            if copiedField == field {
                if reduceMotion {
                    copiedField = nil
                } else {
                    withAnimation(TrailMotion.fade) {
                        copiedField = nil
                    }
                }
            }
        }
    }

    // MARK: Actions (stable compact controlSize(.small) layout — zero ViewThatFits snapping)

    private func actions(for sighting: Sighting) -> some View {
        let canFocus = model.canFocusSelectedSighting
        let semanticLabel = sighting.kind == .semantic ? sighting.semanticLabel : nil
        let showResolveAddress = !model.isGeocodingEnabled
            && !model.isDemoMode
            && model.selectedAddress == nil
            && sighting.kind == .geographic

        return VStack(alignment: .leading, spacing: 8) {
            if canFocus {
                HStack(spacing: 8) {
                    focusButton
                    mapsButton
                    Spacer(minLength: 0)
                }
            }

            if let label = semanticLabel {
                semanticPlaceButton(label: label, primary: !canFocus)
            } else if showResolveAddress {
                resolveAddressButton
            }
        }
        .controlSize(.small)
        .popover(isPresented: $showingSemanticMapper, arrowEdge: .top) {
            semanticMapperPopover
        }
    }

    private var focusButton: some View {
        Button {
            model.focusSelectedSighting()
        } label: {
            Label("Focus", systemImage: "scope")
        }
        .buttonStyle(.trailProminent)
    }

    private var mapsButton: some View {
        Button {
            model.openSelectedInAppleMaps()
        } label: {
            Label("Maps", systemImage: "map")
        }
        .buttonStyle(.trailSecondary)
    }

    @ViewBuilder
    private func semanticPlaceButton(label: String, primary: Bool) -> some View {
        let isMapped = model.semanticPlaces.contains { $0.label == label }
        let button = Button {
            mapperLabel = label
            mapperError = nil
            if let existing = model.semanticPlaces.first(where: { $0.label == label }) {
                mapperCoordinate = TrailFormatters.decimalCoordinate(latitude: existing.latitude, longitude: existing.longitude)
            } else {
                mapperCoordinate = ""
            }
            showingSemanticMapper = true
        } label: {
            Label(isMapped ? "Edit Place…" : "Map Place…", systemImage: "mappin.and.ellipse")
        }

        if primary {
            button.buttonStyle(.trailProminent)
        } else {
            button.buttonStyle(.trailSecondary)
        }
    }

    private var resolveAddressButton: some View {
        Button {
            Task { await model.enableGeocodingAndResolve() }
        } label: {
            Label("Resolve Address", systemImage: "mappin.and.ellipse")
        }
        .buttonStyle(.trailSecondary)
        .disabled(model.geocodingStatus == .resolving)
        .help("Enable Apple reverse geocoding and look up the street address")
    }

    // MARK: Semantic place popover (flattened, tonal inputs, composited focus rings)

    private var semanticMapperPopover: some View {
        let trimmedLabel = mapperLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCoordinate = mapperCoordinate.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedCoord = Self.parseCoordinate(mapperCoordinate)
        let isCoordInvalid = !trimmedCoordinate.isEmpty && parsedCoord == nil
        let canSave = !trimmedLabel.isEmpty && parsedCoord != nil && !isSavingPlace

        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "mappin.and.ellipse")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(TrailStyle.landmark)
                    .frame(width: 30, height: 30)
                    .background(TrailStyle.landmarkSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 1) {
                    Text("Map Semantic Place")
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(TrailStyle.ink)
                    Text("Assign approximate coordinates. Raw reports stay untouched.")
                        .font(.subheadline)
                        .foregroundStyle(TrailStyle.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(16)

            TrailHairline()

            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Label")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(TrailStyle.inkSecondary)
                    mapperField(
                        placeholder: "Home",
                        text: $mapperLabel,
                        field: .label,
                        isInvalid: false,
                        monospacedDigits: false
                    ) {
                        focusedMapperField = .coordinate
                    }
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("Latitude, longitude")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(TrailStyle.inkSecondary)
                    mapperField(
                        placeholder: "37.7749, -122.4194",
                        text: $mapperCoordinate,
                        field: .coordinate,
                        isInvalid: isCoordInvalid,
                        monospacedDigits: true
                    ) {
                        if let coord = parsedCoord, !trimmedLabel.isEmpty, !isSavingPlace {
                            savePlace(label: trimmedLabel, rawCoordinate: mapperCoordinate, coordinate: coord)
                        }
                    }

                    if isCoordInvalid {
                        Text("Enter latitude (-90 to 90) and longitude (-180 to 180) separated by a comma.")
                            .font(.subheadline)
                            .foregroundStyle(TrailStyle.statusError)
                            .fixedSize(horizontal: false, vertical: true)
                            .transition(
                                reduceMotion
                                    ? .opacity
                                    : .opacity.combined(with: .offset(y: -3))
                            )
                    }
                }
                .animation(TrailMotion.resolved(TrailMotion.fade, reduceMotion: reduceMotion), value: isCoordInvalid)

                if let mapperError {
                    HStack(alignment: .top, spacing: 7) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.callout)
                            .foregroundStyle(TrailStyle.statusError)
                            .padding(.top, 1)
                        Text(mapperError)
                            .font(.subheadline)
                            .foregroundStyle(TrailStyle.statusError)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(TrailStyle.statusError.opacity(0.09), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .opacity.combined(with: .offset(y: -3))
                    )
                }
            }
            .padding(16)
            .animation(TrailMotion.resolved(TrailMotion.fade, reduceMotion: reduceMotion), value: mapperError)

            TrailHairline()

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Cancel") {
                    showingSemanticMapper = false
                }
                .buttonStyle(.trailSecondary)
                .keyboardShortcut(.cancelAction)

                Button(isSavingPlace ? "Saving…" : "Save") {
                    guard let coord = parsedCoord else {
                        mapperError = "Enter a valid latitude, longitude pair."
                        return
                    }
                    savePlace(label: trimmedLabel, rawCoordinate: mapperCoordinate, coordinate: coord)
                }
                .buttonStyle(.trailProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
            }
            .controlSize(.small)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(width: 304)
        .background(TrailStyle.surface)
        .onAppear {
            focusedMapperField = trimmedLabel.isEmpty ? .label : .coordinate
        }
    }

    private func mapperField(
        placeholder: String,
        text: Binding<String>,
        field: MapperField,
        isInvalid: Bool,
        monospacedDigits: Bool,
        onSubmit: @escaping () -> Void
    ) -> some View {
        let isFocused = focusedMapperField == field
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)

        return TextField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(monospacedDigits ? .callout.monospacedDigit() : .callout)
            .foregroundStyle(TrailStyle.ink)
            .focused($focusedMapperField, equals: field)
            .onChange(of: text.wrappedValue) { _, _ in mapperError = nil }
            .onSubmit(onSubmit)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(TrailStyle.surfaceSubtle, in: shape)
            .overlay {
                shape
                    .strokeBorder(TrailStyle.accent, lineWidth: 1.5)
                    .opacity(isFocused && !isInvalid ? 1 : 0)
                    .animation(TrailMotion.resolved(TrailMotion.hover, reduceMotion: reduceMotion), value: isFocused)
                    .allowsHitTesting(false)
            }
            .overlay {
                shape
                    .strokeBorder(TrailStyle.statusError, lineWidth: 1.5)
                    .opacity(isInvalid ? 1 : 0)
                    .animation(TrailMotion.resolved(TrailMotion.fade, reduceMotion: reduceMotion), value: isInvalid)
                    .allowsHitTesting(false)
            }
    }

    private func savePlace(label: String, rawCoordinate: String, coordinate: (Double, Double)) {
        isSavingPlace = true
        mapperError = nil
        let previousStatus = model.statusMessage
        Task {
            await model.saveSemanticPlace(label: label, coordinate: rawCoordinate)
            isSavingPlace = false
            let persisted = model.semanticPlaces.contains {
                $0.label.caseInsensitiveCompare(label) == .orderedSame
                    && abs($0.latitude - coordinate.0) < 1e-6
                    && abs($0.longitude - coordinate.1) < 1e-6
            }
            let reportedNewError = model.statusIsError && model.statusMessage != previousStatus
            if persisted && !reportedNewError {
                showingSemanticMapper = false
            } else {
                mapperError = reportedNewError
                    ? (model.statusMessage ?? "Could not save mapped place.")
                    : "Could not verify saved place. Check the label and coordinates."
            }
        }
    }

    // MARK: Empty state (unboxed on canvas)

    private var placeholder: some View {
        VStack(spacing: 10) {
            EmptyStateIllustration(
                systemImage: "scope",
                tint: TrailStyle.accent.opacity(0.85),
                size: 20
            )
            VStack(spacing: 4) {
                Text("Select a sighting")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(TrailStyle.ink)
                Text("Choose a point on the map or a row in the timeline to inspect its details.")
                    .font(.callout)
                    .foregroundStyle(TrailStyle.inkSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 168)
        .padding(.horizontal, 20)
        .padding(.vertical, 28)
    }

    private static func parseCoordinate(_ string: String) -> (Double, Double)? {
        let values = string.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard values.count == 2,
              values[0].isFinite, values[1].isFinite,
              (-90...90).contains(values[0]),
              (-180...180).contains(values[1]) else {
            return nil
        }
        return (values[0], values[1])
    }
}

// MARK: - Inline Borderless Copy Button

private struct InlineCopyButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let label: String
    let isCopied: Bool
    let rowHovered: Bool
    let onCopy: () -> Void
    @State private var buttonHovered = false

    private var iconOpacity: Double {
        if isCopied || buttonHovered || rowHovered { return 1 }
        return 0.28
    }

    private var iconColor: Color {
        if isCopied { return TrailStyle.statusSuccess }
        if buttonHovered { return TrailStyle.accent }
        return TrailStyle.inkMuted
    }

    var body: some View {
        Button(action: onCopy) {
            let symbol = Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                .font(.caption.weight(.semibold))
                .foregroundStyle(iconColor)

            Group {
                if reduceMotion {
                    symbol.contentTransition(.identity)
                } else {
                    symbol.contentTransition(.symbolEffect(.replace))
                }
            }
            .frame(width: 24, height: 24)
            .background(
                isCopied
                    ? TrailStyle.statusSuccess.opacity(0.12)
                    : (buttonHovered ? TrailStyle.ink.opacity(0.06) : Color.clear),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .opacity(iconOpacity)
        .onHover { hovering in
            withAnimation(TrailMotion.resolved(TrailMotion.hover, reduceMotion: reduceMotion)) {
                buttonHovered = hovering
            }
        }
        .animation(TrailMotion.resolved(TrailMotion.fade, reduceMotion: reduceMotion), value: isCopied)
        .help(isCopied ? "Copied" : "Copy \(label.lowercased())")
        .accessibilityLabel(isCopied ? "\(label) copied" : "Copy \(label.lowercased())")
    }
}
