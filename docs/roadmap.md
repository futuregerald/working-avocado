# Roadmap: Working Avocado (Native Desktop App on `jatelo:cavendish`)

**Spec & Design Sources:**
- **Approved UI Design:** `design-demos/direction-approved.md` (`design-demos/working-avocado-workbench.html`)
- **Design System:** **Cavendish Press** (implemented 1:1 as reusable `jatelo:cavendish` Packaged UI Kit)
- **Layout:** **Quiet Focus Workbench** (cross-platform desktop — zero OS-specific chrome or wording)

## Agreed Strategy

1. **Public Open-Source Repo + Local Private Companion (`.private/`):** Keep all public docs, plans, code, tests, and fixtures 100% free of personal data (enforced by a Zero-PII test). Reference the sibling `jatelo` framework via `JATELO_DIR` (default `../jatelo`).
2. **1:1 Reusable Cavendish Press UI Kit First (`jatelo:cavendish`):** Build the complete, OS-pure Cavendish Press UI Kit directly inside Jatelo (`jatelo:cavendish`) with bundled `Instrument Sans`, exact Light/Dark palette parity, global `0ms` 8-tick radial action lines, `95ms` tactile lip compression, `205ms` gliding indicators, and all 12+ Cavendish components before building the app shell.
3. **Dual Inference Layer (ACP Stdio + 3 Direct HTTPS APIs):** Support cross-platform ACP stdio JSON-RPC sessions (Claude Code, Antigravity `agy`, custom ACP commands) AND native HTTPS Direct APIs (Anthropic, OpenAI / local OpenAI-compatible endpoints with SSRF guardrails, Google Gemini) sharing the same native discovery & research toolset.
4. **Paramount Local-First Security:** Zero plaintext credentials on disk — store secrets exclusively in the OS Keychain (macOS Keychain / Linux Secret Service / Windows Credential Manager) with optional 1Password (`op://`) reference resolution. Encrypt sensitive local SQLite columns (resumes, cover letters, private notes, offer vault files) with a Keychain-backed AEAD key (`0o700` data dir, `0o600` DB, header/log redaction, prompt-injection delimiters).
5. **Quiet Multi-Profile Workspaces & Explicit Opt-In Learning:** Isolate every workspace by `profile_id` (hidden switcher when only 1 profile exists). Notes and Offer Vault items keep `Let AI learn from this` **OFF by default** per item.
6. **Local-First SQLite + Portable Sync:** Local SQLite (`jatelo:db`) is the single source of truth, paired with CSV/JSON import/export and an optional encrypted local backup folder target (Dropbox, iCloud Drive, or Google Drive) — explicitly rejecting mandatory cloud SaaS accounts or OAuth lock-in.
7. **Anti-Slop Craft Discipline (`no-slop-ui`):** Zero fingernails (no one-sided left accent borders on rounded cards/rows), zero emojis in UI chrome (vector strokes only), zero OS-specific chrome/copy (`on this device`, `System Keychain`, `System AutoFill`), and full reduced-motion accessibility.

## Phases

| # | Phase | Stories / Scope | Depends on | Status | Plan |
|---|---|---|---|---|---|
| 1A | `jatelo:cavendish` UI Kit (`jatelo`) | Bundled `Instrument Sans` variable font (`wght` clamping), exact Light/Dark Cavendish Press tokens, `0ms` radial action lines + `95ms` tactile lip compression + `205ms` gliding tabs, all 12 core components (`header`, `pane_header`, `segmented_tabs`, `underline_tabs`, `button`, `card`, `settings_group`, `empty_state`, `pill`/`sticker`, `space_rail`, `drag_drop`, `switch`) + overlay parity (`unfurl`, `modal_sheet`, `command_palette`, `popover`), `examples/cavendish_kit/` live gallery, headless `Test_App` suite, cross-OS checks, and frame/burst benchmarks | — | in-progress | `../jatelo/docs/plans/2026-12-28-cavendish-press-ui-kit.md` (`/tmp/plan-jatelo-cavendish-1a.md`) |
| 1B | Quiet Focus Workbench (`working-avocado`) | 1:1 Cavendish Press desktop shell on `jatelo:cavendish`: animated List & Kanban Board, full keyboard nav (`j`/`k`, `1–5`, `/`, `Ctrl+K`), search/filter/sort, multi-profile isolated SQLite workspaces (`profile_id`, hidden switcher for 1 profile), Resume file/paste, Apply + open-resume-folder checkbox, Notes & Offer Vault with OFF-by-default AI learning switches, Light/Dark theme, Zero-PII test, startup/frame/DB benchmarks | Phase 1A | planned | — |
| 2 | Security & Dual Inference Engine (`working-avocado`) | Cross-platform OS Keychain + optional 1Password `op://` secret resolver, Keychain-backed AEAD encryption for sensitive SQLite columns, `0o700`/`0o600` perms, header/log redaction, prompt-injection delimiters, cross-platform ACP stdio JSON-RPC client (Claude Code, Antigravity `agy`, Custom ACP), native HTTPS Direct APIs (Anthropic, OpenAI/local with SSRF guardrails, Gemini), streaming `Ask Avocado` drawer & Cover Letter Studio | Phase 1B | planned | — |
| 3 | Deep Discovery, Research & Embedded WebView (`working-avocado`) | Native Ashby/Greenhouse/Lever JSON clients, HN Algolia/RSS/careers/blog/new-source discovery tools shared by ACP and Direct APIs, Full JD extraction + native cross-platform embedded WebView tab with honest System AutoFill guidance, Target vs. Stretch fit scoring, feedback + resume-diff + opted-in notes/offers taste-learning loop | Phase 1B, 2 | planned | — |
| 4 | Interview Prep, Coaching, Trends & Backup/Import (`working-avocado`) | Online-researched company interview Q&A accordion, personalized skill-gap coaching, market trends & stale-link auditor, CSV/JSON import/export compatible with job tracker spreadsheets, optional encrypted local backup folder sync, final end-to-end verification & full benchmark suite | Phase 2, 3 | planned | — |

## Open / Deferred

- Native mobile (iOS/Android) builds are deferred beyond v1 desktop (macOS, Linux, Windows).
- Cloud-hosted multi-device sync server is deliberately out of scope in favor of local-first SQLite + optional encrypted folder backup.
- Browser-extension automated DOM form injection is intentionally rejected in favor of an honest in-app WebView + System AutoFill + open-resume-folder workflow.
