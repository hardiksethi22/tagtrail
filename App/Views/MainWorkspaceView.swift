import SwiftUI

struct MainWorkspaceView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    @Binding var importingCredentials: Bool
    @Binding var showingBrowserSetup: Bool
    @State private var showTimelineInspector = true
    @FocusState private var searchFocused: Bool

    var body: some View {
        NavigationSplitView {
            SidebarView(
                importingCredentials: $importingCredentials,
                showingBrowserSetup: $showingBrowserSetup
            )
            .navigationSplitViewColumnWidth(min: 230, ideal: 260, max: 320)
        } detail: {
            MapCanvasView()
                .frame(minWidth: 440, maxWidth: .infinity, minHeight: 420, maxHeight: .infinity)
        }
        .inspector(isPresented: $showTimelineInspector) {
            VStack(spacing: 0) {
                SightingTimelineView(searchFocused: $searchFocused)
                Divider()
                SightingInspectorView()
            }
            .inspectorColumnWidth(min: 310, ideal: 350, max: 430)
        }
        .navigationTitle(model.selectedDevice?.name ?? "TagTrail")
        .navigationSubtitle(model.filteredCountLabel)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button(action: model.startPollNow) {
                    Label(
                        model.cooldownRemainingSeconds > 0 ? "Wait \(model.cooldownRemainingSeconds)s" : "Poll Now",
                        systemImage: model.isBusy ? "arrow.triangle.2.circlepath" : "arrow.clockwise"
                    )
                }
                .disabled(!model.canExportOrPoll || model.isBusy || model.cooldownRemainingSeconds > 0)
                .help("Poll selected tracker now (⌘R)")

                Button(action: model.exportCSV) {
                    Label("Export CSV", systemImage: "square.and.arrow.up")
                }
                .disabled(!model.canExportOrPoll)
                .help("Export raw observations as CSV (⌘E)")

                Button {
                    openSettings()
                } label: {
                    Label("Settings", systemImage: "gearshape")
                }
                .help("Open TagTrail Settings (⌘,)")

                Button {
                    showTimelineInspector.toggle()
                } label: {
                    Label("Toggle Timeline", systemImage: "sidebar.right")
                }
                .help("Show or hide the sightings timeline")
            }
        }
        .background {
            Button("") { searchFocused = true }
                .keyboardShortcut("f", modifiers: .command)
                .hidden()
        }
    }
}
