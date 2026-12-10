import SwiftUI
import TagTrailCore

struct SightingInspectorView: View {
    @Environment(AppModel.self) private var model
    @State private var copiedCoords = false
    @State private var showingSemanticMapper = false
    @State private var mapperLabel = ""
    @State private var mapperCoordinate = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let sighting = model.selectedSighting {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(model.selectedAddress ?? sighting.semanticLabel ?? TrailFormatters.coordinate(sighting))
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    if model.isShowingOutOfWindowEmptyState {
                        badge("Outside filter", color: .orange)
                    } else if sighting.id == model.latestObservation?.id {
                        badge("Latest", color: TrailStyle.teal)
                    } else {
                        badge("Historical", color: .secondary)
                    }
                }

                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
                    if let lat = sighting.latitude, let lon = sighting.longitude {
                        GridRow {
                            Text("Coordinates")
                                .foregroundStyle(.secondary)
                            HStack(spacing: 6) {
                                Text(TrailFormatters.coordinate(latitude: lat, longitude: lon))
                                    .monospacedDigit()
                                    .lineLimit(1)
                                Button {
                                    TrailFormatters.copyToPasteboard(TrailFormatters.decimalCoordinate(latitude: lat, longitude: lon))
                                    copiedCoords = true
                                    Task {
                                        try? await Task.sleep(for: .seconds(1.5))
                                        copiedCoords = false
                                    }
                                } label: {
                                    Image(systemName: copiedCoords ? "checkmark" : "doc.on.doc")
                                        .font(.caption2)
                                }
                                .buttonStyle(.plain)
                                .help("Copy decimal coordinates")
                            }
                        }
                    }

                    GridRow {
                        Text(sighting.providerTimestampMS == nil ? "Recorded" : "Reported")
                            .foregroundStyle(.secondary)
                        Text(TrailFormatters.absoluteDate(sighting.effectiveTimeMS))
                    }

                    GridRow {
                        Text("Provenance")
                            .foregroundStyle(.secondary)
                        Text("\(sighting.timestampProvenance) · \(sighting.source)")
                            .lineLimit(1)
                    }

                    if let accuracy = sighting.accuracy {
                        GridRow {
                            Text("Accuracy")
                                .foregroundStyle(.secondary)
                            Text("±\(Int(accuracy.rounded())) meters")
                                .monospacedDigit()
                        }
                    }

                    if let altitude = sighting.altitude {
                        GridRow {
                            Text("Altitude")
                                .foregroundStyle(.secondary)
                            Text("\(Int(altitude.rounded())) m")
                                .monospacedDigit()
                        }
                    }
                }
                .font(.caption)

                HStack(spacing: 8) {
                    if model.canFocusSelectedSighting {
                        Button {
                            model.focusSelectedSighting()
                        } label: {
                            Label("Focus Map", systemImage: "scope")
                        }
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                    }

                    if sighting.kind == .semantic, let label = sighting.semanticLabel {
                        Button {
                            mapperLabel = label
                            if let existing = model.semanticPlaces.first(where: { $0.label == label }) {
                                mapperCoordinate = TrailFormatters.decimalCoordinate(latitude: existing.latitude, longitude: existing.longitude)
                            } else {
                                mapperCoordinate = ""
                            }
                            showingSemanticMapper = true
                        } label: {
                            Label("Map Place…", systemImage: "mappin.and.ellipse")
                        }
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                        .popover(isPresented: $showingSemanticMapper, arrowEdge: .top) {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Map Semantic Label")
                                    .font(.headline)
                                Text("Assign approximate coordinates to “\(mapperLabel)” without modifying raw reports.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                TextField("Label", text: $mapperLabel)
                                    .textFieldStyle(.roundedBorder)
                                TextField("Latitude, longitude", text: $mapperCoordinate, prompt: Text("37.7749, -122.4194"))
                                    .textFieldStyle(.roundedBorder)
                                HStack {
                                    Spacer()
                                    Button("Cancel") { showingSemanticMapper = false }
                                    Button("Save") {
                                        Task {
                                            await model.saveSemanticPlace(label: mapperLabel, coordinate: mapperCoordinate)
                                            if !model.statusIsError {
                                                showingSemanticMapper = false
                                            }
                                        }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .tint(TrailStyle.indigo)
                                }
                            }
                            .padding(16)
                            .frame(width: 280)
                        }
                    }
                }
            } else {
                Text("Select a sighting to inspect coordinates, provenance, and accuracy.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
    }
}
