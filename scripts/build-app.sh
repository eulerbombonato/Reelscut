#!/usr/bin/env bash
# Gera o executável local do Reels Cut:
#   dist/Reels Cut.app  — Release, assinado ad hoc com os entitlements de 6.5
#   dist/Reels Cut.dmg  — opcional, com --dmg
#
# Uso:  bash scripts/build-app.sh [--dmg]
#
# Nenhuma credencial, time ou certificado é usado: a assinatura é ad hoc ("-").
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT_NAME="CortadorReels"
APP_NAME="Reels Cut"
PROJECT="$ROOT/$PROJECT_NAME.xcodeproj"
DERIVED="$ROOT/build"
DIST="$ROOT/dist"
APP_OUT="$DIST/$APP_NAME.app"
DMG_OUT="$DIST/$APP_NAME.dmg"
ENTITLEMENTS="$ROOT/App/$PROJECT_NAME.entitlements"
EXPECTED_ENTITLEMENTS=(
  "com.apple.security.app-sandbox"
  "com.apple.security.files.user-selected.read-write"
  "com.apple.security.files.bookmarks.app-scope"
)

MAKE_DMG=0

usage() {
  echo "Uso: bash scripts/build-app.sh [--dmg]"
  echo "  --dmg   também gera dist/$APP_NAME.dmg"
}

fail() {
  echo "erro: $*" >&2
  exit 1
}

step() {
  echo ""
  echo "==> $*"
}

for arg in "$@"; do
  case "$arg" in
    --dmg) MAKE_DMG=1 ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; fail "opção desconhecida: $arg" ;;
  esac
done

# 1. Ferramentas ---------------------------------------------------------------
step "Verificando ferramentas"
[[ "$(uname -s)" == "Darwin" ]] || fail "este script só roda no macOS."

command -v xcodebuild >/dev/null 2>&1 \
  || fail "Xcode não encontrado. Instale o Xcode 15 ou superior e rode: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"

# Sem "| head": com pipefail, um SIGPIPE no xcodebuild viraria falha falsa.
if ! XCODE_VERSION_OUTPUT="$(xcodebuild -version 2>/dev/null)"; then
  fail "xcodebuild não funciona (talvez só as Command Line Tools estejam ativas). Instale o Xcode 15+ e rode: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
fi
XCODE_VERSION_LINE="${XCODE_VERSION_OUTPUT%%$'\n'*}"
XCODE_MAJOR="$(echo "$XCODE_VERSION_LINE" | sed -E 's/^Xcode ([0-9]+).*/\1/')"
if ! [[ "$XCODE_MAJOR" =~ ^[0-9]+$ ]] || (( XCODE_MAJOR < 15 )); then
  fail "é preciso o Xcode 15 ou superior (encontrado: ${XCODE_VERSION_LINE:-desconhecido})."
fi
echo "Xcode: $XCODE_VERSION_LINE"

command -v xcodegen >/dev/null 2>&1 \
  || fail "XcodeGen não encontrado. Instale com: brew install xcodegen"
echo "XcodeGen: $(xcodegen --version 2>/dev/null || echo 'versão desconhecida')"

command -v codesign >/dev/null 2>&1 || fail "codesign não encontrado (vem com o Xcode)."
[[ -f "$ENTITLEMENTS" ]] || fail "arquivo de entitlements ausente: App/$PROJECT_NAME.entitlements"
if (( MAKE_DMG )); then
  command -v hdiutil >/dev/null 2>&1 || fail "hdiutil não encontrado (vem com o macOS)."
fi

# 2. Projeto Xcode -------------------------------------------------------------
step "Gerando o projeto Xcode (xcodegen generate)"
cd "$ROOT"
xcodegen generate --spec "$ROOT/project.yml"
[[ -d "$PROJECT" ]] || fail "xcodegen não gerou $PROJECT_NAME.xcodeproj"

# 3. Build Release -------------------------------------------------------------
step "Compilando em Release (derivedData em ./build)"
xcodebuild \
  -project "$PROJECT" \
  -scheme "$PROJECT_NAME" \
  -configuration Release \
  -derivedDataPath "$DERIVED" \
  -destination "generic/platform=macOS" \
  build

BUILT_APP="$DERIVED/Build/Products/Release/$APP_NAME.app"
[[ -d "$BUILT_APP" ]] || fail "app não encontrado em build/Build/Products/Release/$APP_NAME.app"

# 4. Cópia para ./dist ---------------------------------------------------------
step "Copiando para ./dist"
mkdir -p "$DIST"
rm -rf "$APP_OUT"
ditto "$BUILT_APP" "$APP_OUT"

# 5. Assinatura ad hoc ---------------------------------------------------------
step "Assinando ad hoc com os entitlements do app"
codesign --force --deep -s - --entitlements "$ENTITLEMENTS" "$APP_OUT"

step "Verificando a assinatura (codesign --verify --deep --strict)"
codesign --verify --deep --strict --verbose=2 "$APP_OUT"

step "Conferindo os entitlements assinados (exatamente 3 chaves)"
ENT_TMP="$(mktemp -t cortadorreels-entitlements)"
STAGING=""
cleanup() {
  rm -f "$ENT_TMP"
  if [[ -n "$STAGING" ]]; then rm -rf "$STAGING"; fi
}
trap cleanup EXIT

codesign -d --entitlements - --xml "$APP_OUT" > "$ENT_TMP" 2>/dev/null \
  || fail "não foi possível ler os entitlements assinados."
for key in "${EXPECTED_ENTITLEMENTS[@]}"; do
  value="$(/usr/libexec/PlistBuddy -c "Print :$key" "$ENT_TMP" 2>/dev/null || true)"
  [[ "$value" == "true" ]] || fail "entitlement ausente ou diferente de true: $key"
done
KEY_COUNT="$(/usr/libexec/PlistBuddy -c "Print" "$ENT_TMP" | grep -c " = " || true)"
[[ "$KEY_COUNT" == "${#EXPECTED_ENTITLEMENTS[@]}" ]] \
  || fail "esperava ${#EXPECTED_ENTITLEMENTS[@]} entitlements, encontrei $KEY_COUNT (nenhum de rede é permitido)."
echo "Entitlements OK: ${EXPECTED_ENTITLEMENTS[*]}"

# 6. DMG opcional --------------------------------------------------------------
if (( MAKE_DMG )); then
  step "Gerando dist/$APP_NAME.dmg"
  STAGING="$(mktemp -d -t cortadorreels-dmg)"
  ditto "$APP_OUT" "$STAGING/$APP_NAME.app"
  ln -s /Applications "$STAGING/Applications"
  rm -f "$DMG_OUT"
  hdiutil create -volname "$APP_NAME" -srcfolder "$STAGING" -ov -format UDZO "$DMG_OUT"
  hdiutil verify "$DMG_OUT"
  echo "DMG: dist/$APP_NAME.dmg"
fi

step "Pronto"
echo "App: dist/$APP_NAME.app"
echo "Abra com: open \"dist/$APP_NAME.app\""
