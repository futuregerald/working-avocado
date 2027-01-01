package wa_store

import "jatelo:db"

CURRENT_SCHEMA_VERSION :: 7

@(private="file")
DDL_MIGRATIONS_TABLE :: `
CREATE TABLE IF NOT EXISTS schema_migrations (
	version    INTEGER PRIMARY KEY,
	applied_at TEXT NOT NULL
);`

@(private="file")
DDL_V1 :: `
CREATE TABLE IF NOT EXISTS profiles (
	id           INTEGER PRIMARY KEY AUTOINCREMENT,
	slug         TEXT UNIQUE NOT NULL,
	display_name TEXT NOT NULL,
	first_name   TEXT NOT NULL,
	email        TEXT NOT NULL DEFAULT '',
	monogram     TEXT NOT NULL DEFAULT 'WA',
	subtitle     TEXT NOT NULL DEFAULT '',
	quote_idx    INTEGER NOT NULL DEFAULT 0,
	created_at   TEXT NOT NULL DEFAULT '',
	updated_at   TEXT NOT NULL DEFAULT ''
);

CREATE TABLE IF NOT EXISTS roles (
	id                       INTEGER PRIMARY KEY AUTOINCREMENT,
	profile_id               INTEGER NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
	slug                     TEXT NOT NULL DEFAULT '',
	company                  TEXT NOT NULL,
	title                    TEXT NOT NULL,
	comp_display             TEXT NOT NULL DEFAULT '',
	pay_max_k                INTEGER NOT NULL DEFAULT 0,
	location                 TEXT NOT NULL DEFAULT '',
	work_mode                TEXT NOT NULL DEFAULT 'Remote',
	fit_score                INTEGER NOT NULL DEFAULT 80,
	fit_tier                 TEXT NOT NULL DEFAULT 'Solid Fit',
	age_label                TEXT NOT NULL DEFAULT 'Today',
	age_days                 INTEGER NOT NULL DEFAULT 0,
	stage                    TEXT NOT NULL DEFAULT 'Up Next',
	stage_note               TEXT NOT NULL DEFAULT '',
	source                   TEXT NOT NULL DEFAULT '',
	org_note                 TEXT NOT NULL DEFAULT '',
	apply_url                TEXT NOT NULL DEFAULT '',
	why_fits                 TEXT NOT NULL DEFAULT '',
	vibe_source              TEXT NOT NULL DEFAULT '',
	vibe_text                TEXT NOT NULL DEFAULT '',
	stretch_note             TEXT NOT NULL DEFAULT '',
	full_jd_mandate          TEXT NOT NULL DEFAULT '',
	full_jd_responsibilities TEXT NOT NULL DEFAULT '',
	full_jd_requirements     TEXT NOT NULL DEFAULT '',
	full_jd_benefits         TEXT NOT NULL DEFAULT '',
	feedback                 TEXT NOT NULL DEFAULT '',
	is_new                   INTEGER NOT NULL DEFAULT 0,
	sort_order               INTEGER NOT NULL DEFAULT 0,
	created_at               TEXT NOT NULL DEFAULT '',
	updated_at               TEXT NOT NULL DEFAULT '',
	UNIQUE(id, profile_id)
);

CREATE INDEX IF NOT EXISTS idx_roles_profile_stage
	ON roles(profile_id, stage, fit_score DESC);

CREATE INDEX IF NOT EXISTS idx_roles_profile_fit
	ON roles(profile_id, fit_score DESC, id ASC);

CREATE VIRTUAL TABLE IF NOT EXISTS roles_fts USING fts5(
	company,
	title,
	why_fits,
	vibe_text,
	full_jd_mandate,
	notes_text,
	tokenize='unicode61'
);

CREATE TABLE IF NOT EXISTS role_notes (
	id          INTEGER PRIMARY KEY AUTOINCREMENT,
	profile_id  INTEGER NOT NULL,
	role_id     INTEGER NOT NULL,
	body        TEXT NOT NULL,
	ai_learn    INTEGER NOT NULL DEFAULT 0 CHECK (ai_learn IN (0, 1)),
	enc_version INTEGER NOT NULL DEFAULT 0,
	created_at  TEXT NOT NULL DEFAULT '',
	updated_at  TEXT NOT NULL DEFAULT '',
	FOREIGN KEY (role_id, profile_id) REFERENCES roles(id, profile_id) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS idx_role_notes_profile_role
	ON role_notes(profile_id, role_id);

CREATE TABLE IF NOT EXISTS offer_details (
	id           INTEGER PRIMARY KEY AUTOINCREMENT,
	profile_id   INTEGER NOT NULL,
	role_id      INTEGER UNIQUE NOT NULL,
	base_salary  INTEGER NOT NULL DEFAULT 0,
	annual_bonus INTEGER NOT NULL DEFAULT 0,
	equity       TEXT NOT NULL DEFAULT '',
	sign_on      INTEGER NOT NULL DEFAULT 0,
	deadline     TEXT NOT NULL DEFAULT '',
	benefits     TEXT NOT NULL DEFAULT '',
	notes        TEXT NOT NULL DEFAULT '',
	enc_version  INTEGER NOT NULL DEFAULT 0,
	updated_at   TEXT NOT NULL DEFAULT '',
	FOREIGN KEY (role_id, profile_id) REFERENCES roles(id, profile_id) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS idx_offer_details_profile_role
	ON offer_details(profile_id, role_id);

CREATE TABLE IF NOT EXISTS offer_vault_items (
	id          INTEGER PRIMARY KEY AUTOINCREMENT,
	profile_id  INTEGER NOT NULL,
	role_id     INTEGER NOT NULL,
	kind        TEXT NOT NULL DEFAULT 'text',
	title       TEXT NOT NULL,
	category    TEXT NOT NULL DEFAULT '',
	meta        TEXT NOT NULL DEFAULT '',
	file_path   TEXT NOT NULL DEFAULT '',
	content     TEXT NOT NULL DEFAULT '',
	ai_learn    INTEGER NOT NULL DEFAULT 0 CHECK (ai_learn IN (0, 1)),
	enc_version INTEGER NOT NULL DEFAULT 0,
	created_at  TEXT NOT NULL DEFAULT '',
	FOREIGN KEY (role_id, profile_id) REFERENCES roles(id, profile_id) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS idx_offer_vault_profile_role
	ON offer_vault_items(profile_id, role_id);

CREATE TABLE IF NOT EXISTS resumes (
	id          INTEGER PRIMARY KEY AUTOINCREMENT,
	profile_id  INTEGER NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
	label       TEXT NOT NULL DEFAULT 'Primary Resume',
	mode        TEXT NOT NULL DEFAULT 'file',
	file_path   TEXT NOT NULL DEFAULT '',
	body_text   TEXT NOT NULL DEFAULT '',
	is_primary  INTEGER NOT NULL DEFAULT 1 CHECK (is_primary IN (0, 1)),
	enc_version INTEGER NOT NULL DEFAULT 0,
	updated_at  TEXT NOT NULL DEFAULT ''
);

CREATE INDEX IF NOT EXISTS idx_resumes_profile
	ON resumes(profile_id, is_primary DESC, id ASC);

CREATE UNIQUE INDEX IF NOT EXISTS idx_resumes_one_primary
	ON resumes(profile_id) WHERE is_primary = 1;

CREATE TABLE IF NOT EXISTS cover_letters (
	id          INTEGER PRIMARY KEY AUTOINCREMENT,
	profile_id  INTEGER NOT NULL,
	role_id     INTEGER UNIQUE NOT NULL,
	body        TEXT NOT NULL DEFAULT '',
	saved       INTEGER NOT NULL DEFAULT 0,
	enc_version INTEGER NOT NULL DEFAULT 0,
	updated_at  TEXT NOT NULL DEFAULT '',
	FOREIGN KEY (role_id, profile_id) REFERENCES roles(id, profile_id) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS idx_cover_letters_profile_role
	ON cover_letters(profile_id, role_id);

CREATE TABLE IF NOT EXISTS prep_items (
	id         INTEGER PRIMARY KEY AUTOINCREMENT,
	profile_id INTEGER NOT NULL,
	role_id    INTEGER NOT NULL,
	kind       TEXT NOT NULL DEFAULT 'question',
	prompt     TEXT NOT NULL,
	hint       TEXT NOT NULL DEFAULT '',
	user_notes TEXT NOT NULL DEFAULT '',
	done       INTEGER NOT NULL DEFAULT 0,
	sort_order INTEGER NOT NULL DEFAULT 0,
	FOREIGN KEY (role_id, profile_id) REFERENCES roles(id, profile_id) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS idx_prep_items_profile_role
	ON prep_items(profile_id, role_id, sort_order);

CREATE TABLE IF NOT EXISTS feedback_events (
	id         INTEGER PRIMARY KEY AUTOINCREMENT,
	profile_id INTEGER NOT NULL,
	role_id    INTEGER NOT NULL,
	kind       TEXT NOT NULL,
	reason     TEXT NOT NULL DEFAULT '',
	created_at TEXT NOT NULL DEFAULT '',
	FOREIGN KEY (role_id, profile_id) REFERENCES roles(id, profile_id) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS idx_feedback_profile_role
	ON feedback_events(profile_id, role_id);

CREATE TABLE IF NOT EXISTS app_settings (
	key        TEXT PRIMARY KEY,
	value      TEXT NOT NULL,
	updated_at TEXT NOT NULL DEFAULT ''
);`

@(private="file")
DDL_V2 :: `
CREATE TABLE IF NOT EXISTS job_sources (
	id              INTEGER PRIMARY KEY AUTOINCREMENT,
	profile_id      INTEGER NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
	kind            TEXT NOT NULL DEFAULT 'ashby',
	slug_or_url     TEXT NOT NULL,
	label           TEXT NOT NULL DEFAULT '',
	enabled         INTEGER NOT NULL DEFAULT 1 CHECK (enabled IN (0, 1)),
	auto_discovered INTEGER NOT NULL DEFAULT 0 CHECK (auto_discovered IN (0, 1)),
	last_checked_at TEXT NOT NULL DEFAULT '',
	last_error      TEXT NOT NULL DEFAULT '',
	created_at      TEXT NOT NULL DEFAULT '',
	UNIQUE(profile_id, kind, slug_or_url)
);

CREATE INDEX IF NOT EXISTS idx_job_sources_profile
	ON job_sources(profile_id, enabled DESC, id ASC);

CREATE TABLE IF NOT EXISTS profile_taste (
	profile_id           INTEGER PRIMARY KEY REFERENCES profiles(id) ON DELETE CASCADE,
	target_titles        TEXT NOT NULL DEFAULT '',
	target_keywords      TEXT NOT NULL DEFAULT '',
	avoid_keywords       TEXT NOT NULL DEFAULT '',
	preferred_industries TEXT NOT NULL DEFAULT '',
	avoided_industries   TEXT NOT NULL DEFAULT '',
	preferred_work_mode  TEXT NOT NULL DEFAULT 'Remote',
	min_comp_k           INTEGER NOT NULL DEFAULT 0,
	learned_boosts       TEXT NOT NULL DEFAULT '',
	learned_penalties    TEXT NOT NULL DEFAULT '',
	resume_hash          TEXT NOT NULL DEFAULT '',
	enc_version          INTEGER NOT NULL DEFAULT 0,
	updated_at           TEXT NOT NULL DEFAULT ''
);

CREATE INDEX IF NOT EXISTS idx_roles_profile_url
	ON roles(profile_id, apply_url);

CREATE INDEX IF NOT EXISTS idx_roles_profile_company_title
	ON roles(profile_id, LOWER(company), LOWER(title));`

@(private="file")
DDL_V3 :: `
ALTER TABLE roles ADD COLUMN is_stale INTEGER NOT NULL DEFAULT 0 CHECK (is_stale IN (0, 1));
ALTER TABLE roles ADD COLUMN last_checked_at TEXT NOT NULL DEFAULT '';
ALTER TABLE roles ADD COLUMN stale_reason TEXT NOT NULL DEFAULT '';
ALTER TABLE roles ADD COLUMN is_archived INTEGER NOT NULL DEFAULT 0 CHECK (is_archived IN (0, 1));
ALTER TABLE prep_items ADD COLUMN source TEXT NOT NULL DEFAULT '';
CREATE INDEX IF NOT EXISTS idx_roles_profile_archived
	ON roles(profile_id, is_archived, fit_score DESC, id ASC);`

@(private="file")
DDL_V4 :: `
CREATE TABLE IF NOT EXISTS hunt_schedules (
	id                  INTEGER PRIMARY KEY AUTOINCREMENT,
	profile_id          INTEGER NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
	name                TEXT NOT NULL,
	cadence             TEXT NOT NULL DEFAULT 'daily' CHECK (cadence IN ('daily', 'weekdays', 'weekly', 'interval_hours')),
	interval_hours      INTEGER NOT NULL DEFAULT 24 CHECK (interval_hours BETWEEN 1 AND 168),
	weekday             INTEGER NOT NULL DEFAULT 1 CHECK (weekday BETWEEN 0 AND 6),
	run_hour            INTEGER NOT NULL DEFAULT 8 CHECK (run_hour BETWEEN 0 AND 23),
	run_minute          INTEGER NOT NULL DEFAULT 0 CHECK (run_minute BETWEEN 0 AND 59),
	timezone_offset_min INTEGER NOT NULL DEFAULT 0 CHECK (timezone_offset_min BETWEEN -720 AND 840),
	include_stale_audit INTEGER NOT NULL DEFAULT 0 CHECK (include_stale_audit IN (0, 1)),
	custom_queries      TEXT NOT NULL DEFAULT '',
	enabled             INTEGER NOT NULL DEFAULT 1 CHECK (enabled IN (0, 1)),
	last_run_at         INTEGER NOT NULL DEFAULT 0,
	next_run_at         INTEGER NOT NULL DEFAULT 0,
	last_status         TEXT NOT NULL DEFAULT '',
	last_summary        TEXT NOT NULL DEFAULT '',
	created_at          TEXT NOT NULL DEFAULT '',
	updated_at          TEXT NOT NULL DEFAULT '',
	UNIQUE(id, profile_id)
);

CREATE INDEX IF NOT EXISTS idx_hunt_schedules_profile_due
	ON hunt_schedules(profile_id, enabled DESC, next_run_at ASC);

CREATE TABLE IF NOT EXISTS schedule_runs (
	id              INTEGER PRIMARY KEY AUTOINCREMENT,
	profile_id      INTEGER NOT NULL,
	schedule_id     INTEGER NOT NULL,
	started_at      INTEGER NOT NULL DEFAULT 0,
	finished_at     INTEGER NOT NULL DEFAULT 0,
	status          TEXT NOT NULL DEFAULT 'ok' CHECK (status IN ('ok', 'error', 'cancelled')),
	sources_checked INTEGER NOT NULL DEFAULT 0 CHECK (sources_checked >= 0),
	new_roles       INTEGER NOT NULL DEFAULT 0 CHECK (new_roles >= 0),
	new_sources     INTEGER NOT NULL DEFAULT 0 CHECK (new_sources >= 0),
	stale_flagged   INTEGER NOT NULL DEFAULT 0 CHECK (stale_flagged >= 0),
	summary         TEXT NOT NULL DEFAULT '',
	err_msg         TEXT NOT NULL DEFAULT '',
	FOREIGN KEY (schedule_id, profile_id) REFERENCES hunt_schedules(id, profile_id) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS idx_schedule_runs_profile_sched
	ON schedule_runs(profile_id, schedule_id, started_at DESC, id DESC);

CREATE INDEX IF NOT EXISTS idx_schedule_runs_profile_recent
	ON schedule_runs(profile_id, started_at DESC, id DESC);

CREATE TABLE IF NOT EXISTS ai_action_log (
	id          INTEGER PRIMARY KEY AUTOINCREMENT,
	profile_id  INTEGER NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
	tool_name   TEXT NOT NULL,
	target_kind TEXT NOT NULL DEFAULT '',
	target_id   INTEGER NOT NULL DEFAULT 0,
	summary     TEXT NOT NULL DEFAULT '',
	status      TEXT NOT NULL DEFAULT 'ok' CHECK (status IN ('ok', 'blocked', 'error')),
	origin      TEXT NOT NULL DEFAULT 'direct' CHECK (origin IN ('direct', 'acp')),
	created_at  TEXT NOT NULL DEFAULT ''
);

CREATE INDEX IF NOT EXISTS idx_ai_action_log_profile_recent
	ON ai_action_log(profile_id, id DESC);`

@(private="file")
DDL_V5 :: `
ALTER TABLE cover_letters ADD COLUMN file_path TEXT NOT NULL DEFAULT '';
ALTER TABLE profiles ADD COLUMN agent_instructions TEXT NOT NULL DEFAULT '';
ALTER TABLE profiles ADD COLUMN enc_version INTEGER NOT NULL DEFAULT 0;

CREATE TABLE IF NOT EXISTS blocklist_rules (
	id         INTEGER PRIMARY KEY AUTOINCREMENT,
	profile_id INTEGER NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
	scope      TEXT NOT NULL DEFAULT 'any' CHECK (scope IN ('any', 'company', 'domain', 'title')),
	pattern    TEXT NOT NULL,
	note       TEXT NOT NULL DEFAULT '',
	enabled    INTEGER NOT NULL DEFAULT 1 CHECK (enabled IN (0, 1)),
	created_at TEXT NOT NULL DEFAULT '',
	UNIQUE(profile_id, scope, pattern)
);

CREATE INDEX IF NOT EXISTS idx_blocklist_rules_profile
	ON blocklist_rules(profile_id, enabled DESC, id ASC);

CREATE UNIQUE INDEX IF NOT EXISTS idx_blocklist_rules_unique_ci
	ON blocklist_rules(profile_id, scope, LOWER(pattern));`

@(private="file")
DDL_V6 :: `
ALTER TABLE profiles ADD COLUMN target_role TEXT NOT NULL DEFAULT '';
ALTER TABLE profiles ADD COLUMN target_location TEXT NOT NULL DEFAULT '';
ALTER TABLE profiles ADD COLUMN target_min_comp TEXT NOT NULL DEFAULT '';
ALTER TABLE profiles ADD COLUMN base_cover_letter_path TEXT NOT NULL DEFAULT '';`

@(private="file")
DDL_V7 :: `
ALTER TABLE job_sources ADD COLUMN last_posting_count INTEGER NOT NULL DEFAULT 0;

CREATE TABLE IF NOT EXISTS discovery_leads (
	id                  INTEGER PRIMARY KEY AUTOINCREMENT,
	profile_id          INTEGER NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
	lead_key            TEXT NOT NULL,
	channel             TEXT NOT NULL DEFAULT '',
	source              TEXT NOT NULL DEFAULT '',
	title               TEXT NOT NULL DEFAULT '',
	url                 TEXT NOT NULL DEFAULT '',
	summary             TEXT NOT NULL DEFAULT '',
	companies_mentioned TEXT NOT NULL DEFAULT '',
	checked_at          TEXT NOT NULL DEFAULT '',
	UNIQUE(profile_id, lead_key)
);

CREATE INDEX IF NOT EXISTS idx_discovery_leads_profile
	ON discovery_leads(profile_id, checked_at DESC, id DESC);

CREATE TABLE IF NOT EXISTS discovery_memory (
	id            INTEGER PRIMARY KEY AUTOINCREMENT,
	profile_id    INTEGER NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
	canonical_key TEXT NOT NULL,
	company       TEXT NOT NULL DEFAULT '',
	title         TEXT NOT NULL DEFAULT '',
	url           TEXT NOT NULL DEFAULT '',
	status        TEXT NOT NULL DEFAULT 'rejected' CHECK (status IN ('rejected', 'held_reach', 'held_runner_up', 'closed')),
	reason        TEXT NOT NULL DEFAULT '',
	recheck_after TEXT NOT NULL DEFAULT '',
	evaluated_at  TEXT NOT NULL DEFAULT '',
	created_at    TEXT NOT NULL DEFAULT '',
	UNIQUE(profile_id, canonical_key)
);

CREATE INDEX IF NOT EXISTS idx_discovery_memory_profile_recheck
	ON discovery_memory(profile_id, status, recheck_after);`

schema_version :: proc(conn: ^db.DB) -> (int, db.Error) {
	if conn == nil {
		return 0, db.make_error(.Closed, "database connection is nil")
	}
	v, found, err := db.query_one(int, conn, "SELECT COALESCE(MAX(version), 0) FROM schema_migrations")
	if !db.error_ok(err) {
		return 0, err
	}
	return v if found else 0, {}
}

migrate_schema :: proc(conn: ^db.DB) -> db.Error {
	if conn == nil {
		return db.make_error(.Closed, "database connection is nil")
	}
	if err := db.exec_ddl(conn, DDL_MIGRATIONS_TABLE); !db.error_ok(err) {
		return err
	}
	cur, verr := schema_version(conn)
	if !db.error_ok(verr) {
		return verr
	}
	if cur >= CURRENT_SCHEMA_VERSION {
		return {}
	}
	return db.tx_simple(conn, proc(c: ^db.DB) -> db.Error {
		inside_ver, iver_err := schema_version(c)
		if !db.error_ok(iver_err) {
			return iver_err
		}
		if inside_ver >= CURRENT_SCHEMA_VERSION {
			return {}
		}
		if inside_ver < 1 {
			if err := db.exec_ddl(c, DDL_V1); !db.error_ok(err) {
				return err
			}
		}
		if inside_ver < 2 {
			if err := db.exec_ddl(c, DDL_V2); !db.error_ok(err) {
				return err
			}
		}
		if inside_ver < 3 {
			if err := db.exec_ddl(c, DDL_V3); !db.error_ok(err) {
				return err
			}
		}
		if inside_ver < 4 {
			if err := db.exec_ddl(c, DDL_V4); !db.error_ok(err) {
				return err
			}
		}
		if inside_ver < 5 {
			if err := db.exec_ddl(c, DDL_V5); !db.error_ok(err) {
				return err
			}
		}
		if inside_ver < 6 {
			if err := db.exec_ddl(c, DDL_V6); !db.error_ok(err) {
				return err
			}
		}
		if inside_ver < 7 {
			if err := db.exec_ddl(c, DDL_V7); !db.error_ok(err) {
				return err
			}
		}
		_, ierr := db.exec(
			c,
			"INSERT OR REPLACE INTO schema_migrations(version, applied_at) VALUES(?, datetime('now'))",
			db.arg(CURRENT_SCHEMA_VERSION),
		)
		return ierr
	})
}
