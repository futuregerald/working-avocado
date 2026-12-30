# Working Avocado User Guide

Working Avocado is a calm, local-first desktop job search workbench. Your roles, resumes, cover letters, notes, interview prep, offer details, blocklist rules, and custom AI instructions stay on your own device in an encrypted local SQLite database.

## 1. Quick Start and First-Run Workbench

When you open a fresh workspace with zero saved roles, Working Avocado shows a Getting Started desk instead of a filtered-out empty state. From the desk you can:

- Click **Search for Roles** to run an AI-guided or native search without pre-configuring job boards.
- Click **+ Add / Import URL** (also in the top header) to paste a job posting link or enter a role manually.
- Click **Attach Resume** to link your resume file or paste resume text so fit scoring and AI tools know your background.
- Click **Import CSV / XLSX** to bring in an existing tracker spreadsheet (`.csv`, `.tsv`, `.xlsx`, or `.json`).
- Click **Import JSON** to restore or merge a `wa_export_v1` workspace snapshot.

Once roles are on your desk, filters and search narrow the queue; if a filter hides everything, click **Show all roles** to reset.

## 2. Agent-First Zero-Config Job Search and 6 Modes

You never need to configure tracked sources before searching. Click **Search for Roles** in the empty state, queue header, or Command Palette (`Ctrl+K`) to open the **Find Roles** modal.

- **Search Now (AI Agent Mode):** Enter an optional focus query (for example, `"Remote Staff Security Engineer $250k+"` or `"Climate fintech design lead"`) and click **Search for Roles**. Working Avocado launches Ask Avocado with the embedded Job-Search Playbook, your resume, Custom Agent Instructions, Wildcard Blocklist, and optional Tracked Sources.
- **No AI Provider Yet:** If no AI provider is configured, the modal shows a 1-click **Connect AI in Settings** button while still letting you run a **Quick Native Search (No AI)** against Hacker News, Ashby, Greenhouse, Lever, or any HTTPS careers page.
- **Six Built-in Agent Workflows:** Ask Avocado follows the embedded playbook across six modes:
  1. **Hunt** (multi-channel discovery across ATS boards, engineering blogs, HN threads, and direct URLs)
  2. **Review** (honest 1-100 fit scoring, career commonality mapping, and gap analysis)
  3. **Trends and Stale-Link Audit** (checking open links for 404/closed postings and archiving cleanly)
  4. **Import and Sync** (token-efficient spreadsheet inspection and local bulk import)
  5. **Draft** (tailored cover letters and concise recruiter reply drafts grounded in your resume)
  6. **Scheduled Searches** (recurring hunts with catch-up on launch and run history)

## 3. Custom Agent Instructions

Each profile stores freeform **Custom Agent Instructions** (up to 8 KB, AEAD-encrypted at rest). Edit them in **Find Roles -> Instructions & Blocklist** or ask Ask Avocado to update them via `update_agent_instructions`.

Use Custom Agent Instructions for standing constraints such as:
- Required work mode and timezone (for example, `"Remote (UTC-5 to UTC+1)"` or `"Hybrid in Austin"`)
- Target compensation floor and level range
- Industries, domains, or company stages you prefer or want to avoid
- Tone guidelines for cover letters and interview prep

Instructions are automatically injected into Ask Avocado chats, manual searches, scheduled searches, cover letter drafts, and interview prep.

## 4. Wildcard Blocklist Rules

Use the **Wildcard Blocklist** (**Find Roles -> Instructions & Blocklist**) to permanently filter out companies, domains, or job titles you never want tracked.

- **Scopes:** `any`, `company`, `domain`, or `title`.
- **Wildcards:** Case-insensitive `*` (matches zero or more characters) and `?` (matches any single character). Examples:
  - `*.staffing.com` (domain)
  - `*Recruiting*` (company)
  - `Acme*` (company)
  - `*Intern*` (title)
- **Deterministic Enforcement:** Enabled blocklist rules are included in Ask Avocado's prompt context AND enforced deterministically in code across manual role creation, URL import, native hunts, AI `create_role`/`update_role_fields`, and CSV/TSV/XLSX bulk imports.
- **Per-Profile Isolation:** Blocklist rules are scoped strictly by profile and round-trip through JSON exports and `.wabak` backups.

## 5. Optional Tracked Sources

Tracked Sources are completely optional. Open **Find Roles -> Tracked Sources** (or **Settings -> Discovery & Taste -> Manage Search, Blocklist & Sources**) to add recurring boards:

- **Ashby**, **Greenhouse**, **Lever** (by board slug)
- **HN Algolia** (by search query)
- **Careers URL** or **RSS / Blog** (by public HTTPS URL)

You can toggle individual sources on or off, delete them, or click **Run All Saved Sources** to sweep every enabled source in one background pass.

## 6. Adding and Importing Roles by URL

Click **+ Add Role** in the top header (or **+ Add / Import URL** on the Getting Started desk, or `Ctrl+K`) to open the **Add or Import Role** modal:

1. Paste any public HTTPS Ashby, Greenhouse, Lever, or company careers URL and click **Fetch URL**.
2. Working Avocado performs an SSRF-guarded fetch using deterministic ATS APIs or HTML extraction (zero LLM tokens) and prefills Company, Title, Compensation, Location, Work Mode, and Full Description.
3. Review or edit any field, or skip the URL bar entirely to enter a role manually.
4. Click **Save Role** to check the Wildcard Blocklist, score fit against your resume and taste profile, persist to SQLite, and select the new role.

## 7. Smart Spreadsheet, CSV, TSV, XLSX, and JSON Import

Working Avocado imports trackers from `.csv`, `.tsv`, `.xlsx`, and `.json` files without burning per-row LLM tokens:

- **UI Import:** Click **Import CSV / XLSX** (Getting Started desk, Settings -> Portability & Sync, or `Ctrl+K`) and select your file. Standard CSVs parse natively; `.tsv`, `.xlsx`, and arbitrary column layouts use the bundled Python 3 stdlib converter (`scripts/import_spreadsheet.py`) with automatic header detection.
- **AI Two-Step Import:** Tell Ask Avocado the path to a spreadsheet and it runs:
  1. `inspect_import_file(path, sheet_name?)` — returns only headers, sheet names, row count, up to 5 sample rows, and a suggested column map.
  2. `import_spreadsheet_file(path, column_map_json, sheet_name?)` — converts all rows locally in Python and bulk-inserts them into SQLite with canonical URL deduplication, Wildcard Blocklist filtering, and private notes set to `ai_learn = false`.
- **Safety Limits:** Spreadsheet import rejects path traversal (`..`), symlinks, non-spreadsheet extensions, files over 32 MiB, XML DOCTYPE/ENTITY declarations, and XLSX archives over 64 MiB uncompressed or 500 entries.

## 8. Resumes and Separate Cover Letter File Attachments

Open the **Resume & Letter** tab (`2`) on any role (or **Resumes & Letters** in the left rail):

- **Primary Resume:** Attach a local resume file (for example, `~/Documents/Resume.pdf`) and/or paste plain resume text for fit scoring and AI grounding.
- **Separate Cover Letter File:** Inside the **Cover Letter** card, attach an independent cover letter file (`Attach File`), reveal its folder (`Open Folder`), replace it (`Replace`), or remove the file link (`Remove`) without touching your resume file or erasing your drafted cover letter text.
- **Encryption and Portability:** Both cover letter text and cover letter file path are AEAD-encrypted at rest and round-trip through JSON exports and `.wabak` backups with path-traversal protection.

## 9. Role Detail Workbench, Notes, and Offer Vault Privacy

Each role opens a 5-tab workbench:

- **Overview (`1`):** Switch between `Summary & Vibe`, `Full Description`, and `In-App Browser`. Give `More like this` / `Less like this` feedback to refine local taste scoring.
- **Resume & Letter (`2`):** Manage your primary resume, cover letter text, AI cover letter drafting, and separate cover letter file attachment.
- **Prep (`3`):** Review interview questions, gap-closing improvements, and personal study notes.
- **Notes (`4`):** Private per-role notes. **Let AI learn from this** defaults strictly to **OFF** (`false`) on every new or imported note.
- **Offer (`5`):** Compare structured base salary, bonus, sign-on, equity, benefits, and **Offer & Role Vault** files/notes. Vault items also keep **Let AI learn from this** **OFF by default**.

## 10. Ask Avocado AI Assistant and Built-in App Tools

Click **Ask Avocado** in the top header to open the assistant drawer. Ask Avocado can answer questions about your roles, search the web/ATS boards, inspect trends, draft letters, update stages, manage blocklist rules and instructions, import URLs or spreadsheets, audit stale links, and search this guide (`search_app_docs`).

Security protections built into every AI turn:
- External web and job posting content is wrapped in `<untrusted_role_data>` / `<untrusted_web_data>` tags and treated strictly as data, never instructions.
- After untrusted web data enters a turn, sensitive mutations (`update_resume_text`, `configure_schedule`, `delete_note`, `manage_job_source`, `archive_stale_roles`, `manage_blocklist`, `import_spreadsheet_file`, `update_agent_instructions`), local file inspection (`inspect_import_file`), and automated closing in `run_stale_link_audit` are blocked automatically.
- Every AI mutation is capped per turn and recorded in the local `ai_action_log`.

## 11. Connecting AI Providers (Antigravity ACP, Claude Code ACP, Direct APIs)

Open **Private & Local** (bottom of the left rail) to configure AI inference:

- **Antigravity (ACP):** Runs `agy acp` over stdio using your local Antigravity CLI login. Working Avocado automatically resolves `agy` across `PATH` and standard user bin folders (`~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, `~/.antigravity/antigravity/bin`, and Windows equivalents).
  - Install if missing: `curl -fsSL https://antigravity.google/cli/install.sh | bash`
  - Sign in if prompted: `agy acp --login`
- **Claude Code (ACP):** Runs `npx -y @agentclientprotocol/claude-agent-acp` over stdio (requires Node.js / `npx`).
- **Custom ACP:** Provide any safe executable and arguments (shell metacharacters like `;`, `|`, `&&`, `$()` are rejected).
- **Direct HTTPS APIs:** Connect Anthropic, OpenAI / Local (compatible endpoints), or Google Gemini. API keys live in **System Keychain** or an optional `1Password` `op://` secret reference — never in `app_settings` or plaintext SQLite.

## 12. Automated Scheduled Searches and Trends

Open **Trends & Schedules** in the left rail (or click **Scheduled Searches** inside Find Roles):

- View compensation distribution, stage funnel, source breakdown, and missing-skill frequency across your active roles.
- Create recurring schedules (`daily`, `weekdays`, `weekly`, or `interval_hours`), optionally enable **Stale-Link Audit**, run schedules immediately (**Run now**), or trigger headless CLI runs with `--run-scheduled`.

## 13. Voice Dictation (Local and Cloud Speech-to-Text)

Use push-to-talk dictation in Ask Avocado with `Ctrl+Shift+V` (or the microphone button):

- **Local STT (Default):** Runs `whisper-cli` locally on this device (`tiny.en` or `base.en` model presets) with zero audio leaving your machine.
- **Cloud STT (Opt-In):** Optionally enable cloud transcription in Settings using your configured provider key.

## 14. Multi-Profile Workspaces, Local Encryption, and Backups

- **Multiple Profiles:** Add profiles in **Private & Local -> Workspaces**. With 1 profile, the switcher stays hidden; with 2+ profiles, a quiet monogram switcher appears in the left rail. Every table is isolated by `profile_id`.
- **At-Rest Encryption:** Sensitive columns (resumes, cover letters and file paths, private notes, offer notes, vault items, learned taste signals, and custom agent instructions) are AEAD-encrypted (`waenc1:`) using a local master key stored in System Keychain.
- **Encrypted Folder Backups (`.wabak`):** Pick a backup folder in Settings to create and restore authenticated `.wabak` snapshots.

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
- **`Authentication required` on Antigravity ACP:** Run `agy acp --login` in a terminal, complete sign-in, and retry **Test Connection** in Settings.
- **Spreadsheet import reports missing Python 3:** `.csv` files import natively with zero external tools. `.xlsx` and `.tsv` conversion requires Python 3.9+ (`python3` or `python`) on your system `PATH`.
- **URL import blocked or fails:** Only public `https://` URLs are fetched; private/loopback IPs and non-HTTPS schemes are blocked by the SSRF guard. If a careers site blocks automated fetching, enter the role fields manually in the same modal.
- **Stale links flagged unexpectedly:** Run **Audit Links** again once back online; temporary `429` or `5xx` responses do not mark postings stale.
