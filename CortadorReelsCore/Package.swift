// swift-tools-version:5.9
import PackageDescription

// Pacote local numa SUBPASTA do projeto (fatia 1.1): o project.yml o
// referencia com `path: CortadorReelsCore`, sem misturar Package.swift e
// .xcodeproj na mesma pasta.
//
// - CortadorReelsCore: tudo de Core/ (sem AppKit, sem SwiftUI).
// - CortadorReelsViewModels: ExportViewModel (sem AppKit), para que os
//   testes XCTest exercitem o view model diretamente (critério 15, N2).
// App/ e Views/ continuam fora do pacote, no alvo do app (project.yml).
let package = Package(
    name: "CortadorReelsCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CortadorReelsCore", targets: ["CortadorReelsCore"]),
        .library(name: "CortadorReelsViewModels", targets: ["CortadorReelsViewModels"])
    ],
    targets: [
        .target(
            name: "CortadorReelsCore",
            path: "Core",
            linkerSettings: [
                .linkedFramework("Speech"),
                .linkedFramework("CoreText")
            ]
        ),
        .target(
            name: "CortadorReelsViewModels",
            dependencies: ["CortadorReelsCore"],
            path: "ViewModels"
        ),
        .testTarget(
            name: "CortadorReelsCoreTests",
            dependencies: ["CortadorReelsCore", "CortadorReelsViewModels"],
            path: "CortadorReelsTests"
        )
    ]
)
