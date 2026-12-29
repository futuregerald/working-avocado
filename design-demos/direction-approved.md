# Approved UI Direction — Working Avocado (Cavendish Press)

- **Status:** Approved (`Phase 0½` complete)
- **Approved Prototype:** `design-demos/working-avocado-workbench.html`
- **Design System:** **Cavendish Press** (recreated 1:1 via reusable `jatelo:cavendish` UI Kit)
- **Layout:** **Quiet Focus Workbench** (cross-platform desktop — zero OS-specific chrome or wording)

## Visual & Surface Contract
- **Palette (Light / Dark):**
  - Primary brand yellow: `#FFE01B` (`Sunshine Yellow`)
  - Ink / primary foreground: `#141414` (Light) / `#F4F4F4` (Dark)
  - Canvas & surfaces: `#FFFFFF` / `#F4F4F4` (Light) · `#121212` / `#1A1A1A` (Dark)
  - Accent coral (stretch, radial tick highlights, urgent tags): `#FF6A4D`
  - Accent green (solid fit, positive trend, active confirmation): `#147A38`
- **Typography:** `Instrument Sans` variable font (bundled with SIL OFL 1.1 attribution). Tabular numerals for salary bands, fit percentages, counts, and listing ages.
- **Tactile Hierarchy:**
  - Tier 2 (elevated interactive CTAs, primary search bar, Offer banner): crisp `1.5px` ink border + `3px` hard bottom lip (`0 3px 0 #141414` Light / `#000000` Dark), compressing `3px -> 0.5px` (`translateY(2.5px) scale(0.984)`) over `95ms`.
  - Tier 1 (hairline inputs, cards, rows, segmented tracks): crisp `1px` hairline border, `scale(0.984)` press response.
  - Tilted `-3°` pill stickers for playful status callouts (`DESK`, `Stretch`, `Offer`, etc.).
- **Hard Bans (`no-slop-ui`):**
  - Zero fingernails (no one-sided left accent borders or inset left accent bars on rounded cards/rows).
  - Zero emojis in UI chrome; use clean custom vector strokes.
  - Zero macOS traffic lights or OS-specific phrasing (`on this device`, `System Keychain`, `System AutoFill`).

## Motion & Micro-Interaction Contract
- **Global `0ms` Radial Action Lines:** Every interactive button, tab, segmented pill, switch, and card press (`pointerdown` + `Enter`/`Space`) emits 8 ray-casted perimeter lines (`[-156, -130, -50, -24, 24, 50, 130, 156]` deg, coral `#FF6A4D` on indices 1 & 6, `#141414` Light / `#FFE01B` Dark on remaining 6) dissolving outward over `185ms cubic-bezier(0.16, 1, 0.3, 1)` on an unconstrained top overlay layer.
- **Tactile Press:** `95ms cubic-bezier(0.2, 0.8, 0.2, 1.0)` depression + bottom-lip compression.
- **Gliding Controls:** `205ms cubic-bezier(0.34, 1.38, 0.64, 1.0)` gliding knobs on all segmented controls and gliding ink bar on detail underline tabs (persistently mounted — zero snap on selection).
- **Pane & Overlay Motion:** `190ms` directional pane crossfade (`±8px`), `160ms` role switch settle (`5px`), `180ms` chevron rotation, `220ms` disclosure unfurls & modal/drawer slides, `240ms` spring pops on switches/toasts/checkmarks.
- **Accessibility:** Full reduced-motion mode collapses transitions and suppresses radial bursts.

## Core Feature Surface (Quiet Focus Workbench)
1. **Top Cavendish Header:** Custom avocado brand mark + `-3°` `DESK` sticker, global command search (`Ctrl+K`), `List | Board` segmented switch, `Ask Avocado` drawer trigger.
2. **Left Space Rail:** Quiet multi-profile switcher (hidden when only 1 profile exists; isolated `profile_id` workspaces), primary views (`Today's Picks`, `Resumes & Letters`, `Offers`), live stage counts (`Up Next`, `Applied`, `Interviewing`, `Offer`), `Private & Local` settings trigger, `?` shortcuts trigger.
3. **Middle Actionable Queue (List) / Kanban (Board):** Collapsible Morning Note quote, search + `All | Solid Fit | Stretch` filter + Filter popover + Sort selector, scannable role cards (company, role, salary band, fit %, Target vs. Stretch badge, listing age, stage badge), full `j`/`k` + `1–5` + `/` + `Ctrl+K` keyboard control.
4. **Right Detail Workbench & Stage-Aware Action Dock:**
   - 5 tabs (`Overview`, `Resume & Letter`, `Prep`, `Notes`, `Offer`).
   - `Overview`: `Summary & Vibe | Full Description | In-App Browser` sub-views, company research, honest fit/stretch check, `More like this` / `Less like this` feedback loop.
   - `Resume & Letter`: Resume file or pasted text right beside the role, AI cover letter generator/editor/saver (file or paste).
   - `Prep`: Online-researched company interview questions accordion + personalized skill-gap coaching suggestions.
   - `Notes`: Per-role notes with explicit **OFF-by-default** `Let AI learn from this` switch.
   - `Offer`: Structured offer breakdown (base, bonus, equity, sign-on, notes) + **Offer & Role Vault** (stored files or pasted text) with per-item **OFF-by-default** `Let AI learn from this` switch.
   - Bottom Action Dock: Stage-aware primary CTA (`Apply at <Company>` / `Review Offer & Vault`), `Open my resume folder too` checkbox, `Copy letter`, stage selector.
5. **Privacy & Inference Settings:** `System Keychain` (default) + optional `1Password` (`op://`) credential vault; ACP stdio (Claude Code, Antigravity `agy`, custom) + Direct HTTPS APIs (Anthropic, OpenAI/local, Gemini); `Light | Dark` theme; CSV/JSON import/export & local backup folder.
