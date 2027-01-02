JATELO_DIR ?= ../jatelo
BIN := build/working-avocado

.PHONY: build build-release icon bundle test test-cross-os smoke bench run run-demo clean

build:
	JATELO_DIR="$(JATELO_DIR)" ./scripts/build.sh

build-release:
	JATELO_DIR="$(JATELO_DIR)" ./scripts/build.sh --release

icon:
	./scripts/build_icon.sh

bundle:
	JATELO_DIR="$(JATELO_DIR)" ./scripts/bundle_macos.sh

test:
	JATELO_DIR="$(JATELO_DIR)" ./scripts/test.sh

test-cross-os:
	JATELO_DIR="$(JATELO_DIR)" ./scripts/test.sh --cross-os

smoke: build
	rm -f /tmp/wa-smoke.db /tmp/wa-smoke.db-wal /tmp/wa-smoke.db-shm
	JATELO_THEME=light JATELO_WIDTH=1440 JATELO_HEIGHT=900 JATELO_SMOKE_FRAMES=15 JATELO_DUMP_PPM=/tmp/wa-light-1440.ppm ./$(BIN) --demo --db=/tmp/wa-smoke.db
	rm -f /tmp/wa-smoke.db /tmp/wa-smoke.db-wal /tmp/wa-smoke.db-shm
	JATELO_THEME=dark  JATELO_WIDTH=1440 JATELO_HEIGHT=900 JATELO_SMOKE_FRAMES=15 JATELO_DUMP_PPM=/tmp/wa-dark-1440.ppm  ./$(BIN) --demo --db=/tmp/wa-smoke.db
	rm -f /tmp/wa-smoke.db /tmp/wa-smoke.db-wal /tmp/wa-smoke.db-shm
	JATELO_VIBE=quiet_linen JATELO_THEME=light JATELO_WIDTH=1440 JATELO_HEIGHT=900 JATELO_SMOKE_FRAMES=15 JATELO_DUMP_PPM=/tmp/wa-linen-light-1440.ppm ./$(BIN) --demo --db=/tmp/wa-smoke.db
	rm -f /tmp/wa-smoke.db /tmp/wa-smoke.db-wal /tmp/wa-smoke.db-shm
	JATELO_VIBE=quiet_linen JATELO_THEME=dark  JATELO_WIDTH=1440 JATELO_HEIGHT=900 JATELO_SMOKE_FRAMES=15 JATELO_DUMP_PPM=/tmp/wa-linen-dark-1440.ppm  ./$(BIN) --demo --db=/tmp/wa-smoke.db
	rm -f /tmp/wa-smoke.db /tmp/wa-smoke.db-wal /tmp/wa-smoke.db-shm
	JATELO_THEME=light JATELO_WIDTH=1440 JATELO_HEIGHT=900 JATELO_SMOKE_FRAMES=20 JATELO_DUMP_PPM=/tmp/wa-ask-light-1440.ppm ./$(BIN) --demo --open-ask --db=/tmp/wa-smoke.db
	rm -f /tmp/wa-smoke.db /tmp/wa-smoke.db-wal /tmp/wa-smoke.db-shm
	JATELO_THEME=dark  JATELO_WIDTH=1440 JATELO_HEIGHT=900 JATELO_SMOKE_FRAMES=20 JATELO_DUMP_PPM=/tmp/wa-ask-dark-1440.ppm  ./$(BIN) --demo --open-ask --db=/tmp/wa-smoke.db
	rm -f /tmp/wa-smoke.db /tmp/wa-smoke.db-wal /tmp/wa-smoke.db-shm
	JATELO_THEME=light JATELO_WIDTH=1440 JATELO_HEIGHT=900 JATELO_SMOKE_FRAMES=20 JATELO_DUMP_PPM=/tmp/wa-settings-light-1440.ppm ./$(BIN) --demo --open-settings --db=/tmp/wa-smoke.db
	rm -f /tmp/wa-smoke.db /tmp/wa-smoke.db-wal /tmp/wa-smoke.db-shm
	JATELO_THEME=dark  JATELO_WIDTH=1440 JATELO_HEIGHT=900 JATELO_SMOKE_FRAMES=20 JATELO_DUMP_PPM=/tmp/wa-settings-dark-1440.ppm  ./$(BIN) --demo --open-settings --db=/tmp/wa-smoke.db
	rm -f /tmp/wa-smoke.db /tmp/wa-smoke.db-wal /tmp/wa-smoke.db-shm
	JATELO_THEME=light JATELO_WIDTH=1024 JATELO_HEIGHT=720 JATELO_SMOKE_FRAMES=20 JATELO_DUMP_PPM=/tmp/wa-ask-light-1024.ppm ./$(BIN) --demo --open-ask --db=/tmp/wa-smoke.db
	rm -f /tmp/wa-smoke.db /tmp/wa-smoke.db-wal /tmp/wa-smoke.db-shm
	JATELO_THEME=light JATELO_WIDTH=1440 JATELO_HEIGHT=900 JATELO_SMOKE_FRAMES=20 JATELO_DUMP_PPM=/tmp/wa-fulljd-light-1440.ppm ./$(BIN) --demo --open-full-jd --db=/tmp/wa-smoke.db
	rm -f /tmp/wa-smoke.db /tmp/wa-smoke.db-wal /tmp/wa-smoke.db-shm
	JATELO_THEME=dark  JATELO_WIDTH=1440 JATELO_HEIGHT=900 JATELO_SMOKE_FRAMES=20 JATELO_DUMP_PPM=/tmp/wa-fulljd-dark-1440.ppm  ./$(BIN) --demo --open-full-jd --db=/tmp/wa-smoke.db
	rm -f /tmp/wa-smoke.db /tmp/wa-smoke.db-wal /tmp/wa-smoke.db-shm
	JATELO_THEME=light JATELO_WIDTH=1440 JATELO_HEIGHT=900 JATELO_SMOKE_FRAMES=20 JATELO_DUMP_PPM=/tmp/wa-browser-light-1440.ppm ./$(BIN) --demo --open-browser --db=/tmp/wa-smoke.db
	rm -f /tmp/wa-smoke.db /tmp/wa-smoke.db-wal /tmp/wa-smoke.db-shm
	JATELO_THEME=dark  JATELO_WIDTH=1440 JATELO_HEIGHT=900 JATELO_SMOKE_FRAMES=20 JATELO_DUMP_PPM=/tmp/wa-browser-dark-1440.ppm  ./$(BIN) --demo --open-browser --db=/tmp/wa-smoke.db
	rm -f /tmp/wa-smoke.db /tmp/wa-smoke.db-wal /tmp/wa-smoke.db-shm
	JATELO_THEME=light JATELO_WIDTH=1024 JATELO_HEIGHT=720 JATELO_SMOKE_FRAMES=20 JATELO_DUMP_PPM=/tmp/wa-browser-light-1024.ppm ./$(BIN) --demo --open-browser --db=/tmp/wa-smoke.db
	rm -f /tmp/wa-smoke.db /tmp/wa-smoke.db-wal /tmp/wa-smoke.db-shm
	JATELO_THEME=light JATELO_WIDTH=1440 JATELO_HEIGHT=900 JATELO_SMOKE_FRAMES=20 JATELO_DUMP_PPM=/tmp/wa-prep-light-1440.ppm ./$(BIN) --demo --open-prep --db=/tmp/wa-smoke.db
	rm -f /tmp/wa-smoke.db /tmp/wa-smoke.db-wal /tmp/wa-smoke.db-shm
	JATELO_THEME=dark  JATELO_WIDTH=1440 JATELO_HEIGHT=900 JATELO_SMOKE_FRAMES=20 JATELO_DUMP_PPM=/tmp/wa-prep-dark-1440.ppm  ./$(BIN) --demo --open-prep --db=/tmp/wa-smoke.db
	rm -f /tmp/wa-smoke.db /tmp/wa-smoke.db-wal /tmp/wa-smoke.db-shm
	JATELO_THEME=light JATELO_WIDTH=1440 JATELO_HEIGHT=900 JATELO_SMOKE_FRAMES=20 JATELO_DUMP_PPM=/tmp/wa-trends-light-1440.ppm ./$(BIN) --demo --open-trends --db=/tmp/wa-smoke.db
	rm -f /tmp/wa-smoke.db /tmp/wa-smoke.db-wal /tmp/wa-smoke.db-shm
	JATELO_THEME=dark  JATELO_WIDTH=1440 JATELO_HEIGHT=900 JATELO_SMOKE_FRAMES=20 JATELO_DUMP_PPM=/tmp/wa-trends-dark-1440.ppm  ./$(BIN) --demo --open-trends --db=/tmp/wa-smoke.db
	rm -f /tmp/wa-smoke.db /tmp/wa-smoke.db-wal /tmp/wa-smoke.db-shm
	JATELO_THEME=light JATELO_WIDTH=1024 JATELO_HEIGHT=720 JATELO_SMOKE_FRAMES=20 JATELO_DUMP_PPM=/tmp/wa-trends-light-1024.ppm ./$(BIN) --demo --open-trends --db=/tmp/wa-smoke.db
	rm -f /tmp/wa-smoke.db /tmp/wa-smoke.db-wal /tmp/wa-smoke.db-shm
	JATELO_THEME=light JATELO_WIDTH=1024 JATELO_HEIGHT=720 JATELO_SMOKE_FRAMES=15 JATELO_DUMP_PPM=/tmp/wa-light-1024.ppm ./$(BIN) --demo --db=/tmp/wa-smoke.db
	rm -f /tmp/wa-smoke.db /tmp/wa-smoke.db-wal /tmp/wa-smoke.db-shm
	JATELO_THEME=light JATELO_WIDTH=1440 JATELO_HEIGHT=900 JATELO_SMOKE_FRAMES=20 JATELO_DUMP_PPM=/tmp/wa-schedules-light-1440.ppm ./$(BIN) --demo --open-schedules --db=/tmp/wa-smoke.db
	rm -f /tmp/wa-smoke.db /tmp/wa-smoke.db-wal /tmp/wa-smoke.db-shm
	JATELO_THEME=dark  JATELO_WIDTH=1440 JATELO_HEIGHT=900 JATELO_SMOKE_FRAMES=20 JATELO_DUMP_PPM=/tmp/wa-schedules-dark-1440.ppm  ./$(BIN) --demo --open-schedules --db=/tmp/wa-smoke.db
	rm -f /tmp/wa-smoke.db /tmp/wa-smoke.db-wal /tmp/wa-smoke.db-shm

bench: build-release
	JATELO_DIR="$(JATELO_DIR)" ./scripts/test.sh --bench

run: build
	./$(BIN)

run-demo: build
	rm -f /tmp/wa-demo.db /tmp/wa-demo.db-wal /tmp/wa-demo.db-shm
	./$(BIN) --demo --db=/tmp/wa-demo.db

clean:
	rm -rf build
