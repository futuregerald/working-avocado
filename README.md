# Working Avocado

Working Avocado is a quiet, local-first desktop workbench for running a thoughtful job search in any industry. It keeps your shortlisted roles, resumes, cover letters, interview prep, private notes, and offer comparisons organized on your own device in a local SQLite database with zero cloud lock-in.

## Features

- **Quiet Focus Workbench:** 3-column reading desk (`List`) and interactive 4-stage Kanban (`Board`) built on the Cavendish Press UI kit (`jatelo:cavendish`), with Light/Dark themes and full Reduced Motion support.
- **Local-First SQLite + FTS5:** All profiles, roles, full descriptions, notes, resumes, cover letters, prep items, and offers live locally on this device (`0o700` data directory, `0o600` database file on POSIX) with instant full-text search.
- **Multi-Profile Isolation:** Keep separate job searches completely isolated by `profile_id`. Single-profile users see zero switcher clutter; adding a second profile reveals a quiet switcher in the left rail.
- **Privacy-First Notes & Offer Vault:** Private notes and Offer Vault items (attached local files or pasted text) keep `Let AI learn from this` strictly **OFF by default** until you opt in item by item.
- **Keyboard-First Workflow:** Navigate roles (`j`/`k`), switch reading tabs (`1`–`5`), jump views (`L`/`B`), search (`/`), open Command Palette (`Ctrl+K`), or inspect shortcuts (`?`).

## Building & Running

Working Avocado builds against a sibling checkout of `jatelo` (default `../jatelo`, override with `JATELO_DIR=/path/to/jatelo`).

```bash
# Build debug binary (also compiles libjatelo_sqlite.a automatically if needed)
make build

# Run with clean onboarding workspace
make run

# Run with fictional sample profiles and roles in a temporary database
make run-demo

# Run unit, store, UI, and Zero-PII tests
make test

# Run full test suite + cross-OS static checks (darwin_arm64, darwin_amd64, linux_amd64, windows_amd64)
make test-cross-os

# Run repeatable SQLite, headless frame, and 60-frame live GPU benchmarks
make bench
```

## Privacy & Public Repo Posture

- Personal resumes, notes, tracker data, and API keys are never stored in this repository.
- Automated `test_zero_pii_tracked_files` scans tracked files for secrets, real email addresses, hardcoded local home paths, and optional local `.private/pii-denylist.txt` terms.

## Attribution & License

- Licensed under the MIT License (see [LICENSE](LICENSE)).
- Bundles **Instrument Sans** via `jatelo:cavendish` under the **SIL Open Font License 1.1 (OFL-1.1)**.
