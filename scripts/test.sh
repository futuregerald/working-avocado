#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
JATELO_DIR="${JATELO_DIR:-$ROOT_DIR/../jatelo}"
JATELO_DIR="$(cd "$JATELO_DIR" && pwd)"

CROSS_OS=0
RUN_BENCH=0
for arg in "$@"; do
  case "$arg" in
    --cross-os)
      CROSS_OS=1
      ;;
    --bench)
      RUN_BENCH=1
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 2
      ;;
  esac
done

SQLITE_LIB="$JATELO_DIR/build/sqlite/libjatelo_sqlite.a"
if [[ ! -f "$SQLITE_LIB" ]]; then
  echo "Building libjatelo_sqlite.a..."
  "$JATELO_DIR/third_party/sqlite/build_sqlite.sh"
fi

UNAME_S="$(uname -s)"
if [[ "$UNAME_S" == "Darwin" ]]; then
  BREW_PREFIX="$(brew --prefix)"
  EXTRA_LINK="-L${BREW_PREFIX}/lib -Wl,-rpath,${BREW_PREFIX}/lib -L${JATELO_DIR}/build/sqlite"
else
  EXTRA_LINK="-L${JATELO_DIR}/build/sqlite -lm -lpthread -ldl"
fi

cd "$ROOT_DIR"

if [[ "$RUN_BENCH" -eq 1 ]]; then
  echo "==> Running SQLite 500-role benchmark (-o:speed)"
  odin test src/store -collection:jatelo="$JATELO_DIR" -define:JATELO_DB=true -extra-linker-flags:"$EXTRA_LINK" -o:speed -define:ODIN_TEST_NAMES=test_bench_sqlite_500_roles_query_and_fts
  echo "==> Running headless workbench frame benchmark (-o:speed)"
  odin test src/ui -collection:jatelo="$JATELO_DIR" -define:JATELO_DB=true -extra-linker-flags:"$EXTRA_LINK" -o:speed -define:ODIN_TEST_NAMES=test_bench_workbench_headless_frame
  echo "==> Running 60-frame native GPU profile"
  rm -f /tmp/wa-bench.db /tmp/wa-bench.db-wal /tmp/wa-bench.db-shm
  JATELO_BENCH_FRAMES=60 JATELO_WIDTH=1440 JATELO_HEIGHT=900 ./build/working-avocado --demo --db=/tmp/wa-bench.db --profile --profile-budget-ms=16.67
  exit 0
fi

echo "==> Checking OS purity in src/model, src/store, src/ui"
PURE_DIRS=()
for d in src/model src/store src/ui; do
  if [[ -d "$d" ]]; then
    PURE_DIRS+=("$d")
  fi
done
if [[ ${#PURE_DIRS[@]} -gt 0 ]]; then
  if grep -rnE 'ODIN_OS|#\+build' "${PURE_DIRS[@]}" >/dev/null 2>&1; then
    echo "ERROR: OS-specific conditional found outside src/sys:" >&2
    grep -rnE 'ODIN_OS|#\+build' "${PURE_DIRS[@]}" >&2
    exit 1
  fi
fi

if [[ -d src/model ]]; then
  echo "==> Testing src/model"
  odin test src/model -collection:jatelo="$JATELO_DIR"
fi
if [[ -d src/sys ]]; then
  echo "==> Testing src/sys"
  odin test src/sys -collection:jatelo="$JATELO_DIR" -extra-linker-flags:"$EXTRA_LINK"
fi
if [[ -d src/store ]]; then
  echo "==> Testing src/store"
  odin test src/store -collection:jatelo="$JATELO_DIR" -define:JATELO_DB=true -extra-linker-flags:"$EXTRA_LINK"
fi
if [[ -d src/ui ]]; then
  echo "==> Testing src/ui"
  odin test src/ui -collection:jatelo="$JATELO_DIR" -define:JATELO_DB=true -extra-linker-flags:"$EXTRA_LINK"
fi
if [[ -d src ]]; then
  echo "==> Testing src"
  odin test src -collection:jatelo="$JATELO_DIR" -define:JATELO_DB=true -extra-linker-flags:"$EXTRA_LINK"
fi

if [[ "$CROSS_OS" -eq 1 ]]; then
  TARGETS=(darwin_arm64 darwin_amd64 linux_amd64 windows_amd64)
  for pkg in src/model src/sys src/store src/ui; do
    if [[ -d "$pkg" ]]; then
      echo "==> Checking $pkg (host + 4 targets)"
      odin check "$pkg" -no-entry-point -collection:jatelo="$JATELO_DIR" -define:JATELO_DB=true
      for tgt in "${TARGETS[@]}"; do
        odin check "$pkg" -target:"$tgt" -no-entry-point -collection:jatelo="$JATELO_DIR" -define:JATELO_DB=true
      done
    fi
  done
  if [[ -f src/main.odin ]]; then
    echo "==> Checking src (4 targets)"
    for tgt in "${TARGETS[@]}"; do
      odin check src -target:"$tgt" -collection:jatelo="$JATELO_DIR" -define:JATELO_DB=true
    done
  fi
fi

echo "All checks passed."
