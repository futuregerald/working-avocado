# Working Avocado — Cavendish Press Design System (`DESIGN.md`)

## 1. Philosophy & Visual Identity

Working Avocado is a calm, local-first desktop job-search workbench built with **Cavendish Press** visual grammar: editorial legibility, tactile physicality, high-contrast ink framing, and zero noisy chrome. Every surface earns its place by helping a candidate evaluate roles, prepare resumes and letters, organize private notes, and compare offers without distraction.

- **Quiet Focus Workbench:** Single 62px Sunshine Yellow brand band at the top (`#FFE01B` in Light, `#191919` ink header in Dark), quiet Left Space Rail, middle Actionable Role Queue (or 4-column Kanban Board), and right 5-tab Detail Workbench with an anchored stage-aware bottom Action Dock.
- **Universal & Industry-Neutral:** Works equally well for engineering leaders, executive assistants, designers, nurses, or researchers. Onboarding starts clean with zero preloaded personal data.
- **Cross-Platform Neutrality:** Never hardcodes OS-specific chrome or wording. Copy uses neutral desktop language (`on this device`, `System Keychain`, `System AutoFill`, `biometric unlock`, `Open my resume folder too`, `Ctrl+K`).

## 2. Color Palette & Contrast Tokens

| Token | Light Mode | Dark Mode | Role |
|---|---|---|---|
| `yellow` | `#FFE01B` | `#FFE01B` | Brand band (Light), primary CTA fill, active switch/pill highlights |
| `yellow_soft` | `#FFF5B8` | `#332C0A` | Selected hairline card fill, active tab count tint |
| `yellow_callout` | `#FFF8CC` | `#2B2508` | Morning Note card, elevated offer hero fill |
| `ink` | `#141414` | `#141414` | Primary foreground (Light), crisp borders, button lips |
| `bg` / `surface` | `#FFFFFF` | `#121212` / `#1B1B1B` | Canvas ground and Tier-1 card surface |
| `bg_subtle` / `bg_muted` | `#F5F5F5` / `#EBEBEB` | `#191919` / `#232323` | Space rail, segmented tracks, inactive pills |
| `fg` / `fg2` / `fg_mute` | `#141414` / `#3A3A3A` / `#636363` | `#F5F5F5` / `#CCCCCC` / `#9A9A9A` | Primary, secondary, and metadata copy |
| `green` / `green_tint` | `#00A33E` / `#D6F5E1` | `#2FC26A` / `#132B1D` | Solid fit badges, positive trend, saved confirmation |
| `coral` / `coral_tint` | `#FF6A4D` / `#FFD8CF` | `#FF6A4D` / `#3A1D16` | Stretch badges, radial accent ticks, destructive actions |
| `line` / `border` | `#E2E2E2` / `#141414` | `#2B2B2B` / `#3A3A3A` | Hairline dividers and Tier-2 perimeter borders |

## 3. Typography & Tabular Hierarchy

- **Typeface:** Bundled `Instrument Sans` variable font (weights `400`, `500`, `600`, `700`) via `jatelo:cavendish` with SIL OFL 1.1 attribution.
- **Scale:** Wordmark `18.5px` bold (`-0.37` tracking), detail role headline `21–23px` bold, section headers `15px` bold, role card title `14.5px` bold, body prose `13.5–15px`, metadata `12px`, compact pills `11px` bold.
- **Numeric Clarity:** Salary ranges, fit percentages, stage counts, and listing ages align cleanly with tabular rhythm.

## 4. Tactile Surface Hierarchy & Hard Bans

- **Tier 2 (Elevated Interactive):** `1.5px` ink perimeter border + `3px` hard bottom lip (`#141414` Light / `#050505` Dark). Compresses `3px -> 0.5px` (`scale 0.984`) over `95ms`. Reserved for primary CTAs, Offer hero banner, and modal/popover shells.
- **Tier 1 (Hairline):** Uniform `1px` perimeter border (`line` idle, `ink`/`yellow` selected on soft tinted surface).
- **Signature Tilted Stickers:** `-3°` compact status stamps (`DESK`, `RIPE OFFER`) that straighten to `0°` when Reduced Motion is enabled.
- **Strict Anti-Slop Bans:**
  - **Zero fingernails:** Never apply one-sided left accent borders or inset left stripes on rounded cards, rows, alerts, or banners.
  - **Zero UI emojis:** All brand marks and glyphs are custom vector primitives (`scene.canvas` / `ui.draw_icon`).
  - **Zero pulsing badges:** Never animate static connection or status dots.

## 5. Motion, Micro-Interactions & Reduced Motion

- **Global `0ms` Radial Action Lines:** Every interactive button, rail row, segmented tab, underline tab, switch, and card press spawns 8 ray-casted perimeter lines (`[-156, -130, -50, -24, 24, 50, 130, 156]` deg; coral on indices 1 and 6, ink/yellow on the remaining 6) dissolving over `185ms` on the unconstrained top overlay layer.
- **Gliding Controls:** Segmented tracks and detail underline tabs remain persistently mounted so active indicators glide smoothly over `205ms` with zero remount snap.
- **Disclosure & Overlays:** Unfurls (`220ms`), popovers, modal sheets, and spring toasts (`240ms`) honor `Reduced Motion`, which collapses transitions to `0ms`, straightens tilted stickers, and suppresses radial bursts (`active_burst_count == 0`).

## 6. Layout Architecture & Responsive Contract

- **Standard Desktop (`>= 1160px`, target `1440x900`):** Left Space Rail `226px`, Middle Queue `374px`, Right Detail Workbench `flex: 1`.
- **Compact Desktop (`< 1160px`, target `1024x720`, min `960x640`):** Left Space Rail `192px`, Middle Queue `304px`, Right Detail Workbench `528px+`. Explicit width is supplied to every `ui.text_area` and `max_width` to inner segmented controls so nothing clips or overflows; Kanban board scrolls horizontally cleanly when narrow.
- **Anchored Bottom Action Dock (`64px`):** Stage-aware primary CTA on the left, stage popover opening `.Above` on the right so it never clips off the bottom edge, and toasts anchored with `76px` bottom margin to clear the dock.

## 7. Multi-Profile & Privacy UX Contract

- **Hidden When Single Profile:** If `<= 1` profile exists, the left rail renders no profile switcher chrome. Adding a second profile via Settings immediately reveals the quiet monogram switcher.
- **Strict Workspace Isolation:** Every table and FTS5 query is strictly scoped by `profile_id` with composite foreign keys `(role_id, profile_id)`.
- **OFF-by-Default AI Learning:** Every `Let AI learn from this` toggle on Role Notes and Offer Vault items defaults strictly to `false` (`0`) both in UI state and SQLite schema (`DEFAULT 0 CHECK (ai_learn IN (0, 1))`), including all demo seed items.

## 8. Keyboard-First Ergonomics

| Shortcut | Action |
|---|---|
| `J` / `K` or `Down` / `Up` | Next / previous role in queue |
| `1` – `5` | Switch detail workbench tab (`Overview`, `Resume & Letter`, `Prep`, `Notes`, `Offer`) |
| `L` / `B` | Switch between List and Kanban Board views |
| `/` | Focus queue or board search |
| `A` | Trigger primary stage-aware dock action |
| `N` / `O` | Jump directly to `Notes` or `Offer` tab |
| `Ctrl+K` / `Cmd+K` | Toggle Command Palette |
| `?` / `Esc` | Open Shortcuts sheet / dismiss active overlay |

Single-key shortcuts are strictly suppressed while typing inside any `ui.input` or `ui.text_area`, or while any modal, command palette, or popover is open.

## 9. Persistence & Performance Budgets

- **Local Storage:** SQLite3 + FTS5 (`PRAGMA foreign_keys = ON`, `PRAGMA journal_mode = WAL`) inside a `0o700` app data directory with `0o600` database file permissions on POSIX.
- **Budgets:** SQLite 500-role filtered query + FTS5 search `< 5.0 ms` p95 (`-o:speed`); headless 3-column workbench frame `< 2.5 ms` p95 (`-o:speed`); 60-frame live GPU render `< 16.67 ms` with `dt_clamps = 0`.
