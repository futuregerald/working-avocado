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
  echo "==> Running AEAD 1,000-record encrypt+decrypt benchmark (-o:speed)"
  odin test src/sec -collection:jatelo="$JATELO_DIR" -o:speed -define:ODIN_TEST_NAMES=test_bench_aead_1000_records
  echo "==> Running ACP 1,000-message JSON-RPC benchmark (-o:speed)"
  odin test src/ai -collection:jatelo="$JATELO_DIR" -o:speed -define:ODIN_TEST_NAMES=test_bench_acp_1000_messages
  echo "==> Running Hunt 200-posting extract+score, 500-role taste rescore, 500-role trends & 10k schedule benchmarks (-o:speed)"
  odin test src/hunt -collection:jatelo="$JATELO_DIR" -o:speed -define:ODIN_TEST_NAMES=test_bench_hunt_200_postings_extract_and_score,test_bench_taste_rescore_500_roles,test_bench_market_trends_500_roles,test_bench_schedule_next_run_10000
  echo "==> Running Voice 10s WAV+RMS benchmark (-o:speed)"
  odin test src/voice -collection:jatelo="$JATELO_DIR" -extra-linker-flags:"$EXTRA_LINK" -o:speed -define:ODIN_TEST_NAMES=test_bench_voice_wav_and_rms_10s
  echo "==> Running Sync 500-role CSV & WABAK encrypted backup benchmarks (-o:speed)"
  odin test src/sync -collection:jatelo="$JATELO_DIR" -extra-linker-flags:"$EXTRA_LINK" -o:speed -define:ODIN_TEST_NAMES=test_bench_csv_500_roles_roundtrip,test_bench_wabak_500_roles_roundtrip
  echo "==> Running SQLite 500-role benchmark (-o:speed)"
  odin test src/store -collection:jatelo="$JATELO_DIR" -define:JATELO_DB=true -extra-linker-flags:"$EXTRA_LINK" -o:speed -define:ODIN_TEST_NAMES=test_bench_sqlite_500_roles_query_and_fts
  echo "==> Running headless workbench frame & 500 AI mutations benchmarks (-o:speed)"
  odin test src/ui -collection:jatelo="$JATELO_DIR" -define:JATELO_DB=true -extra-linker-flags:"$EXTRA_LINK" -o:speed -define:ODIN_TEST_NAMES=test_bench_workbench_headless_frame,test_bench_ai_tool_dispatch_500_mutations
  echo "==> Running 60-frame native GPU profile"
  rm -f /tmp/wa-bench.db /tmp/wa-bench.db-wal /tmp/wa-bench.db-shm
  JATELO_BENCH_FRAMES=60 JATELO_WIDTH=1440 JATELO_HEIGHT=900 ./build/working-avocado --demo --db=/tmp/wa-bench.db --profile --profile-budget-ms=16.67
  rm -f /tmp/wa-bench.db /tmp/wa-bench.db-wal /tmp/wa-bench.db-shm
  exit 0
fi

echo "==> Checking OS purity in src/model, src/store, src/hunt, src/sync, src/voice, src/ui"
PURE_DIRS=()
for d in src/model src/store src/hunt src/sync src/voice src/ui; do
  if [[ -d "$d" ]]; then
    PURE_DIRS+=("$d")
  fi
done
if [[ ${#PURE_DIRS[@]} -gt 0 ]]; then
  if grep -rnE 'ODIN_OS|#\+build|core:sys/' "${PURE_DIRS[@]}" >/dev/null 2>&1; then
    echo "ERROR: OS-specific conditional or import found in OS-pure package:" >&2
    grep -rnE 'ODIN_OS|#\+build|core:sys/' "${PURE_DIRS[@]}" >&2
    exit 1
  fi
fi

echo "==> Checking zero code comments in src/**/*.odin"
python3 - <<'PY'
import pathlib, sys

violations = []
for p in sorted(pathlib.Path("src").rglob("*.odin")):
    text = p.read_text(encoding="utf-8")
    i, n, line = 0, len(text), 1
    in_dq = in_bt = in_sq = False
    while i < n:
        ch = text[i]
        if ch == "\n":
            line += 1
            in_dq = in_sq = False
            i += 1
            continue
        if in_bt:
            if ch == "`":
                in_bt = False
            i += 1
            continue
        if in_dq:
            if ch == "\\" and i + 1 < n:
                i += 2
                continue
            if ch == '"':
                in_dq = False
            i += 1
            continue
        if in_sq:
            if ch == "\\" and i + 1 < n:
                i += 2
                continue
            if ch == "'":
                in_sq = False
            i += 1
            continue
        if ch == "`":
            in_bt = True
            i += 1
            continue
        if ch == '"':
            in_dq = True
            i += 1
            continue
        if ch == "'":
            in_sq = True
            i += 1
            continue
        if ch == "/" and i + 1 < n and text[i + 1] in ("/", "*"):
            violations.append(f"{p}:{line}")
            break
        i += 1

if violations:
    print("ERROR: Code comments found in .odin files:", file=sys.stderr)
    for v in violations:
        print(f"  {v}", file=sys.stderr)
    sys.exit(1)
PY

if [[ -d src/model ]]; then
  echo "==> Testing src/model"
  odin test src/model -collection:jatelo="$JATELO_DIR"
fi
if [[ -d src/sys ]]; then
  echo "==> Testing src/sys"
  odin test src/sys -collection:jatelo="$JATELO_DIR" -extra-linker-flags:"$EXTRA_LINK"
fi
if [[ -d src/sec ]]; then
  echo "==> Testing src/sec"
  odin test src/sec -collection:jatelo="$JATELO_DIR"
fi
if [[ -d src/ai ]]; then
  mkdir -p "$ROOT_DIR/build"
  echo "==> Building src/ai/mock_acp"
  odin build src/ai/mock_acp -collection:jatelo="$JATELO_DIR" -out:build/mock-acp
  echo "==> Testing src/ai"
  WA_MOCK_ACP_BIN="$ROOT_DIR/build/mock-acp" odin test src/ai -collection:jatelo="$JATELO_DIR"
fi
if [[ -d src/hunt ]]; then
  echo "==> Testing src/hunt"
  odin test src/hunt -collection:jatelo="$JATELO_DIR"
fi
if [[ -d src/sync ]]; then
  echo "==> Testing src/sync"
  odin test src/sync -collection:jatelo="$JATELO_DIR" -extra-linker-flags:"$EXTRA_LINK"
fi
if [[ -d src/voice ]]; then
  echo "==> Testing src/voice"
  odin test src/voice -collection:jatelo="$JATELO_DIR" -extra-linker-flags:"$EXTRA_LINK"
fi
if [[ -d src/store ]]; then
  echo "==> Testing src/store"
  odin test src/store -collection:jatelo="$JATELO_DIR" -define:JATELO_DB=true -extra-linker-flags:"$EXTRA_LINK"
fi
if [[ -d src/ui ]]; then
  echo "==> Testing src/ui"
  WA_MOCK_ACP_BIN="$ROOT_DIR/build/mock-acp" odin test src/ui -collection:jatelo="$JATELO_DIR" -define:JATELO_DB=true -extra-linker-flags:"$EXTRA_LINK"
fi
if [[ -d src ]]; then
  echo "==> Testing src"
  odin test src -collection:jatelo="$JATELO_DIR" -define:JATELO_DB=true -extra-linker-flags:"$EXTRA_LINK"
fi

if [[ "$CROSS_OS" -eq 1 ]]; then
  TARGETS=(darwin_arm64 darwin_amd64 linux_amd64 windows_amd64)
  for pkg in src/model src/sys src/sec src/ai src/hunt src/sync src/voice; do
    if [[ -d "$pkg" ]]; then
      echo "==> Checking $pkg (host + 4 targets)"
      odin check "$pkg" -no-entry-point -collection:jatelo="$JATELO_DIR"
      for tgt in "${TARGETS[@]}"; do
        odin check "$pkg" -target:"$tgt" -no-entry-point -collection:jatelo="$JATELO_DIR"
      done
    fi
  done
  for pkg in src/store src/ui; do
    if [[ -d "$pkg" ]]; then
      echo "==> Checking $pkg (host + 4 targets)"
      odin check "$pkg" -no-entry-point -collection:jatelo="$JATELO_DIR" -define:JATELO_DB=true
      for tgt in "${TARGETS[@]}"; do
        odin check "$pkg" -target:"$tgt" -no-entry-point -collection:jatelo="$JATELO_DIR" -define:JATELO_DB=true
      done
    fi
  done
  if [[ -d src/ai/mock_acp ]]; then
    echo "==> Checking src/ai/mock_acp (4 targets)"
    for tgt in "${TARGETS[@]}"; do
      odin check src/ai/mock_acp -target:"$tgt" -collection:jatelo="$JATELO_DIR"
    done
  fi
  if [[ -f src/main.odin ]]; then
    echo "==> Checking src (4 targets)"
    for tgt in "${TARGETS[@]}"; do
      odin check src -target:"$tgt" -collection:jatelo="$JATELO_DIR" -define:JATELO_DB=true
    done
  fi
fi

echo "All checks passed."
