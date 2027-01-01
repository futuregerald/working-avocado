# Working Avocado User Guide

Working Avocado is a calm, local-first desktop job search workbench. Your roles, saved target role preferences, base resume and cover letter files, tailored letters, notes, interview prep, offer details, blocklist rules, and custom AI instructions stay on your own device in an encrypted local SQLite database.

## 1. Quick Start and Unified Get Started Desk

When you open a fresh workspace with zero saved roles, Working Avocado hides the empty queue column and presents a unified, scrollable **Home / Get Started** desk with three clear steps. You can return to **Home** anytime from the **Home** item at the top of the left rail (or **Go to Home** in the Command Palette), where an active pipeline summary lets you jump straight back into **Today's Picks**:

1. **Step 1 — Save Your Target Role:** Enter your target role title, preferred location or work mode, and minimum compensation, then click **Save Target Role**. Your target role syncs into your taste profile, pre-fills **Search for Roles**, and grounds Ask Avocado automatically.
2. **Step 2 — Upload Base Documents:** Attach your **Base Resume** and optional **Base Cover Letter** (also editable anytime at the top of **Resumes & Letters**). Both paths are stored privately and encrypted at rest on this device.
3. **Step 3 — Start Finding Roles:** Launch **Search for Roles**, click **Add / Import URL** to paste a posting link or enter a role manually, click **Import CSV / XLSX** to import an existing tracker spreadsheet, or click **Import JSON** to restore a workspace snapshot.

Once roles appear on your desk, filters and search narrow the queue; if a filter hides everything, click **Show all roles** to reset.

## 2. Agent-First Job Search, Live Incremental Saving, and 6 Modes

You never need to configure tracked sources before searching. Click **Search for Roles** in the Get Started desk, queue header, or Command Palette (`Ctrl+K`) to open the **Search for Roles** modal.

- **Pre-Filled Target Role and Per-Activity Routing:** The search focus input pre-fills from your saved Target Role, and dedicated **Search Model** and **Thinking** selectors let you tune job search reasoning independently from everyday chat.
- **Live Incremental Role Saving:** During both **AI-Guided Search** and **Direct Search (No AI Required)** (Hacker News, Ashby, Greenhouse, Lever, SmartRecruiters, Workable, Recruitee, Pinpoint, public HTTPS careers pages, or RSS / Blog feeds), qualifying roles save and post to your desk immediately as they are verified rather than waiting for the entire sweep to finish. A live progress banner at the top of the desk displays `"Searching for ... · N roles saved"` with a **Stop** button.
- **No AI Provider Yet:** If no AI provider is configured, the modal shows a 1-click **Connect AI in Settings** button while still letting you run a **Direct Search (No AI Required)** or jump directly into **Scheduled Searches**.
- **Six Built-in Agent Workflows:** Ask Avocado follows the embedded playbook across six modes:
  1. **Hunt** (multi-channel discovery across ATS boards, engineering blogs, HN threads, and direct URLs)
  2. **Review** (honest 1-100 fit scoring, career commonality mapping, and gap analysis)
  3. **Trends and Stale-Link Audit** (checking open links for 404/closed postings and archiving cleanly)
  4. **Import and Sync** (token-efficient spreadsheet inspection and local bulk import)
  5. **Draft** (tailored cover letters and concise recruiter reply drafts grounded in your resume and base cover letter)
  6. **Scheduled Searches** (recurring hunts with catch-up on launch and run history)

## 3. Custom Agent Instructions

Each profile stores freeform **Custom Agent Instructions** (up to 8 KB, AEAD-encrypted at rest). Edit them in **Search for Roles -> Instructions & Blocklist** or ask Ask Avocado to update them via `update_agent_instructions`. You can also ask Ask Avocado to update your saved target role, location, and compensation floor via `update_profile_search_prefs`.

Use Custom Agent Instructions for standing constraints such as:
- Required work mode and timezone (for example, `"Remote (UTC-5 to UTC+1)"` or `"Hybrid in Austin"`)
- Target compensation floor and level range
- Industries, domains, or company stages you prefer or want to avoid
- Tone guidelines for cover letters and interview prep

Instructions are automatically injected into Ask Avocado chats, manual searches, scheduled searches, cover letter drafts, and interview prep.

## 4. Wildcard Blocklist Rules

Use the **Wildcard Blocklist** (**Search for Roles -> Instructions & Blocklist**) to permanently filter out companies, domains, or job titles you never want tracked.

- **Scopes:** `any`, `company`, `domain`, or `title`.
- **Wildcards:** Case-insensitive `*` (matches zero or more characters) and `?` (matches any single character). Examples:
  - `*.staffing.com` (domain)
  - `*Recruiting*` (company)
  - `Acme*` (company)
  - `*Intern*` (title)
- **Deterministic Enforcement:** Enabled blocklist rules are included in Ask Avocado's prompt context AND enforced deterministically in code across manual role creation, URL import, native hunts, AI `create_role`/`update_role_fields`, and CSV/TSV/XLSX bulk imports.
- **Per-Profile Isolation:** Blocklist rules are scoped strictly by profile and round-trip through JSON exports and `.wabak` backups.

## 5. Optional Tracked Sources

Tracked Sources are completely optional. Open **Search for Roles -> Tracked Sources** (or **Private & Local -> Discovery & Taste -> Manage Search, Blocklist & Sources**) to add recurring boards:

- **Ashby**, **Greenhouse**, **Lever**, **SmartRecruiters**, **Workable**, **Recruitee**, **Pinpoint** (by board or subdomain slug)
- **Hacker News** (by search query)
- **Careers URL** or **RSS / Blog** (by public HTTPS URL)

You can toggle individual sources on or off, delete them, or click **Run All Saved Sources** to sweep every enabled source in one background pass. Each successful sweep records the posting count per source and automatically skips roles under active rejection or closed cooldown in your profile's discovery memory.

## 6. Adding and Importing Roles by URL

Click **+ Add Role** in the top header (or **Add / Import URL** on the Get Started desk, or `Ctrl+K`) to open the **Add or Import Role** modal:

1. Paste any public HTTPS Ashby, Greenhouse (including EU boards and `?gh_jid=` links), Lever, SmartRecruiters, Workable, Recruitee, Pinpoint, or company careers URL and click **Fetch URL**.
2. Working Avocado performs an SSRF-guarded fetch using deterministic ATS APIs, `schema.org/JobPosting` JSON-LD extraction, or OpenGraph/HTML extraction (zero LLM tokens) and prefills Company, Title, Compensation, Location, Work Mode, and Full Description.
3. If a site shows a verification gate, requires a browser to render, or reports a closed posting, Working Avocado displays calm guidance without overwriting your manual fields; if a remote-looking posting contains hidden hybrid or in-office clauses, a calm notice appears alongside the prefilled fields.
4. Review or edit any field, or skip the URL bar entirely to enter a role manually, then click **Save Role** to check the Wildcard Blocklist, score fit against your resume and taste profile, persist to SQLite, and select the new role.

## 7. Smart Spreadsheet, CSV, TSV, XLSX, and JSON Import

Working Avocado imports trackers from `.csv`, `.tsv`, `.xlsx`, and `.json` files without burning per-row LLM tokens:

- **UI Import:** Click **Import CSV / XLSX** (Get Started desk, Private & Local -> Portability & Backups, or `Ctrl+K`) and select your file. Standard CSVs parse natively; `.tsv`, `.xlsx`, and arbitrary column layouts use the bundled Python 3 stdlib converter (`scripts/import_spreadsheet.py`) with automatic header detection.
- **AI Two-Step Import:** Tell Ask Avocado the path to a spreadsheet and it runs:
  1. `inspect_import_file(path, sheet_name?)` — returns only headers, sheet names, row count, up to 5 sample rows, and a suggested column map.
  2. `import_spreadsheet_file(path, column_map_json, sheet_name?)` — converts all rows locally in Python and bulk-inserts them into SQLite with canonical URL deduplication, Wildcard Blocklist filtering, and private notes set to `ai_learn = false`.
- **Safety Limits:** Spreadsheet import rejects path traversal (`..`), symlinks, non-spreadsheet extensions, files over 32 MiB, XML DOCTYPE/ENTITY declarations, and XLSX archives over 64 MiB uncompressed or 500 entries.

## 8. Base Resume, Base Cover Letter, and Per-Role Attachments

Open **Resumes & Letters** in the left rail or the **Resume & Letter** tab (`2`) on any role:

- **Base Resume:** Attach a local resume file (for example, `~/Documents/Resume.pdf`) and/or paste plain resume text for fit scoring and AI grounding.
- **Base Cover Letter:** Upload, open, replace, or remove a profile-wide **Base Cover Letter** file from Get Started or the top of **Resumes & Letters**. Its path is AEAD-encrypted at rest and only its filename is shared in AI context.
- **Per-Role Cover Letter File:** Inside each role's **Cover Letter** card, attach an independent cover letter file (`Attach file`), reveal its folder (`Open folder`), replace it (`Replace file`), or remove the file link (`Remove`) without touching your resume file or erasing your drafted cover letter text.
- **Encryption and Portability:** Resume text, base cover letter path, per-role cover letter text, and per-role cover letter file paths are AEAD-encrypted at rest and round-trip through JSON exports and `.wabak` backups with path-traversal protection.

## 9. Role Detail Workbench, Notes, and Offer Vault Privacy

Each role opens a 5-tab workbench:

- **Overview (`1`):** Switch between `Summary & Vibe`, `Full Description`, and `In-App Browser`. Give `More like this` / `Less like this` feedback to refine local taste scoring.
- **Resume & Letter (`2`):** Manage your primary resume, tailored cover letter text, AI cover letter drafting, and separate cover letter file attachment.
- **Prep (`3`):** Review interview questions, gap-closing improvements, and personal study notes.
- **Notes (`4`):** Private per-role notes. **Let AI learn from this** defaults strictly to **OFF** (`false`) on every new or imported note.
- **Offer (`5`):** Compare structured base salary, bonus, sign-on, equity, benefits, and **Offer & Role Vault** files/notes. Vault items also keep **Let AI learn from this** **OFF by default**.

## 10. Ask Avocado Side Panel, Rich Markdown, and Live Progress

Click **Ask Avocado** in the top header to open the assistant side panel. The main workspace automatically adapts its width so nothing clips beneath the open drawer.

- **Rich Markdown Replies:** Both completed and streaming assistant replies render formatted headings, bold and italic text, inline code, fenced code blocks, lists, blockquotes, tables, selectable text, and validated external links (`http://` / `https://` only).
- **Live Activity, Elapsed Timer, and Stop Control:** While Ask Avocado is working, a live activity card displays the current phase (`Starting session...`, `Thinking...`, active tool call, or `Writing reply...`), elapsed seconds (`Xs`), live saved-role count, a collapsible reasoning preview when available, and prominent **Stop** buttons in both the status card and composer.
- **38 Built-in Tools:** Ask Avocado can answer questions about your roles, search all 7 ATS boards (`Ashby`, `Greenhouse`, `Lever`, `SmartRecruiters`, `Workable`, `Recruitee`, `Pinpoint`) and HN threads, search and record persistent profile-scoped discovery memory (`search_discovery_memory`, `record_discovery_memory`), inspect trends, draft letters, update stages, save target role preferences (`update_profile_search_prefs`), manage blocklist rules and instructions, import URLs or spreadsheets, run ATS-aware stale-link audits, and search this guide (`search_app_docs`).

Security protections built into every AI turn:
- External web, job posting, and discovery-memory content is wrapped in `<untrusted_role_data>` / `<untrusted_web_data>` tags and treated strictly as data, never instructions.
- After untrusted web data enters a turn, sensitive mutations (`update_resume_text`, `configure_schedule`, `delete_note`, `manage_job_source`, `archive_stale_roles`, `manage_blocklist`, `import_spreadsheet_file`, `update_agent_instructions`), local file inspection (`inspect_import_file`), and automated closing in `run_stale_link_audit` are blocked automatically.
- Every AI turn caps tool calls (24 total, 8 standard mutations, plus an independent 16-write cap for `record_discovery_memory` so logging leads never blocks saving roles) and logs mutations in the local `ai_action_log`.

## 11. Persistent ACP Sessions, Embedded MCP Server, and Per-Activity Model Routing

Open **Private & Local** (bottom of the left rail) to configure AI providers and model routing:

- **Persistent ACP + Embedded MCP (`--mcp-server`):** Antigravity ACP (`agy acp`), Claude Code ACP, and Custom ACP maintain one persistent session per Ask Avocado thread (reusing the same `sessionId` across follow-up turns without respawning or replaying history) and connect directly to Working Avocado's embedded stdio MCP server (`working-avocado --mcp-server`).
  - When launched by the GUI, `--mcp-server` bridges tool calls back to the live app over a private local authenticated IPC channel (`0700`/`0600` POSIX socket or owner-only Windows named pipe with a per-instance 256-bit bearer token passed strictly via environment variable).
  - Scoped `session/request_permission` handling auto-approves only Working Avocado's 38 registered MCP tools and denies unrelated shell, filesystem, or external MCP requests.
  - Standalone CLI usage (`working-avocado --mcp-server`) opens the local SQLite database with `PRAGMA busy_timeout = 5000` and enforces the same blocklist, taint, and mutation caps.
  - Clearing chat, switching profiles, changing providers, or quitting sends a clean `session/close` and reaps the ACP session.
- **Per-Activity Model & Thinking Routing:** Configure separate Model and Thinking levels (`Default`, `Off`, `Low`, `Medium`, `High`, `XHigh`) for three independent activities:
  1. **Ask Avocado Chat** (also editable directly in the Ask Avocado drawer)
  2. **Job Search & Discovery** (also editable directly in the Search for Roles modal)
  3. **Cover Letters & Writing** (configured in Private & Local Settings)
  Blank activity slots automatically inherit from Ask Avocado Chat. ACP sessions apply selections via `session/set_config_option` / `session/set_model`, while Direct APIs map thinking budgets to Anthropic extended thinking, OpenAI `reasoning_effort`, and Gemini `thinkingConfig`.
- **Direct HTTPS APIs:** Connect Anthropic, OpenAI / Local (compatible endpoints), or Google Gemini. API keys live in **System Keychain** or an optional `1Password` `op://` secret reference — never in `app_settings` or plaintext SQLite.

## 12. Automated Scheduled Searches and Trends

Open **Insights** in the left rail (or click **Scheduled Searches** inside Search for Roles):

- View compensation distribution, stage funnel, source breakdown, and missing-skill frequency across your active roles.
- Create recurring schedules (`daily`, `weekdays`, `weekly`, or `interval_hours`), optionally enable **Stale-Link Audit**, run schedules immediately (**Run now**), or trigger headless CLI runs with `--run-scheduled`.

## 13. Voice Dictation (Local and Cloud Speech-to-Text)

Use push-to-talk dictation in Ask Avocado with `Ctrl+Shift+V` (or the microphone button):

- **Local STT (Default):** Runs `whisper-cli` locally on this device (`tiny.en` or `base.en` model presets) with zero audio leaving your machine.
- **Cloud STT (Opt-In):** Optionally enable cloud transcription in Settings using your configured provider key.

## 14. Multi-Profile Workspaces, Local Encryption, Backups, and Version Info

- **Multiple Profiles:** Add profiles in **Private & Local -> Workspaces**. With 1 profile, the switcher stays hidden; with 2+ profiles, a quiet monogram switcher appears in the left rail. Every table is isolated by `profile_id`.
- **At-Rest Encryption:** Sensitive columns (resumes, base and per-role cover letter file paths, cover letters, private notes, offer notes, vault items, learned taste signals, and custom agent instructions) are AEAD-encrypted (`waenc1:`) using a local master key stored in System Keychain. Local encryption activates on demand (just-in-time) when you save a secret (such as an Offer Vault item, a Keychain-encrypted `.wabak` backup, or a saved API key) or click **Enable Local Encryption** in **Private & Local** Settings, so first launch does not trigger a System Keychain prompt before any secret is stored.
- **Encrypted Folder Backups (`.wabak`):** Pick a backup folder in Settings to create and restore authenticated `.wabak` snapshots.
- **App Version:** The current build version (`v1.1.0 · <sha>`) is displayed in the left sidebar footer, inside **Private & Local**, and via the CLI flag `working-avocado --version` (or `-v`).

## 15. Keyboard Shortcuts and Accessibility

| Shortcut | Action |
|---|---|
| `J` / `K` or `Down` / `Up` | Next / previous role in queue |
| `1` - `5` | Switch detail tab (`Overview`, `Resume & Letter`, `Prep`, `Notes`, `Offer`) |
| `L` / `B` | Switch between List and Kanban Board |
| `/` | Focus queue search |
| `A` | Primary bottom-dock action |
| `N` / `O` | Jump to Notes or Offer tab |
| `Ctrl+K` | Open Command Palette |
| `Ctrl+Shift+V` | Toggle Voice Dictation (when no modal blocks input) |
| `?` | Open Keyboard Shortcuts sheet |
| `Esc` | Dismiss active modal, palette, or drawer |

Toggle **Dark Theme** and **Reduced Motion** (disables transitions, radial bursts, and sticker tilt) in Settings.

## 16. Troubleshooting

- **`agy` not found when launched from desktop icon:** Working Avocado searches standard user bin directories automatically. If `agy` is installed in a non-standard directory, add it to your shell `PATH` or select **Custom ACP** with the full executable path.
- **`Authentication required` on Antigravity ACP:** Run `agy acp --login` in a terminal, complete sign-in, and retry **Test connection** in Settings.
- **Spreadsheet import reports missing Python 3:** `.csv` files import natively with zero external tools. `.xlsx` and `.tsv` conversion requires Python 3.9+ (`python3` or `python`) on your system `PATH`.
- **URL import blocked or fails:** Only public `https://` URLs are fetched; private/loopback IPs and non-HTTPS schemes are blocked by the SSRF guard. If a careers site blocks automated fetching, enter the role fields manually in the same modal.
- **Stale links flagged unexpectedly:** Run **Check for closed links** again once back online; temporary `429` or `5xx` responses do not mark postings stale.
