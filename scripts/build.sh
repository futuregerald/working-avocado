#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
JATELO_DIR="${JATELO_DIR:-$ROOT_DIR/../jatelo}"
JATELO_DIR="$(cd "$JATELO_DIR" && pwd)"

OPT_FLAGS="-debug"
for arg in "$@"; do
  case "$arg" in
    --release)
      OPT_FLAGS="-o:speed"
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

mkdir -p "$ROOT_DIR/build"
cd "$ROOT_DIR"

APP_VERSION="1.1.0"
if [[ -f "$ROOT_DIR/VERSION" ]]; then
  APP_VERSION="$(tr -d '[:space:]' < "$ROOT_DIR/VERSION")"
fi
APP_BUILD_SHA="$(git rev-parse --short HEAD 2>/dev/null || echo dev)"

odin build src \
  -collection:jatelo="$JATELO_DIR" \
  -define:JATELO_DB=true \
  -define:APP_VERSION="$APP_VERSION" \
  -define:APP_BUILD_SHA="$APP_BUILD_SHA" \
  -extra-linker-flags:"$EXTRA_LINK" \
  $OPT_FLAGS \
  -out:build/working-avocado

echo "Built build/working-avocado ($OPT_FLAGS, v${APP_VERSION} ${APP_BUILD_SHA})"
