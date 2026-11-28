#!/usr/bin/env bash
# Roda os testes do pacote CortadorReelsCore em etapas:
#   1. rápidos (sem mídia): PureLogicTests e RobustnessTests
#   2. mídia (fixtures sintéticos em $TMPDIR): todos os demais
#   3. desempenho (seção 9) e estresse de memória (critério 28): opcionais
#
# Uso:  bash scripts/test-all.sh [--fast] [--perf] [--stress]
#   --fast    só a etapa 1
#   --perf    inclui o teste de desempenho (CORTADOR_PERF=1, release)
#   --stress  inclui o teste de estresse de memória (CORTADOR_STRESS=1, release)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PACKAGE_DIR="$ROOT/CortadorReelsCore"

FAST_ONLY=0
RUN_PERF=0
RUN_STRESS=0

usage() {
  echo "Uso: bash scripts/test-all.sh [--fast] [--perf] [--stress]"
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
    --fast) FAST_ONLY=1 ;;
    --perf) RUN_PERF=1 ;;
    --stress) RUN_STRESS=1 ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; fail "opção desconhecida: $arg" ;;
  esac
done

[[ "$(uname -s)" == "Darwin" ]] || fail "os testes usam AVFoundation e só rodam no macOS."
command -v swift >/dev/null 2>&1 \
  || fail "swift não encontrado. Instale o Xcode 15 ou superior e rode: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
[[ -f "$PACKAGE_DIR/Package.swift" ]] || fail "pacote não encontrado em CortadorReelsCore/"

cd "$PACKAGE_DIR"

FAST_FILTER='PureLogicTests|RobustnessTests'
OPTIONAL_TESTS='PerformanceTests|StressTests'

step "1/3 Testes rápidos (sem mídia)"
swift test --filter "$FAST_FILTER"

if (( FAST_ONLY )); then
  step "Pronto (só testes rápidos)"
  exit 0
fi

step "2/3 Testes com mídia sintética (podem levar alguns minutos)"
swift test --skip "$FAST_FILTER|$OPTIONAL_TESTS"

if (( RUN_PERF )); then
  step "3/3 Desempenho (seção 9)"
  CORTADOR_PERF=1 swift test -c release --filter PerformanceTests
fi

if (( RUN_STRESS )); then
  step "3/3 Estresse de memória (critério 28)"
  CORTADOR_STRESS=1 swift test -c release --filter StressTests
fi

if (( ! RUN_PERF && ! RUN_STRESS )); then
  step "3/3 Desempenho e estresse pulados (use --perf e/ou --stress)"
fi

step "Pronto"
