import AppKit
import UniformTypeIdentifiers
import CortadorReelsCore
import CortadorReelsViewModels

// Todo o AppKit do projeto fica aqui, fora do Core e dos ViewModels.

/// NSOpenPanel de seleção de PASTA, já apontando para a pasta indicada.
@MainActor
final class OpenPanelFolderPicker: FolderPicking {
    func pickFolder(startingAt: URL?) async -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = startingAt
        panel.prompt = "Usar esta pasta"
        panel.message = "Escolha a pasta onde os clipes serão salvos."
        return panel.runModal() == .OK ? panel.url : nil
    }
}

/// NSOpenPanel do vídeo de entrada (MP4/MOV).
@MainActor
final class OpenPanelVideoPicker: VideoFilePicking {
    func pickVideo() async -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.mpeg4Movie, .quickTimeMovie]
        panel.prompt = "Escolher"
        panel.message = "Escolha um vídeo MP4 ou MOV."
        return panel.runModal() == .OK ? panel.url : nil
    }
}

/// Abre a pasta de destino no Finder.
@MainActor
final class WorkspaceFinderOpener: FinderOpening {
    func revealFolder(_ url: URL) {
        NSWorkspace.shared.open(url)
    }
}
