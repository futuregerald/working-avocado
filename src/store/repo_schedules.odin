package wa_store

import "core:mem"
import "core:strings"
import "jatelo:db"
import "../model"

@(private="file")
Schedule_Row :: struct {
	id:                  i64,
	profile_id:          i64,
	name:                string,
	cadence:             string,
	interval_hours:      int,
	weekday:             int,
	run_hour:            int,
	run_minute:          int,
	timezone_offset_min: int,
	include_stale_audit: bool,
	custom_queries:      string,
	enabled:             bool,
	last_run_at:         i64,
	next_run_at:         i64,
	last_status:         string,
	last_summary:        string,
	created_at:          string,
	updated_at:          string,
}

@(private="file")
Schedule_Run_Row :: struct {
	id:              i64,
	profile_id:      i64,
	schedule_id:     i64,
	started_at:      i64,
	finished_at:     i64,
	status:          string,
	sources_checked: int,
	new_roles:       int,
	new_sources:     int,
	stale_flagged:   int,
	summary:         string,
	err_msg:         string,
}

@(private="file")
AI_Action_Row :: struct {
	id:          i64,
	profile_id:  i64,
	tool_name:   string,
	target_kind: string,
	target_id:   i64,
	summary:     string,
	status:      string,
	origin:      string,
	created_at:  string,
}

@(private="file")
schedule_from_row :: proc(r: ^Schedule_Row, allocator: mem.Allocator) -> model.Hunt_Schedule {
	cad, _ := model.schedule_cadence_from_label(r.cadence)
	if len(r.cadence) > 0 {
		delete(r.cadence, allocator)
	}
	return model.Hunt_Schedule{
		id                  = r.id,
		profile_id          = r.profile_id,
		name                = r.name,
		cadence             = cad,
		interval_hours      = r.interval_hours,
		weekday             = r.weekday,
		run_hour            = r.run_hour,
		run_minute          = r.run_minute,
		timezone_offset_min = r.timezone_offset_min,
		include_stale_audit = r.include_stale_audit,
		custom_queries      = r.custom_queries,
		enabled             = r.enabled,
		last_run_at         = r.last_run_at,
		next_run_at         = r.next_run_at,
		last_status         = r.last_status,
		last_summary        = r.last_summary,
		created_at          = r.created_at,
		updated_at          = r.updated_at,
	}
}

@(private="file")
validate_schedule :: proc(sched: model.Hunt_Schedule) -> db.Error {
	if len(strings.trim_space(sched.name)) == 0 {
		return db.make_error(.Invalid_Arg, "schedule name is required")
	}
	if sched.run_hour < 0 || sched.run_hour > 23 {
		return db.make_error(.Invalid_Arg, "run_hour must be in 0..23")
	}
	if sched.run_minute < 0 || sched.run_minute > 59 {
		return db.make_error(.Invalid_Arg, "run_minute must be in 0..59")
	}
	if sched.weekday < 0 || sched.weekday > 6 {
		return db.make_error(.Invalid_Arg, "weekday must be in 0..6")
	}
	if sched.interval_hours < 1 || sched.interval_hours > 168 {
		return db.make_error(.Invalid_Arg, "interval_hours must be in 1..168")
	}
	if sched.timezone_offset_min < -720 || sched.timezone_offset_min > 840 {
		return db.make_error(.Invalid_Arg, "timezone_offset_min must be in -720..840")
	}
	return {}
}

list_schedules :: proc(
	s: ^Store,
	profile_id: i64,
	allocator := context.allocator,
) -> ([]model.Hunt_Schedule, db.Error) {
	if s == nil || s.conn == nil {
		return nil, db.make_error(.Closed, "store is closed")
	}
	rows, err := db.query(
		Schedule_Row,
		s.conn,
		`SELECT id, profile_id, name, cadence, interval_hours, weekday, run_hour, run_minute,
		        timezone_offset_min, include_stale_audit, custom_queries, enabled, last_run_at,
		        next_run_at, last_status, last_summary, created_at, updated_at
		 FROM hunt_schedules
		 WHERE profile_id = ?
		 ORDER BY enabled DESC, next_run_at ASC, id ASC`,
		db.arg(profile_id),
		allocator = allocator,
	)
	if !db.error_ok(err) || len(rows) == 0 {
		return nil, err
	}
	out := make([]model.Hunt_Schedule, len(rows), allocator)
	for &r, i in rows {
		out[i] = schedule_from_row(&r, allocator)
	}
	delete(rows, allocator)
	return out, {}
}

get_schedule :: proc(
	s: ^Store,
	profile_id: i64,
	schedule_id: i64,
	allocator := context.allocator,
) -> (model.Hunt_Schedule, bool, db.Error) {
	if s == nil || s.conn == nil {
		return {}, false, db.make_error(.Closed, "store is closed")
	}
	row, found, err := db.query_one(
		Schedule_Row,
		s.conn,
		`SELECT id, profile_id, name, cadence, interval_hours, weekday, run_hour, run_minute,
		        timezone_offset_min, include_stale_audit, custom_queries, enabled, last_run_at,
		        next_run_at, last_status, last_summary, created_at, updated_at
		 FROM hunt_schedules
		 WHERE id = ? AND profile_id = ?`,
		db.arg(schedule_id),
		db.arg(profile_id),
		allocator = allocator,
	)
	if !db.error_ok(err) || !found {
		return {}, false, err
	}
	return schedule_from_row(&row, allocator), true, {}
}

upsert_schedule :: proc(
	s: ^Store,
	profile_id: i64,
	sched: model.Hunt_Schedule,
) -> (i64, db.Error) {
	if s == nil || s.conn == nil {
		return 0, db.make_error(.Closed, "store is closed")
	}
	eff := sched
	if eff.interval_hours == 0 && eff.cadence != .Interval_Hours {
		eff.interval_hours = 24
	}
	if verr := validate_schedule(eff); !db.error_ok(verr) {
		return 0, verr
	}
	cad_lbl := model.schedule_cadence_label(eff.cadence)
	trimmed_name := strings.trim_space(eff.name)
	trimmed_q := strings.trim_space(eff.custom_queries)

	if eff.id > 0 {
		res, uerr := db.exec(
			s.conn,
			`UPDATE hunt_schedules
			 SET name = ?, cadence = ?, interval_hours = ?, weekday = ?, run_hour = ?,
			     run_minute = ?, timezone_offset_min = ?, include_stale_audit = ?,
			     custom_queries = ?, enabled = ?, next_run_at = ?, updated_at = datetime('now')
			 WHERE id = ? AND profile_id = ?`,
			db.arg(trimmed_name),
			db.arg(cad_lbl),
			db.arg(eff.interval_hours),
			db.arg(eff.weekday),
			db.arg(eff.run_hour),
			db.arg(eff.run_minute),
			db.arg(eff.timezone_offset_min),
			db.arg(eff.include_stale_audit),
			db.arg(trimmed_q),
			db.arg(eff.enabled),
			db.arg(eff.next_run_at),
			db.arg(eff.id),
			db.arg(profile_id),
		)
		if !db.error_ok(uerr) {
			return 0, uerr
		}
		if res.rows_affected == 0 {
			return 0, db.make_error(.Not_Found, "schedule not found in profile")
		}
		return eff.id, {}
	}

	res, ierr := db.exec(
		s.conn,
		`INSERT INTO hunt_schedules(
			profile_id, name, cadence, interval_hours, weekday, run_hour, run_minute,
			timezone_offset_min, include_stale_audit, custom_queries, enabled,
			last_run_at, next_run_at, last_status, last_summary, created_at, updated_at
		) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, datetime('now'), datetime('now'))`,
		db.arg(profile_id),
		db.arg(trimmed_name),
		db.arg(cad_lbl),
		db.arg(eff.interval_hours),
		db.arg(eff.weekday),
		db.arg(eff.run_hour),
		db.arg(eff.run_minute),
		db.arg(eff.timezone_offset_min),
		db.arg(eff.include_stale_audit),
		db.arg(trimmed_q),
		db.arg(eff.enabled),
		db.arg(eff.last_run_at),
		db.arg(eff.next_run_at),
		db.arg(eff.last_status),
		db.arg(eff.last_summary),
	)
	if !db.error_ok(ierr) {
		return 0, ierr
	}
	return res.last_insert_rowid, {}
}

set_schedule_enabled :: proc(
	s: ^Store,
	profile_id: i64,
	schedule_id: i64,
	enabled: bool,
) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	res, err := db.exec(
		s.conn,
		"UPDATE hunt_schedules SET enabled = ?, updated_at = datetime('now') WHERE id = ? AND profile_id = ?",
		db.arg(enabled),
		db.arg(schedule_id),
		db.arg(profile_id),
	)
	if !db.error_ok(err) {
		return err
	}
	if res.rows_affected == 0 {
		return db.make_error(.Not_Found, "schedule not found in profile")
	}
	return {}
}

delete_schedule :: proc(s: ^Store, profile_id: i64, schedule_id: i64) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	res, err := db.exec(
		s.conn,
		"DELETE FROM hunt_schedules WHERE id = ? AND profile_id = ?",
		db.arg(schedule_id),
		db.arg(profile_id),
	)
	if !db.error_ok(err) {
		return err
	}
	if res.rows_affected == 0 {
		return db.make_error(.Not_Found, "schedule not found in profile")
	}
	return {}
}

@(private="file")
Record_Schedule_Run_Ctx :: struct {
	profile_id:  i64,
	run:         model.Schedule_Run,
	next_run_at: i64,
	out_id:      i64,
}

record_schedule_run :: proc(
	s: ^Store,
	profile_id: i64,
	run: model.Schedule_Run,
	next_run_at: i64,
) -> (i64, db.Error) {
	if s == nil || s.conn == nil {
		return 0, db.make_error(.Closed, "store is closed")
	}
	if run.schedule_id <= 0 {
		return 0, db.make_error(.Invalid_Arg, "schedule_id is required")
	}
	ctx := Record_Schedule_Run_Ctx{
		profile_id  = profile_id,
		run         = run,
		next_run_at = next_run_at,
	}
	err := db.tx_with_user(s.conn, &ctx, proc(c: ^db.DB, u: rawptr) -> db.Error {
		p := cast(^Record_Schedule_Run_Ctx)u
		_, exists, qerr := db.query_one(
			i64,
			c,
			"SELECT id FROM hunt_schedules WHERE id = ? AND profile_id = ?",
			db.arg(p.run.schedule_id),
			db.arg(p.profile_id),
		)
		if !db.error_ok(qerr) {
			return qerr
		}
		if !exists {
			return db.make_error(.Not_Found, "schedule not found in profile")
		}
		eff_status := p.run.status if len(p.run.status) > 0 else "ok"
		res, ierr := db.exec(
			c,
			`INSERT INTO schedule_runs(
				profile_id, schedule_id, started_at, finished_at, status,
				sources_checked, new_roles, new_sources, stale_flagged, summary, err_msg
			) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
			db.arg(p.profile_id),
			db.arg(p.run.schedule_id),
			db.arg(p.run.started_at),
			db.arg(p.run.finished_at),
			db.arg(eff_status),
			db.arg(p.run.sources_checked),
			db.arg(p.run.new_roles),
			db.arg(p.run.new_sources),
			db.arg(p.run.stale_flagged),
			db.arg(p.run.summary),
			db.arg(p.run.err_msg),
		)
		if !db.error_ok(ierr) {
			return ierr
		}
		p.out_id = res.last_insert_rowid
		run_ts := p.run.finished_at if p.run.finished_at > 0 else p.run.started_at
		_, uerr := db.exec(
			c,
			`UPDATE hunt_schedules
			 SET last_run_at = ?, next_run_at = ?, last_status = ?, last_summary = ?, updated_at = datetime('now')
			 WHERE id = ? AND profile_id = ?`,
			db.arg(run_ts),
			db.arg(p.next_run_at),
			db.arg(eff_status),
			db.arg(p.run.summary),
			db.arg(p.run.schedule_id),
			db.arg(p.profile_id),
		)
		return uerr
	})
	return ctx.out_id, err
}

list_schedule_runs :: proc(
	s: ^Store,
	profile_id: i64,
	schedule_id: i64 = 0,
	limit: int = 20,
	allocator := context.allocator,
) -> ([]model.Schedule_Run, db.Error) {
	if s == nil || s.conn == nil {
		return nil, db.make_error(.Closed, "store is closed")
	}
	eff_limit := clamp(limit, 1, 200)
	rows: []Schedule_Run_Row
	err: db.Error
	if schedule_id > 0 {
		rows, err = db.query(
			Schedule_Run_Row,
			s.conn,
			`SELECT id, profile_id, schedule_id, started_at, finished_at, status,
			        sources_checked, new_roles, new_sources, stale_flagged, summary, err_msg
			 FROM schedule_runs
			 WHERE profile_id = ? AND schedule_id = ?
			 ORDER BY started_at DESC, id DESC
			 LIMIT ?`,
			db.arg(profile_id),
			db.arg(schedule_id),
			db.arg(eff_limit),
			allocator = allocator,
		)
	} else {
		rows, err = db.query(
			Schedule_Run_Row,
			s.conn,
			`SELECT id, profile_id, schedule_id, started_at, finished_at, status,
			        sources_checked, new_roles, new_sources, stale_flagged, summary, err_msg
			 FROM schedule_runs
			 WHERE profile_id = ?
			 ORDER BY started_at DESC, id DESC
			 LIMIT ?`,
			db.arg(profile_id),
			db.arg(eff_limit),
			allocator = allocator,
		)
	}
	if !db.error_ok(err) || len(rows) == 0 {
		return nil, err
	}
	out := make([]model.Schedule_Run, len(rows), allocator)
	for r, i in rows {
		out[i] = model.Schedule_Run{
			id              = r.id,
			profile_id      = r.profile_id,
			schedule_id     = r.schedule_id,
			started_at      = r.started_at,
			finished_at     = r.finished_at,
			status          = r.status,
			sources_checked = r.sources_checked,
			new_roles       = r.new_roles,
			new_sources     = r.new_sources,
			stale_flagged   = r.stale_flagged,
			summary         = r.summary,
			err_msg         = r.err_msg,
		}
	}
	delete(rows, allocator)
	return out, {}
}

record_ai_action :: proc(
	s: ^Store,
	profile_id: i64,
	entry: model.AI_Action_Log,
) -> (i64, db.Error) {
	if s == nil || s.conn == nil {
		return 0, db.make_error(.Closed, "store is closed")
	}
	tool := strings.trim_space(entry.tool_name)
	if len(tool) == 0 {
		return 0, db.make_error(.Invalid_Arg, "tool_name is required")
	}
	status := entry.status if len(entry.status) > 0 else "ok"
	origin := entry.origin if len(entry.origin) > 0 else "direct"
	res, err := db.exec(
		s.conn,
		`INSERT INTO ai_action_log(profile_id, tool_name, target_kind, target_id, summary, status, origin, created_at)
		 VALUES(?, ?, ?, ?, ?, ?, ?, datetime('now'))`,
		db.arg(profile_id),
		db.arg(tool),
		db.arg(entry.target_kind),
		db.arg(entry.target_id),
		db.arg(entry.summary),
		db.arg(status),
		db.arg(origin),
	)
	if !db.error_ok(err) {
		return 0, err
	}
	return res.last_insert_rowid, {}
}

list_ai_actions :: proc(
	s: ^Store,
	profile_id: i64,
	limit: int = 25,
	allocator := context.allocator,
) -> ([]model.AI_Action_Log, db.Error) {
	if s == nil || s.conn == nil {
		return nil, db.make_error(.Closed, "store is closed")
	}
	eff_limit := clamp(limit, 1, 200)
	rows, err := db.query(
		AI_Action_Row,
		s.conn,
		`SELECT id, profile_id, tool_name, target_kind, target_id, summary, status, origin, created_at
		 FROM ai_action_log
		 WHERE profile_id = ?
		 ORDER BY id DESC
		 LIMIT ?`,
		db.arg(profile_id),
		db.arg(eff_limit),
		allocator = allocator,
	)
	if !db.error_ok(err) || len(rows) == 0 {
		return nil, err
	}
	out := make([]model.AI_Action_Log, len(rows), allocator)
	for r, i in rows {
		out[i] = model.AI_Action_Log{
			id          = r.id,
			profile_id  = r.profile_id,
			tool_name   = r.tool_name,
			target_kind = r.target_kind,
			target_id   = r.target_id,
			summary     = r.summary,
			status      = r.status,
			origin      = r.origin,
			created_at  = r.created_at,
		}
	}
	delete(rows, allocator)
	return out, {}
}
