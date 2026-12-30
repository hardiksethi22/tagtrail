import SwiftUI

struct MainWorkspaceView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var showingGoogleSignIn: Bool
    @Binding var importingCredentials: Bool
    @Binding var showingBrowserSetup: Bool
    @FocusState private var searchFocused: Bool
    @State private var pendingSearchFocus = false
    @State private var searchFocusTask: Task<Void, Never>?

    var body: some View {
        NavigationSplitView {
            SidebarView(
                showingGoogleSignIn: $showingGoogleSignIn,
                importingCredentials: $importingCredentials,
                showingBrowserSetup: $showingBrowserSetup
            )
            .navigationSplitViewColumnWidth(min: 224, ideal: 256, max: 310)
        } detail: {
            MapCanvasView()
                .frame(minWidth: 360, maxWidth: .infinity, minHeight: 360, maxHeight: .infinity)
        }
        .inspector(isPresented: Bindable(model).isInspectorPresented) {
            VSplitView {
                SightingTimelineView(searchFocused: $searchFocused)
                    .frame(minHeight: 220, idealHeight: 380, maxHeight: .infinity)
                SightingInspectorView()
                    .frame(minHeight: 190, idealHeight: 260, maxHeight: 420)
            }
            .background(TrailStyle.canvas)
            .inspectorColumnWidth(min: 288, ideal: 328, max: 400)
        }
        .navigationTitle(model.selectedDevice?.name ?? "TagTrail")
        .navigationSubtitle(subtitleText)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    toggleInspectorWithMotion()
                } label: {
                    Label(
                        model.isInspectorPresented ? "Hide History" : "Show History",
                        systemImage: "sidebar.right"
                    )
                }
                .help("Show or hide the sightings history drawer (⌘⇧H)")

                Menu {
                    Button {
                        model.exportCSV()
                    } label: {
                        Label("Export CSV…", systemImage: "square.and.arrow.up")
                    }
                    .disabled(!model.canExportOrPoll)

                    Divider()

                    Button {
                        openSettings()
                    } label: {
                        Label("Settings…", systemImage: "gearshape")
                    }
                } label: {
                    Label("More Actions", systemImage: "ellipsis.circle")
                        .labelStyle(.iconOnly)
                }
                .menuIndicator(.hidden)
                .help("Export and settings")
                .accessibilityLabel("More Actions")
            }
        }
        .onChange(of: model.searchFocusToken) { _, _ in
            if model.isInspectorPresented {
                searchFocused = true
            } else {
                pendingSearchFocus = true
                toggleInspectorWithMotion()
            }
        }
        .onChange(of: model.isInspectorPresented) { _, presented in
            if presented && pendingSearchFocus {
                scheduleInspectorSearchFocus()
            } else if !presented {
                searchFocusTask?.cancel()
                searchFocusTask = nil
                pendingSearchFocus = false
            }
        }
        .onDisappear {
            searchFocusTask?.cancel()
            searchFocusTask = nil
        }
    }

    private var subtitleText: String {
        if model.isDemoMode {
            return "Demo Mode · \(model.filteredCountLabel)"
        }
        return model.filteredCountLabel
    }

    private func scheduleInspectorSearchFocus() {
        searchFocusTask?.cancel()
        searchFocusTask = Task { @MainActor in
            if !reduceMotion {
                try? await Task.sleep(for: .milliseconds(160))
            } else {
                await Task.yield()
            }
            guard !Task.isCancelled, model.isInspectorPresented, pendingSearchFocus else { return }
            pendingSearchFocus = false
            searchFocused = true
            searchFocusTask = nil
        }
    }

    private func toggleInspectorWithMotion() {
        if reduceMotion {
            model.toggleInspector()
        } else {
            withAnimation(TrailMotion.surface) {
                model.toggleInspector()
            }
        }
    }
}
