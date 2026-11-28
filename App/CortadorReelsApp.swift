import SwiftUI
import os
import AppKit
import CortadorReelsCore
import CortadorReelsViewModels

@main
struct CortadorReelsApp: App {
    @StateObject private var viewModel = AppBootstrap.makeViewModel()

    var body: some Scene {
        WindowGroup("Reels Cut") {
            ContentView(viewModel: viewModel)
                .frame(minWidth: 420, minHeight: 440)
                .background(WindowResizeEnabler())
        }
        .defaultSize(width: 1024, height: 780)
        .windowResizability(.contentMinSize)
    }
}

private struct WindowResizeEnabler: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        WindowResizeView()
    }

    func updateNSView(_ view: NSView, context: Context) {
        enableResizing(for: view.window)
    }

    private func enableResizing(for window: NSWindow?) {
        guard let window else { return }
        window.styleMask.insert(.resizable)
        window.minSize = NSSize(width: 420, height: 440)
    }

    private final class WindowResizeView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.styleMask.insert(.resizable)
            window.minSize = NSSize(width: 420, height: 440)
        }
    }
}

/// Monta as dependências reais e trata os parciais órfãos na abertura (6.4).
enum AppBootstrap {
    private static let logger = Logger(subsystem: "local.cortadorreels", category: "Bootstrap")

    @MainActor
    static func makeViewModel() -> ExportViewModel {
        let preferences = Preferences()
        let bookmarks = SecurityScopedBookmarkCoding()
        let volumes = SystemVolumeInspector()
        let registry = PartialRegistry(preferences: preferences, bookmarks: bookmarks, volumes: volumes)
        do {
            let report = try registry.processOnLaunch()
            logger.info("Limpeza de parciais: apagados \(report.apagados, privacy: .public), mantidos \(report.mantidos, privacy: .public), descartados \(report.descartados, privacy: .public)")
        } catch {
            logger.error("Falha na limpeza de parciais (código \((error as NSError).code, privacy: .public))")
        }

        let queue = ExportQueue(exporter: ClipExporter(),
                                registry: registry,
                                renamer: DarwinExclusiveRenamer(),
                                volumes: volumes)
        let destination = DestinationAccess(preferences: preferences, bookmarks: bookmarks)
        return ExportViewModel(queue: queue,
                               destination: destination,
                               preferences: preferences,
                               folderPicker: OpenPanelFolderPicker(),
                               filePicker: OpenPanelVideoPicker(),
                               finder: WorkspaceFinderOpener())
    }
}
