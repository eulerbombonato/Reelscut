# Atalhos do Cortador Reels (fatia 1.1). Requer macOS com Xcode 15+ e XcodeGen.
# Os scripts são chamados com `bash` para não depender do bit de execução.

PROJECT := CortadorReels.xcodeproj
SCHEME := CortadorReels
PACKAGE_DIR := CortadorReelsCore

.PHONY: help project build test test-fast app dmg clean

help:
	@echo "Alvos: build, test, test-fast, app, dmg, clean"
	@echo "  build      gera o projeto (xcodegen) e compila o app em Debug (./build)"
	@echo "  test       testes rápidos e com mídia (scripts/test-all.sh)"
	@echo "  test-fast  só os testes rápidos, sem mídia"
	@echo "  app        dist/CortadorReels.app em Release, assinado ad hoc"
	@echo "  dmg        app + dist/CortadorReels.dmg"
	@echo "  clean      apaga build/, dist/, o .xcodeproj gerado e o .build do pacote"

project:
	@command -v xcodegen >/dev/null 2>&1 || { echo "XcodeGen não encontrado. Instale com: brew install xcodegen" >&2; exit 1; }
	xcodegen generate --spec project.yml

build: project
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) -configuration Debug -derivedDataPath build build

test:
	bash scripts/test-all.sh

test-fast:
	bash scripts/test-all.sh --fast

app:
	bash scripts/build-app.sh

dmg:
	bash scripts/build-app.sh --dmg

clean:
	rm -rf build dist $(PROJECT) $(PACKAGE_DIR)/.build
