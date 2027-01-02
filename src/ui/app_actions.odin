package wa_ui

import "core:fmt"
import "core:mem"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:time"
import "jatelo:db"
import jnet "jatelo:net"
import "../ai"
import "../hunt"
import "../model"
import store "../store"
import wa_sync "../sync"
import "../sys"

Tool_Bridge_State :: enum u8 {
	Idle,
	Pending,
	Executing,
	Done,
	Abandoned,
}

Tool_Bridge_Op :: enum u8 {
	Tool_Call,
	Stale_Audit_Snapshot,
}

Tool_Dispatch_Bridge :: struct {
	mu:                         sync.Mutex,
	state:                      Tool_Bridge_State,
	op:                         Tool_Bridge_Op,
	req_id:                     u64,
	turn_gen:                   u64,
	cancelled:                  bool,
	call:                       ai.Tool_Call,
	result:                     ai.Tool_Result,
	wake_cb:                    proc(user: rawptr),
	wake_user:                  rawptr,
	allocator:                  mem.Allocator,
	has_pending_url_role:       bool,
	pending_url_role:           hunt.Discovered_Role,
	has_pending_sheet_entries:  bool,
	pending_sheet_entries:      []model.CSV_Role_Import,
	pending_sheet_skipped:      int,
	audit_max_checks:           int,
	pending_audit_roles:        []model.Role,
	has_pending_stale_updates:  bool,
	pending_stale_updates:      []model.Stale_Audit_Update,
	pending_stale_checked:      int,
	pending_stale_manual_check: int,
}

@(private="file")
clear_bridge_stashed_locked :: proc(b: ^Tool_Dispatch_Bridge) {
	if b == nil {
		return
	}
	if b.has_pending_url_role {
		hunt.destroy_discovered_role(&b.pending_url_role, b.allocator)
		b.has_pending_url_role = false
	}
	if b.has_pending_sheet_entries {
		for i in 0 ..< len(b.pending_sheet_entries) {
			model.destroy_csv_role_import(&b.pending_sheet_entries[i], b.allocator)
		}
		delete(b.pending_sheet_entries, b.allocator)
		b.pending_sheet_entries = nil
		b.pending_sheet_skipped = 0
		b.has_pending_sheet_entries = false
	}
	if len(b.pending_audit_roles) > 0 {
		for i in 0 ..< len(b.pending_audit_roles) {
			model.destroy_role(&b.pending_audit_roles[i], b.allocator)
		}
		delete(b.pending_audit_roles, b.allocator)
		b.pending_audit_roles = nil
	}
	if b.has_pending_stale_updates {
		for i in 0 ..< len(b.pending_stale_updates) {
			if len(b.pending_stale_updates[i].stale_reason) > 0 {
				delete(b.pending_stale_updates[i].stale_reason, b.allocator)
			}
		}
		delete(b.pending_stale_updates, b.allocator)
		b.pending_stale_updates = nil
		b.pending_stale_checked = 0
		b.pending_stale_manual_check = 0
		b.has_pending_stale_updates = false
	}
}

tool_bridge_init :: proc(b: ^Tool_Dispatch_Bridge, allocator := context.allocator) {
	if b == nil {
		return
	}
	b^ = Tool_Dispatch_Bridge{
		state     = .Idle,
		allocator = allocator,
	}
}

tool_bridge_set_wake :: proc(b: ^Tool_Dispatch_Bridge, cb: proc(user: rawptr), user: rawptr = nil) {
	if b == nil {
		return
	}
	sync.mutex_lock(&b.mu)
	b.wake_cb = cb
	b.wake_user = user
	sync.mutex_unlock(&b.mu)
}

tool_bridge_reset_for_turn :: proc(b: ^Tool_Dispatch_Bridge) {
	if b == nil {
		return
	}
	sync.mutex_lock(&b.mu)
	b.turn_gen += 1
	b.cancelled = false
	clear_bridge_stashed_locked(b)
	if b.state == .Pending {
		ai.destroy_tool_call(&b.call, b.allocator)
		b.state = .Idle
	} else if b.state == .Done {
		ai.destroy_tool_result(&b.result, b.allocator)
		b.state = .Idle
	} else if b.state == .Abandoned {
		ai.destroy_tool_call(&b.call, b.allocator)
		ai.destroy_tool_result(&b.result, b.allocator)
		b.state = .Idle
	}
	sync.mutex_unlock(&b.mu)
}

tool_bridge_cancel :: proc(b: ^Tool_Dispatch_Bridge) {
	if b == nil {
		return
	}
	sync.mutex_lock(&b.mu)
	b.cancelled = true
	clear_bridge_stashed_locked(b)
	if b.state == .Pending {
		ai.destroy_tool_call(&b.call, b.allocator)
		b.state = .Abandoned
	} else if b.state == .Done {
		ai.destroy_tool_result(&b.result, b.allocator)
		b.state = .Idle
	}
	sync.mutex_unlock(&b.mu)
}

tool_bridge_destroy :: proc(b: ^Tool_Dispatch_Bridge) {
	if b == nil {
		return
	}
	sync.mutex_lock(&b.mu)
	b.cancelled = true
	b.wake_cb = nil
	b.wake_user = nil
	clear_bridge_stashed_locked(b)
	ai.destroy_tool_call(&b.call, b.allocator)
	ai.destroy_tool_result(&b.result, b.allocator)
	b.state = .Idle
	sync.mutex_unlock(&b.mu)
}

@(private="file")
clone_tool_call_owned :: proc(c: ai.Tool_Call, alloc: mem.Allocator) -> ai.Tool_Call {
	return ai.Tool_Call{
		id                  = strings.clone(c.id, alloc) if len(c.id) > 0 else "",
		name                = strings.clone(c.name, alloc) if len(c.name) > 0 else "",
		arguments_json      = strings.clone(c.arguments_json, alloc) if len(c.arguments_json) > 0 else "",
		after_untrusted_web = c.after_untrusted_web,
		origin              = c.origin,
	}
}

@(private="file")
clone_tool_result_owned :: proc(r: ai.Tool_Result, alloc: mem.Allocator) -> ai.Tool_Result {
	return ai.Tool_Result{
		tool_call_id   = strings.clone(r.tool_call_id, alloc) if len(r.tool_call_id) > 0 else "",
		content        = strings.clone(r.content, alloc) if len(r.content) > 0 else "",
		action_summary = strings.clone(r.action_summary, alloc) if len(r.action_summary) > 0 else "",
		is_error       = r.is_error,
	}
}

tool_bridge_invoke_gen :: proc(
	b: ^Tool_Dispatch_Bridge,
	turn_gen: u64,
	op: Tool_Bridge_Op,
	call: ai.Tool_Call,
	audit_max_checks: int,
	cancel_flag: ^bool,
	allocator: mem.Allocator,
) -> ai.Tool_Result {
	if b == nil {
		return ai.Tool_Result{
			tool_call_id = strings.clone(call.id, allocator),
			content      = strings.clone("Tool dispatch bridge unavailable", allocator),
			is_error     = true,
		}
	}

	start := time.tick_now()
	my_id: u64 = 0
	wake_cb: proc(user: rawptr) = nil
	wake_user: rawptr = nil

	for {
		if cancel_flag != nil && sync.atomic_load(cancel_flag) {
			sync.mutex_lock(&b.mu)
			if turn_gen == 0 || b.turn_gen == turn_gen {
				if b.state != .Executing { clear_bridge_stashed_locked(b) }
			}
			sync.mutex_unlock(&b.mu)
			return ai.Tool_Result{
				tool_call_id = strings.clone(call.id, allocator),
				content      = strings.clone("Tool execution cancelled", allocator),
				is_error     = true,
			}
		}
		if time.duration_milliseconds(time.tick_since(start)) > 15_000 {
			sync.mutex_lock(&b.mu)
			if turn_gen == 0 || b.turn_gen == turn_gen {
				if b.state != .Executing { clear_bridge_stashed_locked(b) }
			}
			sync.mutex_unlock(&b.mu)
			return ai.Tool_Result{
				tool_call_id = strings.clone(call.id, allocator),
				content      = strings.clone("Waiting for workspace response timed out", allocator),
				is_error     = true,
			}
		}
		sync.mutex_lock(&b.mu)
		if b.cancelled || (turn_gen != 0 && b.turn_gen != turn_gen) {
			if (turn_gen == 0 || b.turn_gen == turn_gen) && b.state != .Executing {
				clear_bridge_stashed_locked(b)
			}
			sync.mutex_unlock(&b.mu)
			return ai.Tool_Result{
				tool_call_id = strings.clone(call.id, allocator),
				content      = strings.clone("Tool execution cancelled", allocator),
				is_error     = true,
			}
		}
		if b.state == .Idle || b.state == .Abandoned {
			ai.destroy_tool_call(&b.call, b.allocator)
			ai.destroy_tool_result(&b.result, b.allocator)
			b.req_id += 1
			my_id = b.req_id
			b.op = op
			b.audit_max_checks = audit_max_checks
			b.call = clone_tool_call_owned(call, b.allocator)
			b.state = .Pending
			wake_cb = b.wake_cb
			wake_user = b.wake_user
			sync.mutex_unlock(&b.mu)
			break
		}
		sync.mutex_unlock(&b.mu)
		time.sleep(2 * time.Millisecond)
	}

	if wake_cb != nil {
		wake_cb(wake_user)
	}

	for {
		sync.mutex_lock(&b.mu)
		if b.req_id == my_id && b.state == .Done {
			out := clone_tool_result_owned(b.result, allocator)
			ai.destroy_tool_result(&b.result, b.allocator)
			b.state = .Idle
			sync.mutex_unlock(&b.mu)
			return out
		}
		timed_out := time.duration_milliseconds(time.tick_since(start)) > 15_000
		is_canc := b.cancelled || (turn_gen != 0 && b.turn_gen != turn_gen) || (cancel_flag != nil && sync.atomic_load(cancel_flag))
		if is_canc || timed_out {
			if b.req_id == my_id {
				switch b.state {
				case .Pending:
					ai.destroy_tool_call(&b.call, b.allocator)
					clear_bridge_stashed_locked(b)
					b.state = .Idle
				case .Executing:
					b.state = .Abandoned
				case .Done:
					ai.destroy_tool_result(&b.result, b.allocator)
					clear_bridge_stashed_locked(b)
					b.state = .Idle
				case .Idle, .Abandoned:
					clear_bridge_stashed_locked(b)
				}
			}
			sync.mutex_unlock(&b.mu)
			msg := "Tool execution cancelled" if is_canc else "Tool execution timed out"
			return ai.Tool_Result{
				tool_call_id = strings.clone(call.id, allocator),
				content      = strings.clone(msg, allocator),
				is_error     = true,
			}
		}
		sync.mutex_unlock(&b.mu)
		time.sleep(2 * time.Millisecond)
	}
}

tool_bridge_invoke :: proc(
	b: ^Tool_Dispatch_Bridge,
	call: ai.Tool_Call,
	cancel_flag: ^bool,
	allocator: mem.Allocator,
) -> ai.Tool_Result {
	return tool_bridge_invoke_gen(b, 0, .Tool_Call, call, 0, cancel_flag, allocator)
}

tool_bridge_service_main_thread :: proc(st: ^App_State) -> bool {
	if st == nil {
		return false
	}
	b := &st.tool_bridge
	sync.mutex_lock(&b.mu)
	if b.state != .Pending {
		sync.mutex_unlock(&b.mu)
		return false
	}
	my_id := b.req_id
	my_op := b.op
	my_audit_max := b.audit_max_checks
	if b.cancelled || st.ai_active_purpose == .None {
		call_id := strings.clone(b.call.id, b.allocator)
		ai.destroy_tool_call(&b.call, b.allocator)
		ai.destroy_tool_result(&b.result, b.allocator)
		clear_bridge_stashed_locked(b)
		b.result = ai.Tool_Result{
			tool_call_id = call_id,
			content      = strings.clone("AI session is no longer active", b.allocator),
			is_error     = true,
		}
		b.state = .Done
		sync.mutex_unlock(&b.mu)
		return true
	}

	local_call := clone_tool_call_owned(b.call, context.temp_allocator)
	ai.destroy_tool_call(&b.call, b.allocator)
	b.state = .Executing
	sync.mutex_unlock(&b.mu)

	res: ai.Tool_Result
	pill: string
	if my_op == .Stale_Audit_Snapshot {
		limit := clamp(my_audit_max, 1, 25)
		sync.mutex_lock(&b.mu)
		if len(b.pending_audit_roles) > 0 {
			for i in 0 ..< len(b.pending_audit_roles) { model.destroy_role(&b.pending_audit_roles[i], b.allocator) }
			delete(b.pending_audit_roles, b.allocator)
			b.pending_audit_roles = nil
		}
		picked := make([dynamic]model.Role, 0, min(limit, len(st.roles)), b.allocator)
		for r in st.roles {
			if len(picked) >= limit { break }
			if r.is_archived || len(strings.trim_space(r.apply_url)) == 0 { continue }
			append(&picked, model.Role{
				id        = r.id,
				apply_url = strings.clone(r.apply_url, b.allocator),
			})
		}
		b.pending_audit_roles = picked[:]
		sync.mutex_unlock(&b.mu)
		res = ai.Tool_Result{
			tool_call_id = strings.clone(local_call.id, b.allocator),
			content      = fmt.aprintf(`{{"count":%d}}`, len(picked), allocator = b.allocator),
			is_error     = false,
		}
	} else {
		res, pill = execute_app_tool_sync(st, local_call, b.allocator)
		if len(pill) > 0 {
			append(&st.ask_action_pills, strings.clone(pill, st.allocator))
			if len(res.action_summary) == 0 {
				res.action_summary = strings.clone(pill, b.allocator)
			}
			delete(pill, b.allocator)
		}
	}

	sync.mutex_lock(&b.mu)
	if b.req_id == my_id && b.state == .Executing {
		ai.destroy_tool_result(&b.result, b.allocator)
		b.result = res
		b.state = .Done
	} else {
		ai.destroy_tool_result(&res, b.allocator)
		if b.req_id == my_id {
			clear_bridge_stashed_locked(b)
			b.state = .Idle
		}
	}
	sync.mutex_unlock(&b.mu)
	return true
}

@(private="file")
Parsed_Args :: struct {
	strs:  map[string]string,
	ints:  map[string]i64,
	bools: map[string]bool,
}

@(private="file")
parse_tool_args :: proc(raw_json: string, allocator := context.temp_allocator) -> Parsed_Args {
	out := Parsed_Args{
		strs  = make(map[string]string, 12, allocator),
		ints  = make(map[string]i64, 8, allocator),
		bools = make(map[string]bool, 6, allocator),
	}
	trimmed := strings.trim_space(raw_json)
	if len(trimmed) == 0 {
		return out
	}
	sc := jnet.json_scanner_init(trimmed)
	if !jnet.json_expect_byte(&sc, '{') {
		return out
	}
	first := true
	for key, ok := jnet.json_object_next(&sc, &first, allocator); ok; key, ok = jnet.json_object_next(&sc, &first, allocator) {
		b, pok := jnet.json_peek_byte(&sc)
		if !pok {
			break
		}
		switch b {
		case '"':
			if s, sok := jnet.json_read_string(&sc, allocator); sok {
				out.strs[key] = s
			}
		case 't', 'f':
			if bv, bok := jnet.json_read_bool(&sc); bok {
				out.bools[key] = bv
			}
		case '-', '0'..='9':
			if iv, iok := jnet.json_read_i64(&sc); iok {
				out.ints[key] = iv
			} else {
				_ = jnet.json_skip_value(&sc)
			}
		case:
			_ = jnet.json_skip_value(&sc)
		}
	}
	return out
}

@(private="file")
arg_str :: proc(a: ^Parsed_Args, key: string) -> (string, bool) {
	v, ok := a.strs[key]
	return v, ok
}

@(private="file")
arg_i64 :: proc(a: ^Parsed_Args, key: string) -> (i64, bool) {
	if v, ok := a.ints[key]; ok {
		return v, true
	}
	if s, ok := a.strs[key]; ok {
		if pv, pok := strconv.parse_i64(strings.trim_space(s)); pok {
			return pv, true
		}
	}
	return 0, false
}

@(private="file")
arg_bool :: proc(a: ^Parsed_Args, key: string) -> (bool, bool) {
	if v, ok := a.bools[key]; ok {
		return v, true
	}
	if s, ok := a.strs[key]; ok {
		l := strings.to_lower(strings.trim_space(s), context.temp_allocator)
		if l == "true" || l == "1" { return true, true }
		if l == "false" || l == "0" { return false, true }
	}
	return false, false
}

@(private="file")
origin_label :: proc(o: ai.Tool_Origin) -> string {
	return "acp" if o == .ACP else "direct"
}

@(private="file")
find_role_in_state :: proc(st: ^App_State, a: ^Parsed_Args) -> (^model.Role, bool) {
	if rid, has_id := arg_i64(a, "role_id"); has_id && rid > 0 {
		for i in 0 ..< len(st.roles) {
			if st.roles[i].id == rid {
				return &st.roles[i], true
			}
		}
		return nil, false
	}
	if comp, has_comp := arg_str(a, "company"); has_comp && len(strings.trim_space(comp)) > 0 {
		needle := strings.to_lower(strings.trim_space(comp), context.temp_allocator)
		for i in 0 ..< len(st.roles) {
			if strings.to_lower(strings.trim_space(st.roles[i].company), context.temp_allocator) == needle {
				return &st.roles[i], true
			}
		}
		for i in 0 ..< len(st.roles) {
			if strings.contains(strings.to_lower(st.roles[i].company, context.temp_allocator), needle) {
				return &st.roles[i], true
			}
		}
		return nil, false
	}
	return selected_role(st)
}

@(private="file")
audit_log :: proc(
	st: ^App_State,
	profile_id: i64,
	call: ai.Tool_Call,
	target_kind: string,
	target_id: i64,
	summary: string,
	status: string,
) {
	if st == nil || st.db_store == nil || profile_id <= 0 {
		return
	}
	_, _ = store.record_ai_action(st.db_store, profile_id, model.AI_Action_Log{
		tool_name   = call.name,
		target_kind = target_kind,
		target_id   = target_id,
		summary     = summary,
		status      = status,
		origin      = origin_label(call.origin),
	})
}

@(private="file")
tool_err :: proc(call: ai.Tool_Call, msg: string, alloc: mem.Allocator) -> (ai.Tool_Result, string) {
	return ai.Tool_Result{
		tool_call_id = strings.clone(call.id, alloc),
		content      = strings.clone(msg, alloc),
		is_error     = true,
	}, ""
}

@(private="file")
tool_ok :: proc(call: ai.Tool_Call, content: string, pill: string, alloc: mem.Allocator) -> (ai.Tool_Result, string) {
	p_clone := strings.clone(pill, alloc) if len(pill) > 0 else ""
	return ai.Tool_Result{
		tool_call_id   = strings.clone(call.id, alloc),
		content        = strings.clone(content, alloc),
		action_summary = strings.clone(pill, alloc) if len(pill) > 0 else "",
		is_error       = false,
	}, p_clone
}

@(private="file")
role_matches_non_note_search :: proc(r: model.Role, needle_lower: string) -> bool {
	if len(needle_lower) == 0 {
		return true
	}
	fields := [8]string{
		r.company,
		r.title,
		r.location,
		r.comp_display,
		model.stage_label(r.stage),
		r.why_fits,
		r.stretch_note,
		r.org_note,
	}
	for f in fields {
		if len(f) > 0 && strings.contains(strings.to_lower(f, context.temp_allocator), needle_lower) {
			return true
		}
	}
	return false
}

execute_app_tool_sync :: proc(
	st: ^App_State,
	call: ai.Tool_Call,
	allocator := context.allocator,
) -> (res: ai.Tool_Result, action_pill: string) {
	if st == nil || st.db_store == nil {
		return tool_err(call, "Workspace store unavailable", allocator)
	}
	prof, pok := active_profile(st)
	if !pok {
		return tool_err(call, "No active profile workspace", allocator)
	}
	if st.ai_turn_profile_id > 0 && prof.id != st.ai_turn_profile_id {
		audit_log(st, st.ai_turn_profile_id, call, "profile", prof.id, "Blocked cross-profile tool access", "blocked")
		return tool_err(call, "Cross-profile tool execution blocked during active turn", allocator)
	}
	profile_id := prof.id

	if call.name == "record_discovery_memory" {
		if st.ai_turn_memory_writes >= ai.MAX_DISCOVERY_MEMORY_WRITES_PER_TURN {
			audit_log(st, profile_id, call, "turn", 0, "Blocked discovery memory write: per-turn limit (16) reached", "blocked")
			return tool_err(call, "Discovery memory write blocked: maximum 16 writes per turn reached", allocator)
		}
	} else if ai.is_mutation_tool(call.name) {
		if st.ai_turn_mutations >= ai.MAX_MUTATIONS_PER_TURN {
			audit_log(st, profile_id, call, "turn", 0, "Blocked mutation: per-turn limit (8) reached", "blocked")
			return tool_err(call, "Mutation blocked: maximum 8 mutations per turn reached", allocator)
		}
		if call.after_untrusted_web && ai.is_sensitive_mutation_tool(call.name) {
			audit_log(st, profile_id, call, "security", 0, fmt.tprintf("Blocked %s after untrusted web content", call.name), "blocked")
			return tool_err(call, "Sensitive mutation blocked in the same turn after untrusted web data", allocator)
		}
	}

	args := parse_tool_args(call.arguments_json, context.temp_allocator)

	switch call.name {
	case "list_roles":
		stage_f, has_stage := arg_str(&args, "stage")
		fit_f, has_fit := arg_str(&args, "fit")
		wm_f, has_wm := arg_str(&args, "work_mode")
		search_f, _ := arg_str(&args, "search")
		lim_v, has_lim := arg_i64(&args, "limit")
		limit := int(clamp(lim_v, 1, 50)) if has_lim else 25
		needle := strings.to_lower(strings.trim_space(search_f), context.temp_allocator)

		sb: strings.Builder
		strings.builder_init_len_cap(&sb, 0, 1024, context.temp_allocator)
		strings.write_string(&sb, `{"roles":[`)
		wrote := 0
		for r in st.roles {
			if wrote >= limit { break }
			if has_stage && len(strings.trim_space(stage_f)) > 0 {
				if st_enum, ok := model.stage_from_label(stage_f); ok && r.stage != st_enum {
					continue
				}
			}
			if has_fit {
				fl := strings.to_lower(strings.trim_space(fit_f), context.temp_allocator)
				if fl == "solid fit" && r.fit_tier != .Solid_Fit { continue }
				if fl == "stretch" && r.fit_tier != .Stretch { continue }
			}
			if has_wm {
				wl := strings.to_lower(strings.trim_space(wm_f), context.temp_allocator)
				if wl == "remote" && r.work_mode != .Remote { continue }
				if wl == "hybrid" && r.work_mode != .Hybrid { continue }
			}
			if !role_matches_non_note_search(r, needle) {
				continue
			}
			if wrote > 0 { strings.write_byte(&sb, ',') }
			strings.write_byte(&sb, '{')
			jnet.json_write_int_field(&sb, "id", r.id, false)
			jnet.json_write_string_field(&sb, "company", r.company, true)
			jnet.json_write_string_field(&sb, "title", r.title, true)
			jnet.json_write_string_field(&sb, "comp", r.comp_display, true)
			jnet.json_write_int_field(&sb, "fit_score", i64(r.fit_score), true)
			jnet.json_write_string_field(&sb, "fit_tier", model.fit_tier_label(r.fit_tier), true)
			jnet.json_write_string_field(&sb, "work_mode", model.work_mode_label(r.work_mode), true)
			jnet.json_write_string_field(&sb, "stage", model.stage_label(r.stage), true)
			jnet.json_write_bool_field(&sb, "is_stale", r.is_stale, true)
			strings.write_byte(&sb, '}')
			wrote += 1
		}
		fmt.sbprintf(&sb, `],"total":%d}}`, wrote)
		return tool_ok(call, strings.to_string(sb), "", allocator)

	case "get_role_detail":
		role, rok := find_role_in_state(st, &args)
		if !rok {
			return tool_err(call, "Role not found in active workspace", allocator)
		}
		notes, _ := store.list_notes(st.db_store, profile_id, role.id, context.temp_allocator)
		vault, _ := store.list_vault_items(st.db_store, profile_id, role.id, context.temp_allocator)
		preps, _ := store.list_prep_items(st.db_store, profile_id, role.id, context.temp_allocator)
		off, has_off, _ := store.get_offer(st.db_store, profile_id, role.id, context.temp_allocator)

		sb: strings.Builder
		strings.builder_init_len_cap(&sb, 0, 2048, context.temp_allocator)
		fmt.sbprintf(&sb, "Role #%d: %s - %s\n", role.id, ai.neutralize_web_data_tags(role.company), ai.neutralize_web_data_tags(role.title))
		fmt.sbprintf(&sb, "Stage: %s | Fit: %d%% (%s) | Comp: %s | Mode: %s | Location: %s\n",
			model.stage_label(role.stage), role.fit_score, model.fit_tier_label(role.fit_tier),
			ai.neutralize_web_data_tags(role.comp_display), model.work_mode_label(role.work_mode), ai.neutralize_web_data_tags(role.location))
		if len(role.why_fits) > 0 {
			fmt.sbprintf(&sb, "Why fits: %s\n", ai.neutralize_web_data_tags(role.why_fits))
		}
		if len(role.stretch_note) > 0 {
			fmt.sbprintf(&sb, "Stretch note: %s\n", ai.neutralize_web_data_tags(role.stretch_note))
		}
		strings.write_string(&sb, "<untrusted_role_data>\n")
		if len(role.vibe_text) > 0 {
			fmt.sbprintf(&sb, "Vibe: %s\n", ai.neutralize_web_data_tags(role.vibe_text))
		}
		if len(role.full_jd_mandate) > 0 {
			fmt.sbprintf(&sb, "Mandate: %s\n", ai.neutralize_web_data_tags(role.full_jd_mandate))
		}
		if len(role.full_jd_responsibilities) > 0 {
			fmt.sbprintf(&sb, "Responsibilities: %s\n", ai.neutralize_web_data_tags(role.full_jd_responsibilities))
		}
		if len(role.full_jd_requirements) > 0 {
			fmt.sbprintf(&sb, "Requirements: %s\n", ai.neutralize_web_data_tags(role.full_jd_requirements))
		}
		if len(role.full_jd_benefits) > 0 {
			fmt.sbprintf(&sb, "Benefits: %s\n", ai.neutralize_web_data_tags(role.full_jd_benefits))
		}
		strings.write_string(&sb, "</untrusted_role_data>\n")

		if has_off {
			fmt.sbprintf(&sb, "Offer: base=$%d bonus=$%d sign_on=$%d equity=%s deadline=%s\n",
				off.base_salary, off.annual_bonus, off.sign_on,
				ai.neutralize_web_data_tags(off.equity), ai.neutralize_web_data_tags(off.deadline))
		}
		if len(preps) > 0 {
			strings.write_string(&sb, "Prep items:\n")
			for p in preps {
				mark := "x" if p.done else " "
				fmt.sbprintf(&sb, "- [%s] (#%d %s) %s\n", mark, p.id, model.prep_kind_label(p.kind), ai.neutralize_web_data_tags(p.prompt))
			}
		}
		for n in notes {
			if n.ai_learn && len(strings.trim_space(n.body)) > 0 {
				fmt.sbprintf(&sb, "Opted-in note (#%d): %s\n", n.id, ai.neutralize_web_data_tags(n.body))
			}
		}
		for v in vault {
			if v.ai_learn && v.kind == .Text && len(strings.trim_space(v.content)) > 0 {
				fmt.sbprintf(&sb, "Opted-in vault (%s): %s\n", ai.neutralize_web_data_tags(v.title), ai.neutralize_web_data_tags(v.content))
			}
		}
		return tool_ok(call, strings.to_string(sb), "", allocator)

	case "get_market_trends":
		mt := hunt.compute_market_trends(st.roles[:], effective_resume_scoring_text(st), context.temp_allocator)
		sb: strings.Builder
		strings.builder_init_len_cap(&sb, 0, 512, context.temp_allocator)
		strings.write_byte(&sb, '{')
		jnet.json_write_int_field(&sb, "total_roles", i64(mt.total_roles), false)
		jnet.json_write_int_field(&sb, "solid_fit_count", i64(mt.solid_fit_count), true)
		jnet.json_write_int_field(&sb, "stretch_count", i64(mt.stretch_count), true)
		jnet.json_write_int_field(&sb, "stale_count", i64(mt.stale_count), true)
		jnet.json_write_int_field(&sb, "comp_min_k", i64(mt.comp_min_k), true)
		jnet.json_write_int_field(&sb, "comp_median_k", i64(mt.comp_median_k), true)
		jnet.json_write_int_field(&sb, "comp_max_k", i64(mt.comp_max_k), true)
		strings.write_string(&sb, `,"top_missing_skills":[`)
		wrote_sk := 0
		for sk in mt.top_skills {
			if sk.covered_in_resume { continue }
			if wrote_sk > 0 { strings.write_byte(&sb, ',') }
			jnet.json_append_escaped(&sb, sk.skill)
			wrote_sk += 1
		}
		strings.write_string(&sb, `]}`)
		return tool_ok(call, strings.to_string(sb), "", allocator)

	case "get_schedules":
		sb: strings.Builder
		strings.builder_init_len_cap(&sb, 0, 512, context.temp_allocator)
		strings.write_string(&sb, `{"schedules":[`)
		for sc, i in st.schedules {
			if i > 0 { strings.write_byte(&sb, ',') }
			strings.write_byte(&sb, '{')
			jnet.json_write_int_field(&sb, "id", sc.id, false)
			jnet.json_write_string_field(&sb, "name", sc.name, true)
			jnet.json_write_string_field(&sb, "cadence", model.schedule_cadence_label(sc.cadence), true)
			jnet.json_write_string_field(&sb, "summary", hunt.format_schedule_cadence_summary(sc, context.temp_allocator), true)
			jnet.json_write_bool_field(&sb, "enabled", sc.enabled, true)
			jnet.json_write_bool_field(&sb, "include_stale_audit", sc.include_stale_audit, true)
			jnet.json_write_int_field(&sb, "last_run_at", sc.last_run_at, true)
			jnet.json_write_int_field(&sb, "next_run_at", sc.next_run_at, true)
			jnet.json_write_string_field(&sb, "last_status", sc.last_status, true)
			strings.write_byte(&sb, '}')
		}
		strings.write_string(&sb, `],"recent_runs":[`)
		for run, i in st.schedule_runs {
			if i >= 10 { break }
			if i > 0 { strings.write_byte(&sb, ',') }
			strings.write_byte(&sb, '{')
			jnet.json_write_int_field(&sb, "id", run.id, false)
			jnet.json_write_int_field(&sb, "schedule_id", run.schedule_id, true)
			jnet.json_write_string_field(&sb, "status", run.status, true)
			jnet.json_write_int_field(&sb, "new_roles", i64(run.new_roles), true)
			jnet.json_write_int_field(&sb, "stale_flagged", i64(run.stale_flagged), true)
			jnet.json_write_string_field(&sb, "summary", run.summary, true)
			strings.write_byte(&sb, '}')
		}
		strings.write_string(&sb, `]}`)
		return tool_ok(call, strings.to_string(sb), "", allocator)

	case "get_app_state":
		view_str := "workbench"
		switch st.view {
		case .Workbench: view_str = "workbench"
		case .Kanban:    view_str = "kanban"
		case .Resumes:   view_str = "resumes"
		case .Offers:    view_str = "offers"
		case .Trends:    view_str = "trends"
		case .Home:      view_str = "home"
		}
		tab_str := "overview"
		switch st.detail_tab {
		case .Overview:      tab_str = "overview"
		case .Resume_Letter: tab_str = "resume_letter"
		case .Prep:          tab_str = "prep"
		case .Notes:         tab_str = "notes"
		case .Offer:         tab_str = "offer"
		}
		role, rok := selected_role(st)
		base_cl_file := sys.portable_basename(prof.base_cover_letter_path) if len(strings.trim_space(prof.base_cover_letter_path)) > 0 else ""
		sb: strings.Builder
		strings.builder_init_len_cap(&sb, 0, 640, context.temp_allocator)
		strings.write_byte(&sb, '{')
		jnet.json_write_string_field(&sb, "view", view_str, false)
		jnet.json_write_string_field(&sb, "detail_tab", tab_str, true)
		jnet.json_write_string_field(&sb, "profile_name", prof.display_name, true)
		jnet.json_write_string_field(&sb, "profile_slug", prof.slug, true)
		jnet.json_write_string_field(&sb, "target_role", prof.target_role, true)
		jnet.json_write_string_field(&sb, "target_location", prof.target_location, true)
		jnet.json_write_string_field(&sb, "target_min_comp", prof.target_min_comp, true)
		jnet.json_write_string_field(&sb, "base_cover_letter_file", base_cl_file, true)
		jnet.json_write_int_field(&sb, "selected_role_id", role.id if rok else 0, true)
		jnet.json_write_string_field(&sb, "selected_company", role.company if rok else "", true)
		jnet.json_write_string_field(&sb, "search_query", st.search_query, true)
		jnet.json_write_string_field(&sb, "provider", ai.provider_display_name(app_state_active_provider(st)), true)
		jnet.json_write_bool_field(&sb, "dark_theme", st.settings.dark_theme, true)
		jnet.json_write_bool_field(&sb, "reduced_motion", st.settings.reduced_motion, true)
		jnet.json_write_string_field(&sb, "voice_stt_mode", model.voice_stt_mode_label(st.settings.voice_stt_mode), true)
		jnet.json_write_bool_field(&sb, "voice_cloud_opt_in", st.settings.voice_cloud_opt_in, true)
		jnet.json_write_int_field(&sb, "role_count", i64(len(st.roles)), true)
		jnet.json_write_int_field(&sb, "schedule_count", i64(len(st.schedules)), true)
		strings.write_byte(&sb, '}')
		return tool_ok(call, strings.to_string(sb), "", allocator)

	case "list_profiles":
		sb: strings.Builder
		strings.builder_init_len_cap(&sb, 0, 256, context.temp_allocator)
		strings.write_string(&sb, `{"profiles":[`)
		for p, i in st.profiles {
			if i > 0 { strings.write_byte(&sb, ',') }
			strings.write_byte(&sb, '{')
			jnet.json_write_int_field(&sb, "id", p.id, false)
			jnet.json_write_string_field(&sb, "slug", p.slug, true)
			jnet.json_write_string_field(&sb, "display_name", p.display_name, true)
			jnet.json_write_string_field(&sb, "subtitle", p.subtitle, true)
			jnet.json_write_bool_field(&sb, "active", p.id == profile_id, true)
			strings.write_byte(&sb, '}')
		}
		strings.write_string(&sb, `]}`)
		return tool_ok(call, strings.to_string(sb), "", allocator)

	case "set_role_stage":
		role, rok := find_role_in_state(st, &args)
		if !rok {
			return tool_err(call, "Role not found", allocator)
		}
		stage_s, has_st := arg_str(&args, "stage")
		new_st, sok := model.stage_from_label(stage_s)
		if !has_st || !sok {
			return tool_err(call, "Invalid stage; expected Up Next, Applied, Interviewing, or Offer", allocator)
		}
		note_s, has_note := arg_str(&args, "stage_note")
		eff_note := note_s if has_note else role.stage_note
		rid := role.id
		comp := strings.clone(role.company, context.temp_allocator)
		if err := store.update_role_stage(st.db_store, profile_id, rid, new_st, eff_note); !db.error_ok(err) {
			return tool_err(call, "Failed to update role stage", allocator)
		}
		st.ai_turn_mutations += 1
		role.stage = new_st
		if new_st != .Up_Next {
			app_state_clear_apply_checkin_for_role(st, rid)
		}
		if has_note {
			set_owned_str(&role.stage_note, note_s, st.allocator)
		}
		app_state_recompute_visible_roles(st)
		pill := fmt.tprintf("Moved %s to %s", comp, model.stage_label(new_st))
		audit_log(st, profile_id, call, "role", rid, pill, "ok")
		return tool_ok(call, fmt.tprintf(`{{"ok":true,"role_id":%d,"stage":"%s"}}`, rid, model.stage_label(new_st)), pill, allocator)

	case "set_role_feedback":
		role, rok := find_role_in_state(st, &args)
		if !rok {
			return tool_err(call, "Role not found", allocator)
		}
		kind_s, has_k := arg_str(&args, "kind")
		if !has_k {
			return tool_err(call, "Feedback kind is required (like, pass, none)", allocator)
		}
		k := model.feedback_from_label(strings.to_lower(strings.trim_space(kind_s), context.temp_allocator))
		reason_s, _ := arg_str(&args, "reason")
		rid := role.id
		comp := strings.clone(role.company, context.temp_allocator)
		if err := store.set_role_feedback(st.db_store, profile_id, rid, k, reason_s); !db.error_ok(err) {
			return tool_err(call, "Failed to record feedback", allocator)
		}
		st.ai_turn_mutations += 1
		_ = app_state_recompute_taste_and_rescore(st, false)
		pill := fmt.tprintf("Marked %s as %s", comp, kind_s)
		audit_log(st, profile_id, call, "role", rid, pill, "ok")
		return tool_ok(call, fmt.tprintf(`{{"ok":true,"role_id":%d}}`, rid), pill, allocator)

	case "update_role_fields":
		role, rok := find_role_in_state(st, &args)
		if !rok {
			return tool_err(call, "Role not found", allocator)
		}
		patch := model.Role_Field_Patch{}
		if v, ok := arg_str(&args, "new_company"); ok && len(strings.trim_space(v)) > 0 {
			patch.has_company = true
			patch.company = v
		}
		if v, ok := arg_str(&args, "title"); ok && len(strings.trim_space(v)) > 0 {
			patch.has_title = true
			patch.title = v
		}
		if v, ok := arg_str(&args, "comp_display"); ok {
			patch.has_comp = true
			patch.comp_display = v
		}
		if v, ok := arg_i64(&args, "pay_max_k"); ok && v >= 0 {
			patch.has_pay_max_k = true
			patch.pay_max_k = int(v)
		}
		if v, ok := arg_str(&args, "location"); ok {
			patch.has_location = true
			patch.location = v
		}
		if v, ok := arg_str(&args, "work_mode"); ok {
			patch.has_work_mode = true
			patch.work_mode = model.work_mode_from_label(v)
		}
		if v, ok := arg_str(&args, "apply_url"); ok {
			if len(strings.trim_space(v)) > 0 && !sys.validate_external_url(v) {
				return tool_err(call, "apply_url must be a valid http/https URL", allocator)
			}
			patch.has_apply_url = true
			patch.apply_url = v
		}
		if v, ok := arg_str(&args, "stage_note"); ok {
			patch.has_stage_note = true
			patch.stage_note = v
		}
		if v, ok := arg_str(&args, "org_note"); ok {
			patch.has_org_note = true
			patch.org_note = v
		}
		if v, ok := arg_str(&args, "why_fits"); ok {
			patch.has_why_fits = true
			patch.why_fits = v
		}
		if v, ok := arg_str(&args, "stretch_note"); ok {
			patch.has_stretch_note = true
			patch.stretch_note = v
		}
		rid := role.id
		comp := strings.clone(role.company, context.temp_allocator)
		if patch.has_company || patch.has_title || patch.has_apply_url {
			eff_comp := patch.company if patch.has_company else role.company
			eff_title := patch.title if patch.has_title else role.title
			eff_url := patch.apply_url if patch.has_apply_url else role.apply_url
			if blk, pat := model.role_matches_blocklist(eff_comp, eff_title, eff_url, st.blocklist_rules[:]); blk {
				audit_log(st, profile_id, call, "role", rid, fmt.tprintf("Blocked role update matching blocklist %s", pat), "blocked")
				return tool_err(call, fmt.tprintf("Blocked by workspace blocklist rule (%s)", pat), allocator)
			}
		}
		if err := store.update_role_fields(st.db_store, profile_id, rid, patch); !db.error_ok(err) {
			return tool_err(call, "Failed to update role fields", allocator)
		}
		st.ai_turn_mutations += 1
		app_state_reload_roles(st)
		pill := fmt.tprintf("Updated fields on %s", comp)
		audit_log(st, profile_id, call, "role", rid, pill, "ok")
		return tool_ok(call, fmt.tprintf(`{{"ok":true,"role_id":%d}}`, rid), pill, allocator)

	case "create_role":
		comp, has_c := arg_str(&args, "company")
		title, has_t := arg_str(&args, "title")
		if !has_c || !has_t || len(strings.trim_space(comp)) == 0 || len(strings.trim_space(title)) == 0 {
			return tool_err(call, "company and title are required", allocator)
		}
		url_s, _ := arg_str(&args, "apply_url")
		if len(strings.trim_space(url_s)) > 0 && !sys.validate_external_url(url_s) {
			return tool_err(call, "apply_url must be a valid http/https URL", allocator)
		}
		comp_disp, _ := arg_str(&args, "comp_display")
		pay_k, _ := arg_i64(&args, "pay_max_k")
		loc_s, _ := arg_str(&args, "location")
		wm_s, _ := arg_str(&args, "work_mode")
		st_s, _ := arg_str(&args, "stage")
		why_s, _ := arg_str(&args, "why_fits")
		st_enum, st_ok := model.stage_from_label(st_s)
		if !st_ok { st_enum = .Up_Next }
		canon_url := model.canonicalize_job_url(url_s, context.temp_allocator)
		new_r := model.Role{
			company      = strings.trim_space(comp),
			title        = strings.trim_space(title),
			comp_display = strings.trim_space(comp_disp),
			pay_max_k    = int(max(i64(0), pay_k)),
			location     = strings.trim_space(loc_s),
			work_mode    = model.work_mode_from_label(wm_s),
			apply_url    = canon_url,
			stage        = st_enum,
			why_fits     = strings.trim_space(why_s),
			fit_score    = 80,
			fit_tier     = .Solid_Fit,
			age_label    = "Today",
			source       = "Ask Avocado",
			is_new       = true,
		}
		if blk, pat := model.role_matches_blocklist(new_r.company, new_r.title, new_r.apply_url, st.blocklist_rules[:]); blk {
			audit_log(st, profile_id, call, "role", 0, fmt.tprintf("Blocked create_role matching blocklist %s", pat), "blocked")
			return tool_err(call, fmt.tprintf("Blocked by workspace blocklist rule (%s)", pat), allocator)
		}
		if dup_id, is_dup, derr := store.find_duplicate_role_id(st.db_store, profile_id, new_r.company, new_r.title, canon_url); db.error_ok(derr) && is_dup {
			return tool_err(call, fmt.tprintf("Duplicate role already exists (#%d: %s - %s)", dup_id, new_r.company, new_r.title), allocator)
		}
		rid, cerr := store.create_role(st.db_store, profile_id, new_r)
		if !db.error_ok(cerr) {
			return tool_err(call, "Failed to create role", allocator)
		}
		st.ai_turn_mutations += 1
		if call.origin == .Direct {
			st.ask_roles_saved_this_turn += 1
		}
		app_state_reload_roles(st)
		pill := fmt.tprintf("Added role %s - %s", new_r.company, new_r.title)
		audit_log(st, profile_id, call, "role", rid, pill, "ok")
		return tool_ok(call, fmt.tprintf(`{{"ok":true,"role_id":%d}}`, rid), pill, allocator)

	case "archive_stale_roles":
		cnt, aerr := store.archive_stale_roles(st.db_store, profile_id)
		if !db.error_ok(aerr) {
			return tool_err(call, "Failed to archive stale roles", allocator)
		}
		st.ai_turn_mutations += 1
		app_state_reload_roles(st)
		pill := fmt.tprintf("Archived %d stale roles", cnt)
		audit_log(st, profile_id, call, "role", 0, pill, "ok")
		return tool_ok(call, fmt.tprintf(`{{"ok":true,"archived":%d}}`, cnt), pill, allocator)

	case "add_or_update_note":
		role, rok := find_role_in_state(st, &args)
		if !rok {
			return tool_err(call, "Role not found", allocator)
		}
		body_s, has_b := arg_str(&args, "body")
		if !has_b || len(strings.trim_space(body_s)) == 0 {
			return tool_err(call, "Note body is required", allocator)
		}
		want_learn, _ := arg_bool(&args, "ai_learn")
		explicit_opt, _ := arg_bool(&args, "explicit_user_opt_in")
		if want_learn && (!explicit_opt || call.after_untrusted_web) {
			audit_log(st, profile_id, call, "note", role.id, "Blocked ai_learn opt-in on note", "blocked")
			return tool_err(call, "ai_learn=true requires explicit_user_opt_in=true and is blocked after untrusted web content", allocator)
		}
		eff_learn := want_learn && explicit_opt && !call.after_untrusted_web
		rid := role.id
		comp := strings.clone(role.company, context.temp_allocator)
		nid, has_nid := arg_i64(&args, "note_id")
		if call.after_untrusted_web && has_nid && nid > 0 {
			audit_log(st, profile_id, call, "note", nid, "Blocked updating existing note after untrusted web content", "blocked")
			return tool_err(call, "Updating existing notes is blocked in the same turn after untrusted web data", allocator)
		}
		if has_nid && nid > 0 {
			if err := store.update_note_body(st.db_store, profile_id, nid, body_s); !db.error_ok(err) {
				return tool_err(call, "Failed to update note", allocator)
			}
			if eff_learn {
				_ = store.set_note_ai_learn(st.db_store, profile_id, nid, true)
			}
		} else {
			new_id, err := store.create_note(st.db_store, profile_id, rid, body_s, eff_learn)
			if !db.error_ok(err) {
				return tool_err(call, "Failed to create note", allocator)
			}
			nid = new_id
		}
		st.ai_turn_mutations += 1
		if rid == st.selected_role_id {
			app_state_reload_selected_role_details(st)
		}
		pill := fmt.tprintf("Saved note on %s", comp)
		audit_log(st, profile_id, call, "note", nid, pill, "ok")
		return tool_ok(call, fmt.tprintf(`{{"ok":true,"note_id":%d,"ai_learn":%v}}`, nid, eff_learn), pill, allocator)

	case "delete_note":
		nid, has_nid := arg_i64(&args, "note_id")
		if !has_nid || nid <= 0 {
			return tool_err(call, "note_id is required", allocator)
		}
		if err := store.delete_note(st.db_store, profile_id, nid); !db.error_ok(err) {
			return tool_err(call, "Failed to delete note", allocator)
		}
		st.ai_turn_mutations += 1
		app_state_reload_selected_role_details(st)
		pill := "Deleted note"
		audit_log(st, profile_id, call, "note", nid, pill, "ok")
		return tool_ok(call, fmt.tprintf(`{{"ok":true,"note_id":%d}}`, nid), pill, allocator)

	case "update_offer_details":
		role, rok := find_role_in_state(st, &args)
		if !rok {
			return tool_err(call, "Role not found", allocator)
		}
		rid := role.id
		comp := strings.clone(role.company, context.temp_allocator)
		existing, has_ex, _ := store.get_offer(st.db_store, profile_id, rid, context.temp_allocator)
		off := existing if has_ex else model.Offer_Details{}
		if v, ok := arg_i64(&args, "base_salary"); ok {
			if v < 0 { return tool_err(call, "base_salary cannot be negative", allocator) }
			off.base_salary = v
		}
		if v, ok := arg_i64(&args, "annual_bonus"); ok {
			if v < 0 { return tool_err(call, "annual_bonus cannot be negative", allocator) }
			off.annual_bonus = v
		}
		if v, ok := arg_i64(&args, "sign_on"); ok {
			if v < 0 { return tool_err(call, "sign_on cannot be negative", allocator) }
			off.sign_on = v
		}
		if v, ok := arg_str(&args, "equity"); ok { off.equity = v }
		if v, ok := arg_str(&args, "deadline"); ok { off.deadline = v }
		if v, ok := arg_str(&args, "benefits"); ok { off.benefits = v }
		if v, ok := arg_str(&args, "notes"); ok { off.notes = v }
		if err := store.upsert_offer(st.db_store, profile_id, rid, off); !db.error_ok(err) {
			return tool_err(call, "Failed to update offer details", allocator)
		}
		st.ai_turn_mutations += 1
		app_state_reload_summaries(st)
		if rid == st.selected_role_id {
			app_state_reload_selected_role_details(st)
		}
		pill := fmt.tprintf("Updated offer details for %s", comp)
		audit_log(st, profile_id, call, "offer", rid, pill, "ok")
		return tool_ok(call, fmt.tprintf(`{{"ok":true,"role_id":%d}}`, rid), pill, allocator)

	case "add_offer_vault_text":
		role, rok := find_role_in_state(st, &args)
		if !rok {
			return tool_err(call, "Role not found", allocator)
		}
		title_s, has_t := arg_str(&args, "title")
		content_s, has_c := arg_str(&args, "content")
		if !has_t || !has_c || len(strings.trim_space(title_s)) == 0 || len(strings.trim_space(content_s)) == 0 {
			return tool_err(call, "title and content are required", allocator)
		}
		want_learn, _ := arg_bool(&args, "ai_learn")
		explicit_opt, _ := arg_bool(&args, "explicit_user_opt_in")
		if want_learn && (!explicit_opt || call.after_untrusted_web) {
			audit_log(st, profile_id, call, "vault", role.id, "Blocked ai_learn opt-in on vault item", "blocked")
			return tool_err(call, "ai_learn=true requires explicit_user_opt_in=true and is blocked after untrusted web content", allocator)
		}
		eff_learn := want_learn && explicit_opt && !call.after_untrusted_web
		cat_s, _ := arg_str(&args, "category")
		rid := role.id
		comp := strings.clone(role.company, context.temp_allocator)
		vid, vok, vmsg := app_state_add_offer_vault_item(st, profile_id, rid, model.Offer_Vault_Item{
			kind     = .Text,
			title    = strings.trim_space(title_s),
			category = strings.trim_space(cat_s) if len(strings.trim_space(cat_s)) > 0 else "Notes",
			meta     = "Saved via Ask Avocado",
			content  = content_s,
			ai_learn = eff_learn,
		})
		if !vok {
			return tool_err(call, vmsg, allocator)
		}
		if eff_learn {
			_ = store.set_vault_item_ai_learn(st.db_store, profile_id, vid, true)
		}
		st.ai_turn_mutations += 1
		app_state_reload_summaries(st)
		if rid == st.selected_role_id {
			app_state_reload_selected_role_details(st)
		}
		pill := fmt.tprintf("Saved Offer Vault item on %s", comp)
		audit_log(st, profile_id, call, "vault", vid, pill, "ok")
		return tool_ok(call, fmt.tprintf(`{{"ok":true,"vault_id":%d,"ai_learn":%v}}`, vid, eff_learn), pill, allocator)

	case "save_cover_letter":
		role, rok := find_role_in_state(st, &args)
		if !rok {
			return tool_err(call, "Role not found", allocator)
		}
		body_s, has_b := arg_str(&args, "body")
		if !has_b || len(strings.trim_space(body_s)) == 0 {
			return tool_err(call, "Cover letter body is required", allocator)
		}
		rid := role.id
		comp := strings.clone(role.company, context.temp_allocator)
		if err := store.upsert_cover_letter(st.db_store, profile_id, rid, body_s, true); !db.error_ok(err) {
			return tool_err(call, "Failed to save cover letter", allocator)
		}
		st.ai_turn_mutations += 1
		app_state_reload_summaries(st)
		if rid == st.selected_role_id {
			app_state_reload_selected_role_details(st)
		}
		pill := fmt.tprintf("Saved cover letter for %s", comp)
		audit_log(st, profile_id, call, "cover_letter", rid, pill, "ok")
		return tool_ok(call, fmt.tprintf(`{{"ok":true,"role_id":%d}}`, rid), pill, allocator)

	case "update_resume_text":
		body_s, has_b := arg_str(&args, "body_text")
		if !has_b || len(strings.trim_space(body_s)) == 0 {
			return tool_err(call, "body_text is required", allocator)
		}
		if err := store.upsert_primary_resume(st.db_store, profile_id, .Paste, st.primary_resume.file_path, body_s); !db.error_ok(err) {
			return tool_err(call, "Failed to update resume", allocator)
		}
		st.ai_turn_mutations += 1
		app_state_reload_roles(st)
		_ = app_state_recompute_taste_and_rescore(st, false)
		pill := fmt.tprintf("Updated primary resume & re-scored %d roles", len(st.roles))
		audit_log(st, profile_id, call, "resume", profile_id, pill, "ok")
		return tool_ok(call, fmt.tprintf(`{{"ok":true,"roles_rescored":%d}}`, len(st.roles)), pill, allocator)

	case "add_or_toggle_prep_item":
		if pid, has_pid := arg_i64(&args, "prep_id"); has_pid && pid > 0 {
			done_v, _ := arg_bool(&args, "done")
			if err := store.toggle_prep_done(st.db_store, profile_id, pid, done_v); !db.error_ok(err) {
				return tool_err(call, "Failed to toggle prep item", allocator)
			}
			st.ai_turn_mutations += 1
			app_state_reload_selected_role_details(st)
			pill := "Marked prep item done" if done_v else "Marked prep item open"
			audit_log(st, profile_id, call, "prep", pid, pill, "ok")
			return tool_ok(call, fmt.tprintf(`{{"ok":true,"prep_id":%d,"done":%v}}`, pid, done_v), pill, allocator)
		}
		role, rok := find_role_in_state(st, &args)
		if !rok {
			return tool_err(call, "Role not found", allocator)
		}
		prompt_s, has_p := arg_str(&args, "prompt")
		if !has_p || len(strings.trim_space(prompt_s)) == 0 {
			return tool_err(call, "prompt or prep_id is required", allocator)
		}
		hint_s, _ := arg_str(&args, "hint")
		kind_s, _ := arg_str(&args, "kind")
		rid := role.id
		comp := strings.clone(role.company, context.temp_allocator)
		new_id, perr := store.create_prep_item(st.db_store, profile_id, rid, model.Prep_Item{
			kind   = model.prep_kind_from_label(kind_s),
			prompt = strings.trim_space(prompt_s),
			hint   = strings.trim_space(hint_s),
			source = "Ask Avocado",
		})
		if !db.error_ok(perr) {
			return tool_err(call, "Failed to create prep item", allocator)
		}
		st.ai_turn_mutations += 1
		if rid == st.selected_role_id {
			app_state_reload_selected_role_details(st)
		}
		pill := fmt.tprintf("Added interview prep item for %s", comp)
		audit_log(st, profile_id, call, "prep", new_id, pill, "ok")
		return tool_ok(call, fmt.tprintf(`{{"ok":true,"prep_id":%d}}`, new_id), pill, allocator)

	case "manage_job_source":
		act, _ := arg_str(&args, "action")
		act_l := strings.to_lower(strings.trim_space(act), context.temp_allocator)
		switch act_l {
		case "add":
			kind_s, _ := arg_str(&args, "kind")
			slug_url, has_su := arg_str(&args, "slug_or_url")
			if !has_su || len(strings.trim_space(slug_url)) == 0 {
				return tool_err(call, "slug_or_url is required", allocator)
			}
			k := model.job_source_kind_from_label(kind_s)
			trimmed_su := strings.trim_space(slug_url)
			if vmsg, vok := validate_job_source_input(k, trimmed_su); !vok {
				return tool_err(call, vmsg, allocator)
			}
			lbl, _ := arg_str(&args, "label")
			sid, _, serr := store.upsert_job_source(st.db_store, profile_id, model.Job_Source{
				kind        = k,
				slug_or_url = trimmed_su,
				label       = strings.trim_space(lbl) if len(strings.trim_space(lbl)) > 0 else trimmed_su,
				enabled     = true,
			})
			if !db.error_ok(serr) {
				return tool_err(call, "Failed to add job source", allocator)
			}
			st.ai_turn_mutations += 1
			app_state_reload_roles(st)
			pill := fmt.tprintf("Added %s source %s", model.job_source_kind_label(k), trimmed_su)
			audit_log(st, profile_id, call, "job_source", sid, pill, "ok")
			return tool_ok(call, fmt.tprintf(`{{"ok":true,"source_id":%d}}`, sid), pill, allocator)
		case "enable", "disable":
			sid, has_sid := arg_i64(&args, "source_id")
			if !has_sid || sid <= 0 { return tool_err(call, "source_id is required", allocator) }
			en := act_l == "enable"
			if err := store.set_job_source_enabled(st.db_store, profile_id, sid, en); !db.error_ok(err) {
				return tool_err(call, "Failed to toggle job source", allocator)
			}
			st.ai_turn_mutations += 1
			app_state_reload_roles(st)
			pill := "Enabled job source" if en else "Disabled job source"
			audit_log(st, profile_id, call, "job_source", sid, pill, "ok")
			return tool_ok(call, fmt.tprintf(`{{"ok":true,"source_id":%d,"enabled":%v}}`, sid, en), pill, allocator)
		case "delete":
			sid, has_sid := arg_i64(&args, "source_id")
			if !has_sid || sid <= 0 { return tool_err(call, "source_id is required", allocator) }
			if err := store.delete_job_source(st.db_store, profile_id, sid); !db.error_ok(err) {
				return tool_err(call, "Failed to delete job source", allocator)
			}
			st.ai_turn_mutations += 1
			app_state_reload_roles(st)
			pill := "Deleted job source"
			audit_log(st, profile_id, call, "job_source", sid, pill, "ok")
			return tool_ok(call, fmt.tprintf(`{{"ok":true,"source_id":%d}}`, sid), pill, allocator)
		case:
			return tool_err(call, "Invalid action; expected add, enable, disable, or delete", allocator)
		}

	case "configure_schedule":
		act, _ := arg_str(&args, "action")
		act_l := strings.to_lower(strings.trim_space(act), context.temp_allocator)
		now_unix := time.to_unix_seconds(time.now())
		switch act_l {
		case "create", "update":
			sched := model.Hunt_Schedule{
				name           = "Daily Hunt",
				cadence        = .Daily,
				interval_hours = 24,
				weekday        = 1,
				run_hour       = 8,
				run_minute     = 0,
				enabled        = true,
			}
			if act_l == "update" {
				sid, has_sid := arg_i64(&args, "schedule_id")
				if !has_sid || sid <= 0 { return tool_err(call, "schedule_id is required for update", allocator) }
				existing, found, gerr := store.get_schedule(st.db_store, profile_id, sid, context.temp_allocator)
				if !db.error_ok(gerr) || !found {
					return tool_err(call, "Schedule not found", allocator)
				}
				sched = existing
			}
			if v, ok := arg_str(&args, "name"); ok && len(strings.trim_space(v)) > 0 { sched.name = strings.trim_space(v) }
			if v, ok := arg_str(&args, "cadence"); ok {
				if cad, cok := model.schedule_cadence_from_label(v); cok {
					sched.cadence = cad
				}
			}
			if v, ok := arg_i64(&args, "run_hour"); ok { sched.run_hour = int(v) }
			if v, ok := arg_i64(&args, "run_minute"); ok { sched.run_minute = int(v) }
			if v, ok := arg_i64(&args, "weekday"); ok { sched.weekday = int(v) }
			if v, ok := arg_i64(&args, "interval_hours"); ok { sched.interval_hours = int(v) }
			if v, ok := arg_bool(&args, "include_stale_audit"); ok { sched.include_stale_audit = v }
			if v, ok := arg_str(&args, "custom_queries"); ok { sched.custom_queries = v }
			if v, ok := arg_bool(&args, "enabled"); ok { sched.enabled = v }
			sched.next_run_at = hunt.compute_next_run_unix(sched, now_unix)
			sid, uerr := store.upsert_schedule(st.db_store, profile_id, sched)
			if !db.error_ok(uerr) {
				return tool_err(call, "Invalid schedule configuration", allocator)
			}
			st.ai_turn_mutations += 1
			app_state_reload_schedules(st)
			cad_sum := hunt.format_schedule_cadence_summary(sched, context.temp_allocator)
			pill := fmt.tprintf("Scheduled %s (%s)", sched.name, cad_sum)
			audit_log(st, profile_id, call, "schedule", sid, pill, "ok")
			return tool_ok(call, fmt.tprintf(`{{"ok":true,"schedule_id":%d,"summary":"%s"}}`, sid, cad_sum), pill, allocator)
		case "enable", "disable":
			sid, has_sid := arg_i64(&args, "schedule_id")
			if !has_sid || sid <= 0 { return tool_err(call, "schedule_id is required", allocator) }
			en := act_l == "enable"
			if err := store.set_schedule_enabled(st.db_store, profile_id, sid, en); !db.error_ok(err) {
				return tool_err(call, "Schedule not found", allocator)
			}
			st.ai_turn_mutations += 1
			app_state_reload_schedules(st)
			pill := "Enabled schedule" if en else "Disabled schedule"
			audit_log(st, profile_id, call, "schedule", sid, pill, "ok")
			return tool_ok(call, fmt.tprintf(`{{"ok":true,"schedule_id":%d,"enabled":%v}}`, sid, en), pill, allocator)
		case "delete":
			sid, has_sid := arg_i64(&args, "schedule_id")
			if !has_sid || sid <= 0 { return tool_err(call, "schedule_id is required", allocator) }
			if err := store.delete_schedule(st.db_store, profile_id, sid); !db.error_ok(err) {
				return tool_err(call, "Schedule not found", allocator)
			}
			st.ai_turn_mutations += 1
			app_state_reload_schedules(st)
			pill := "Deleted schedule"
			audit_log(st, profile_id, call, "schedule", sid, pill, "ok")
			return tool_ok(call, fmt.tprintf(`{{"ok":true,"schedule_id":%d}}`, sid), pill, allocator)
		case "run_now":
			sid, has_sid := arg_i64(&args, "schedule_id")
			if !has_sid || sid <= 0 {
				if len(st.schedules) > 0 {
					sid = st.schedules[0].id
				} else {
					return tool_err(call, "No schedule found to run", allocator)
				}
			}
			if !app_state_run_schedule_now(st, sid) {
				return tool_err(call, "Could not start scheduled hunt (runner busy or schedule not found)", allocator)
			}
			st.ai_turn_mutations += 1
			pill := "Started scheduled hunt"
			audit_log(st, profile_id, call, "schedule", sid, pill, "ok")
			return tool_ok(call, fmt.tprintf(`{{"ok":true,"schedule_id":%d,"started":true}}`, sid), pill, allocator)
		case:
			return tool_err(call, "Invalid schedule action", allocator)
		}

	case "update_ui_state":
		changed_desc := "Updated workspace view"
		if v, ok := arg_str(&args, "view"); ok {
			switch strings.to_lower(strings.trim_space(v), context.temp_allocator) {
			case "home":              st.view = .Home;      changed_desc = "Opened Home"
			case "workbench", "list": st.view = .Workbench; changed_desc = "Switched to Today's Picks"
			case "kanban", "board":   st.view = .Kanban;    changed_desc = "Switched to Board view"
			case "resumes":           st.view = .Resumes;   changed_desc = "Opened Resumes & Letters"
			case "offers":            st.view = .Offers;    changed_desc = "Opened Offers"
			case "trends", "schedules": st.view = .Trends;  changed_desc = "Opened Trends & Schedules"
			}
		}
		if v, ok := arg_str(&args, "search"); ok {
			set_owned_str(&st.search_query, v, st.allocator)
			changed_desc = fmt.tprintf("Filtered search to %q", v)
		}
		if v, ok := arg_str(&args, "fit"); ok {
			fl := strings.to_lower(strings.trim_space(v), context.temp_allocator)
			if fl == "solid fit" { st.filter.fit = .Solid_Fit } else if fl == "stretch" { st.filter.fit = .Stretch } else { st.filter.fit = .All }
		}
		if v, ok := arg_str(&args, "work_mode"); ok {
			wl := strings.to_lower(strings.trim_space(v), context.temp_allocator)
			if wl == "remote" { st.filter.work_mode = .Remote } else if wl == "hybrid" { st.filter.work_mode = .Hybrid } else { st.filter.work_mode = .Any }
		}
		if v, ok := arg_str(&args, "recency"); ok {
			rl := strings.to_lower(strings.trim_space(v), context.temp_allocator)
			if rl == "3d" { st.filter.recency = .Days_3 } else if rl == "7d" { st.filter.recency = .Days_7 } else { st.filter.recency = .Any }
		}
		if v, ok := arg_str(&args, "stage"); ok {
			if len(strings.trim_space(v)) == 0 || strings.equal_fold(strings.trim_space(v), "all") {
				st.filter.stage = nil
			} else if st_e, sok := model.stage_from_label(v); sok {
				st.filter.stage = st_e
			}
		}
		if v, ok := arg_str(&args, "sort"); ok {
			st.filter.sort = model.sort_by_from_label(v)
		}
		if rid, ok := arg_i64(&args, "select_role_id"); ok && rid > 0 {
			app_state_select_role(st, rid)
			changed_desc = "Selected role"
		} else if comp, ok := arg_str(&args, "select_company"); ok && len(strings.trim_space(comp)) > 0 {
			needle := strings.to_lower(strings.trim_space(comp), context.temp_allocator)
			for r in st.roles {
				if strings.contains(strings.to_lower(r.company, context.temp_allocator), needle) {
					app_state_select_role(st, r.id)
					changed_desc = fmt.tprintf("Selected %s", r.company)
					break
				}
			}
		}
		settings_dirty := false
		if dm, ok := arg_bool(&args, "dark_theme"); ok {
			st.settings.dark_theme = dm
			settings_dirty = true
			changed_desc = "Switched to Dark theme" if dm else "Switched to Light theme"
		}
		if rm, ok := arg_bool(&args, "reduced_motion"); ok {
			st.settings.reduced_motion = rm
			settings_dirty = true
		}
		if settings_dirty {
			app_state_apply_theme_and_motion(st)
			app_state_persist_settings(st)
		}
		if slug, ok := arg_str(&args, "profile_slug"); ok && len(strings.trim_space(slug)) > 0 {
			for p in st.profiles {
				if p.slug == strings.trim_space(slug) && p.id != profile_id {
					st.pending_profile_switch_id = p.id
					changed_desc = fmt.tprintf("Scheduled switch to profile %s", p.display_name)
					break
				}
			}
		}
		st.ai_turn_mutations += 1
		app_state_recompute_visible_roles(st)
		audit_log(st, profile_id, call, "ui", 0, changed_desc, "ok")
		return tool_ok(call, `{"ok":true}`, changed_desc, allocator)

	case "search_app_docs":
		query_s, _ := arg_str(&args, "query")
		sec_s, has_sec := arg_str(&args, "section")
		if !has_sec {
			sec_s, _ = arg_str(&args, "doc")
		}
		res_txt := ai.search_app_docs(query_s, sec_s, 3, context.temp_allocator)
		return tool_ok(call, res_txt, "", allocator)

	case "get_agent_context":
		role, has_role := selected_role(st)
		res_base := sys.portable_basename(st.primary_resume.file_path) if (st.has_primary_resume && len(st.primary_resume.file_path) > 0) else ""
		base_cl_base := sys.portable_basename(prof.base_cover_letter_path) if len(strings.trim_space(prof.base_cover_letter_path)) > 0 else ""
		cl_base := sys.portable_basename(st.cover_letter.file_path) if (st.has_cover_letter && len(st.cover_letter.file_path) > 0) else ""
		sb: strings.Builder
		strings.builder_init_len_cap(&sb, 0, 1024, context.temp_allocator)
		strings.write_byte(&sb, '{')
		jnet.json_write_string_field(&sb, "profile_name", prof.display_name, false)
		jnet.json_write_string_field(&sb, "profile_subtitle", prof.subtitle, true)
		jnet.json_write_string_field(&sb, "target_role", prof.target_role, true)
		jnet.json_write_string_field(&sb, "target_location", prof.target_location, true)
		jnet.json_write_string_field(&sb, "target_min_comp", prof.target_min_comp, true)
		jnet.json_write_string_field(&sb, "agent_instructions", prof.agent_instructions, true)
		jnet.json_write_string_field(&sb, "primary_resume_mode", "paste" if (st.has_primary_resume && st.primary_resume.mode == .Paste) else "file", true)
		jnet.json_write_string_field(&sb, "primary_resume_file", res_base, true)
		jnet.json_write_string_field(&sb, "base_cover_letter_file", base_cl_base, true)
		jnet.json_write_int_field(&sb, "selected_role_id", role.id if has_role else 0, true)
		jnet.json_write_string_field(&sb, "selected_cover_letter_file", cl_base, true)
		jnet.json_write_int_field(&sb, "role_count", i64(len(st.roles)), true)
		strings.write_string(&sb, `,"blocklist_rules":[`)
		for bl, i in st.blocklist_rules {
			if i > 0 { strings.write_byte(&sb, ',') }
			strings.write_byte(&sb, '{')
			jnet.json_write_int_field(&sb, "id", bl.id, false)
			jnet.json_write_string_field(&sb, "scope", model.blocklist_scope_label(bl.scope), true)
			jnet.json_write_string_field(&sb, "pattern", bl.pattern, true)
			jnet.json_write_bool_field(&sb, "enabled", bl.enabled, true)
			jnet.json_write_string_field(&sb, "note", bl.note, true)
			strings.write_byte(&sb, '}')
		}
		strings.write_string(&sb, `],"job_sources":[`)
		for js, i in st.job_sources {
			if i > 0 { strings.write_byte(&sb, ',') }
			strings.write_byte(&sb, '{')
			jnet.json_write_int_field(&sb, "id", js.id, false)
			jnet.json_write_string_field(&sb, "kind", model.job_source_kind_label(js.kind), true)
			jnet.json_write_string_field(&sb, "slug_or_url", js.slug_or_url, true)
			jnet.json_write_string_field(&sb, "label", js.label, true)
			jnet.json_write_bool_field(&sb, "enabled", js.enabled, true)
			strings.write_byte(&sb, '}')
		}
		strings.write_string(&sb, `]}`)
		return tool_ok(call, strings.to_string(sb), "", allocator)

	case "search_discovery_memory":
		query_s, _ := arg_str(&args, "query")
		due_v, has_due := arg_i64(&args, "due_days")
		lim_v, has_lim := arg_i64(&args, "limit")
		due_days := int(clamp(due_v, 1, 365)) if has_due else 7
		limit := int(clamp(lim_v, 1, 50)) if has_lim else 25

		sr, serr := store.search_discovery_memory(st.db_store, profile_id, query_s, limit, context.temp_allocator)
		if !db.error_ok(serr) {
			return tool_err(call, "Failed to search discovery memory", allocator)
		}
		due_held, herr := store.list_due_held_memory(st.db_store, profile_id, limit, context.temp_allocator)
		if !db.error_ok(herr) {
			return tool_err(call, "Failed to list due held roles", allocator)
		}
		due_careers, cerr := store.list_due_careers_sources(st.db_store, profile_id, due_days, limit, context.temp_allocator)
		if !db.error_ok(cerr) {
			return tool_err(call, "Failed to list due careers sources", allocator)
		}

		sb: strings.Builder
		strings.builder_init_len_cap(&sb, 0, 2048, context.temp_allocator)
		strings.write_string(&sb, `{"leads":[`)
		for ld, i in sr.leads {
			if i > 0 { strings.write_byte(&sb, ',') }
			strings.write_byte(&sb, '{')
			jnet.json_write_int_field(&sb, "id", ld.id, false)
			jnet.json_write_string_field(&sb, "lead_key", ai.neutralize_web_data_tags(ld.lead_key), true)
			jnet.json_write_string_field(&sb, "channel", ai.neutralize_web_data_tags(ld.channel), true)
			jnet.json_write_string_field(&sb, "source", ai.neutralize_web_data_tags(ld.source), true)
			jnet.json_write_string_field(&sb, "title", ai.neutralize_web_data_tags(ld.title), true)
			jnet.json_write_string_field(&sb, "url", ai.neutralize_web_data_tags(ld.url), true)
			jnet.json_write_string_field(&sb, "summary", ai.neutralize_web_data_tags(ld.summary), true)
			jnet.json_write_string_field(&sb, "companies_mentioned", ai.neutralize_web_data_tags(ld.companies_mentioned), true)
			jnet.json_write_string_field(&sb, "checked_at", ld.checked_at, true)
			strings.write_byte(&sb, '}')
		}
		strings.write_string(&sb, `],"memory_roles":[`)
		for mr, i in sr.memory_roles {
			if i > 0 { strings.write_byte(&sb, ',') }
			strings.write_byte(&sb, '{')
			jnet.json_write_int_field(&sb, "id", mr.id, false)
			jnet.json_write_string_field(&sb, "canonical_key", ai.neutralize_web_data_tags(mr.canonical_key), true)
			jnet.json_write_string_field(&sb, "company", ai.neutralize_web_data_tags(mr.company), true)
			jnet.json_write_string_field(&sb, "title", ai.neutralize_web_data_tags(mr.title), true)
			jnet.json_write_string_field(&sb, "url", ai.neutralize_web_data_tags(mr.url), true)
			jnet.json_write_string_field(&sb, "status", model.discovery_memory_status_label(mr.status), true)
			jnet.json_write_string_field(&sb, "reason", ai.neutralize_web_data_tags(mr.reason), true)
			jnet.json_write_string_field(&sb, "recheck_after", mr.recheck_after, true)
			jnet.json_write_string_field(&sb, "evaluated_at", mr.evaluated_at, true)
			strings.write_byte(&sb, '}')
		}
		strings.write_string(&sb, `],"tracked_roles":[`)
		for tr, i in sr.tracked_roles {
			if i > 0 { strings.write_byte(&sb, ',') }
			strings.write_byte(&sb, '{')
			jnet.json_write_int_field(&sb, "id", tr.id, false)
			jnet.json_write_string_field(&sb, "company", ai.neutralize_web_data_tags(tr.company), true)
			jnet.json_write_string_field(&sb, "title", ai.neutralize_web_data_tags(tr.title), true)
			jnet.json_write_string_field(&sb, "apply_url", ai.neutralize_web_data_tags(tr.apply_url), true)
			jnet.json_write_string_field(&sb, "stage", model.stage_label(tr.stage), true)
			jnet.json_write_bool_field(&sb, "is_stale", tr.is_stale, true)
			strings.write_byte(&sb, '}')
		}
		strings.write_string(&sb, `],"due_held_roles":[`)
		for dh, i in due_held {
			if i > 0 { strings.write_byte(&sb, ',') }
			strings.write_byte(&sb, '{')
			jnet.json_write_int_field(&sb, "id", dh.id, false)
			jnet.json_write_string_field(&sb, "company", ai.neutralize_web_data_tags(dh.company), true)
			jnet.json_write_string_field(&sb, "title", ai.neutralize_web_data_tags(dh.title), true)
			jnet.json_write_string_field(&sb, "url", ai.neutralize_web_data_tags(dh.url), true)
			jnet.json_write_string_field(&sb, "status", model.discovery_memory_status_label(dh.status), true)
			jnet.json_write_string_field(&sb, "reason", ai.neutralize_web_data_tags(dh.reason), true)
			jnet.json_write_string_field(&sb, "recheck_after", dh.recheck_after, true)
			strings.write_byte(&sb, '}')
		}
		strings.write_string(&sb, `],"due_careers_sources":[`)
		for dc, i in due_careers {
			if i > 0 { strings.write_byte(&sb, ',') }
			strings.write_byte(&sb, '{')
			jnet.json_write_int_field(&sb, "id", dc.id, false)
			jnet.json_write_string_field(&sb, "slug_or_url", ai.neutralize_web_data_tags(dc.slug_or_url), true)
			jnet.json_write_string_field(&sb, "label", ai.neutralize_web_data_tags(dc.label), true)
			jnet.json_write_string_field(&sb, "last_checked_at", dc.last_checked_at, true)
			jnet.json_write_int_field(&sb, "last_posting_count", i64(dc.last_posting_count), true)
			strings.write_byte(&sb, '}')
		}
		strings.write_string(&sb, `]}`)
		wrapped := ai.wrap_untrusted_web_data(strings.to_string(sb), "discovery_memory", context.temp_allocator)
		return tool_ok(call, wrapped, "", allocator)

	case "record_discovery_memory":
		kind_s, has_k := arg_str(&args, "kind")
		if !has_k {
			return tool_err(call, "kind is required (lead or role)", allocator)
		}
		kind_l := strings.to_lower(strings.trim_space(kind_s), context.temp_allocator)
		raw_url, _ := arg_str(&args, "url")
		clean_url := strings.trim_space(raw_url)
		if len(clean_url) > 0 {
			if len(clean_url) > 1024 {
				return tool_err(call, "url exceeds maximum length (1024 bytes)", allocator)
			}
			gerr, gmsg, _, _ := ai.validate_web_fetch_url_static(clean_url)
			if gerr != .None {
				return tool_err(call, gmsg if len(gmsg) > 0 else "url must be a valid public https:// URL", allocator)
			}
		}

		switch kind_l {
		case "lead":
			lk_s, _ := arg_str(&args, "lead_key")
			ch_s, _ := arg_str(&args, "channel")
			src_s, _ := arg_str(&args, "source")
			tit_s, _ := arg_str(&args, "title")
			sum_s, _ := arg_str(&args, "summary")
			comp_s, _ := arg_str(&args, "companies_mentioned")
			lead := model.Discovery_Lead{
				lead_key            = hunt.sanitize_untrusted_text(lk_s, 256, false, context.temp_allocator),
				channel             = hunt.sanitize_untrusted_text(ch_s, 64, false, context.temp_allocator),
				source              = hunt.sanitize_untrusted_text(src_s, 120, false, context.temp_allocator),
				title               = hunt.sanitize_untrusted_text(tit_s, 200, false, context.temp_allocator),
				url                 = clean_url,
				summary             = hunt.sanitize_untrusted_text(sum_s, 512, false, context.temp_allocator),
				companies_mentioned = hunt.sanitize_untrusted_text(comp_s, 512, false, context.temp_allocator),
			}
			lid, ins, lerr := store.upsert_discovery_lead(st.db_store, profile_id, lead)
			if !db.error_ok(lerr) {
				return tool_err(call, "Failed to record discovery lead (provide lead_key, url, or title)", allocator)
			}
			st.ai_turn_memory_writes += 1
			pill_lbl := lead.source if len(lead.source) > 0 else (lead.channel if len(lead.channel) > 0 else "web")
			pill := fmt.tprintf("Recorded discovery lead (%s)", pill_lbl)
			audit_log(st, profile_id, call, "discovery_lead", lid, pill, "ok")
			return tool_ok(call, fmt.tprintf(`{{"ok":true,"kind":"lead","lead_id":%d,"inserted":%v}}`, lid, ins), pill, allocator)

		case "role":
			st_s, has_st := arg_str(&args, "status")
			st_enum, st_ok := model.discovery_memory_status_from_label(st_s)
			if !has_st || !st_ok {
				return tool_err(call, "Invalid status; expected rejected, held_reach, held_runner_up, or closed", allocator)
			}
			comp_s, _ := arg_str(&args, "company")
			tit_s, _ := arg_str(&args, "title")
			rsn_s, _ := arg_str(&args, "reason")
			days_v, has_days := arg_i64(&args, "recheck_days")
			eff_days := int(clamp(days_v, 1, 365)) if (has_days && days_v > 0) else 0
			entry := model.Discovery_Memory_Entry{
				company = hunt.sanitize_untrusted_text(comp_s, 120, false, context.temp_allocator),
				title   = hunt.sanitize_untrusted_text(tit_s, 180, false, context.temp_allocator),
				url     = clean_url,
				status  = st_enum,
				reason  = hunt.sanitize_untrusted_text(rsn_s, 512, false, context.temp_allocator),
			}
			mid, ins, merr := store.upsert_discovery_memory(st.db_store, profile_id, entry, eff_days)
			if !db.error_ok(merr) {
				return tool_err(call, "Failed to record role memory (provide url or company and title)", allocator)
			}
			st.ai_turn_memory_writes += 1
			lbl := model.discovery_memory_status_label(st_enum)
			pill_target := entry.company if len(entry.company) > 0 else "role"
			pill := fmt.tprintf("Recorded %s memory (%s)", lbl, pill_target)
			audit_log(st, profile_id, call, "discovery_memory", mid, pill, "ok")
			return tool_ok(call, fmt.tprintf(`{{"ok":true,"kind":"role","memory_id":%d,"status":"%s","inserted":%v}}`, mid, lbl, ins), pill, allocator)

		case:
			return tool_err(call, "Invalid kind; expected lead or role", allocator)
		}

	case "manage_blocklist":
		act, _ := arg_str(&args, "action")
		act_l := strings.to_lower(strings.trim_space(act), context.temp_allocator)
		switch act_l {
		case "add":
			pat, has_p := arg_str(&args, "pattern")
			trimmed_p := strings.trim_space(pat)
			if !has_p || len(trimmed_p) == 0 || len(trimmed_p) > 256 {
				return tool_err(call, "pattern is required (1-256 characters)", allocator)
			}
			sc_s, _ := arg_str(&args, "scope")
			note_s, _ := arg_str(&args, "note")
			sc, sc_ok := model.blocklist_scope_from_label(sc_s)
			if !sc_ok { sc = .Any }
			rid, _, uerr := store.upsert_blocklist_rule(st.db_store, profile_id, model.Blocklist_Rule{
				scope   = sc,
				pattern = trimmed_p,
				note    = strings.trim_space(note_s),
				enabled = true,
			})
			if !db.error_ok(uerr) {
				return tool_err(call, "Failed to save blocklist rule", allocator)
			}
			st.ai_turn_mutations += 1
			app_state_reload_roles(st)
			pill := fmt.tprintf("Blocked %s: %s", model.blocklist_scope_label(sc), trimmed_p)
			audit_log(st, profile_id, call, "blocklist", rid, pill, "ok")
			return tool_ok(call, fmt.tprintf(`{{"ok":true,"rule_id":%d,"scope":"%s"}}`, rid, model.blocklist_scope_label(sc)), pill, allocator)
		case "enable", "disable":
			rid, has_id := arg_i64(&args, "rule_id")
			if !has_id || rid <= 0 { return tool_err(call, "rule_id is required", allocator) }
			en := act_l == "enable"
			if err := store.set_blocklist_rule_enabled(st.db_store, profile_id, rid, en); !db.error_ok(err) {
				return tool_err(call, "Failed to update blocklist rule", allocator)
			}
			st.ai_turn_mutations += 1
			app_state_reload_roles(st)
			pill := "Enabled blocklist rule" if en else "Disabled blocklist rule"
			audit_log(st, profile_id, call, "blocklist", rid, pill, "ok")
			return tool_ok(call, fmt.tprintf(`{{"ok":true,"rule_id":%d,"enabled":%v}}`, rid, en), pill, allocator)
		case "delete":
			rid, has_id := arg_i64(&args, "rule_id")
			if !has_id || rid <= 0 { return tool_err(call, "rule_id is required", allocator) }
			if err := store.delete_blocklist_rule(st.db_store, profile_id, rid); !db.error_ok(err) {
				return tool_err(call, "Failed to delete blocklist rule", allocator)
			}
			st.ai_turn_mutations += 1
			app_state_reload_roles(st)
			pill := "Deleted blocklist rule"
			audit_log(st, profile_id, call, "blocklist", rid, pill, "ok")
			return tool_ok(call, fmt.tprintf(`{{"ok":true,"rule_id":%d}}`, rid), pill, allocator)
		case:
			return tool_err(call, "Invalid action; expected add, enable, disable, or delete", allocator)
		}

	case "update_agent_instructions":
		ins_s, has_i := arg_str(&args, "instructions")
		if !has_i {
			return tool_err(call, "instructions is required", allocator)
		}
		trimmed := strings.trim_space(ins_s)
		if len(trimmed) > 8000 {
			return tool_err(call, "instructions exceeds maximum length (8000 bytes)", allocator)
		}
		if err := store.update_profile_agent_instructions(st.db_store, profile_id, trimmed); !db.error_ok(err) {
			return tool_err(call, "Failed to save agent instructions", allocator)
		}
		st.ai_turn_mutations += 1
		set_owned_str(&st.agent_instructions_draft, trimmed, st.allocator)
		for i in 0 ..< len(st.profiles) {
			if st.profiles[i].id == profile_id {
				set_owned_str(&st.profiles[i].agent_instructions, trimmed, st.allocator)
				break
			}
		}
		pill := "Saved custom agent instructions"
		audit_log(st, profile_id, call, "profile", profile_id, pill, "ok")
		return tool_ok(call, fmt.tprintf(`{{"ok":true,"length":%d}}`, len(trimmed)), pill, allocator)

	case "update_profile_search_prefs":
		eff_role := prof.target_role
		eff_loc := prof.target_location
		eff_comp := prof.target_min_comp
		if v, ok := arg_str(&args, "target_role"); ok {
			eff_role = strings.trim_space(v)
		}
		if v, ok := arg_str(&args, "target_location"); ok {
			eff_loc = strings.trim_space(v)
		}
		if v, ok := arg_str(&args, "target_min_comp"); ok {
			eff_comp = strings.trim_space(v)
		}
		if err := store.update_profile_search_prefs(st.db_store, profile_id, eff_role, eff_loc, eff_comp); !db.error_ok(err) {
			return tool_err(call, "Failed to update profile search preferences", allocator)
		}
		st.ai_turn_mutations += 1
		for i in 0 ..< len(st.profiles) {
			if st.profiles[i].id == profile_id {
				set_owned_str(&st.profiles[i].target_role, eff_role, st.allocator)
				set_owned_str(&st.profiles[i].target_location, eff_loc, st.allocator)
				set_owned_str(&st.profiles[i].target_min_comp, eff_comp, st.allocator)
				break
			}
		}
		set_owned_str(&st.gs_target_role_draft, eff_role, st.allocator)
		set_owned_str(&st.gs_target_location_draft, eff_loc, st.allocator)
		set_owned_str(&st.gs_target_min_comp_draft, eff_comp, st.allocator)
		_ = app_state_recompute_taste_and_rescore(st, false)
		pill := "Updated saved target role preferences"
		audit_log(st, profile_id, call, "profile", profile_id, pill, "ok")
		return tool_ok(call, `{"ok":true}`, pill, allocator)

	case "inspect_import_file":
		if call.after_untrusted_web {
			audit_log(st, profile_id, call, "security", 0, "Blocked inspect_import_file after untrusted web content", "blocked")
			return tool_err(call, "inspect_import_file is blocked in the same turn after untrusted web data", allocator)
		}
		path_s, has_p := arg_str(&args, "path")
		if !has_p || len(strings.trim_space(path_s)) == 0 {
			return tool_err(call, "path is required", allocator)
		}
		sheet_s, _ := arg_str(&args, "sheet_name")
		summary, serr, sok := wa_sync.inspect_spreadsheet_file(path_s, sheet_s, context.temp_allocator)
		if !sok {
			return tool_err(call, serr if len(serr) > 0 else "Failed to inspect file", allocator)
		}
		return tool_ok(call, summary, "", allocator)

	case "import_spreadsheet_file":
		entries: []model.CSV_Role_Import
		parse_skipped := 0
		from_bridge := false

		sync.mutex_lock(&st.tool_bridge.mu)
		if st.tool_bridge.has_pending_sheet_entries {
			entries = st.tool_bridge.pending_sheet_entries
			parse_skipped = st.tool_bridge.pending_sheet_skipped
			st.tool_bridge.pending_sheet_entries = nil
			st.tool_bridge.pending_sheet_skipped = 0
			st.tool_bridge.has_pending_sheet_entries = false
			from_bridge = true
		}
		sync.mutex_unlock(&st.tool_bridge.mu)

		defer if len(entries) > 0 {
			e_alloc := st.tool_bridge.allocator if from_bridge else context.allocator
			for i in 0 ..< len(entries) { model.destroy_csv_role_import(&entries[i], e_alloc) }
			delete(entries, e_alloc)
		}

		if !from_bridge {
			path_s, has_p := arg_str(&args, "path")
			if !has_p || len(strings.trim_space(path_s)) == 0 {
				return tool_err(call, "path is required", allocator)
			}
			col_map, _ := arg_str(&args, "column_map_json")
			sheet_s, _ := arg_str(&args, "sheet_name")
			e_out, sk, cerr, cok := wa_sync.convert_spreadsheet_to_roles(path_s, col_map, sheet_s, context.allocator)
			if !cok {
				msg := cerr if len(cerr) > 0 else "Failed to convert spreadsheet"
				res_e, pl_e := tool_err(call, msg, allocator)
				if len(cerr) > 0 { delete(cerr, context.allocator) }
				return res_e, pl_e
			}
			if len(cerr) > 0 { delete(cerr, context.allocator) }
			entries = e_out
			parse_skipped = sk
		}

		imp, dup_s, blk_s, berr := store.import_csv_roles_batch_detailed(st.db_store, profile_id, entries)
		if !db.error_ok(berr) {
			return tool_err(call, "Failed to save imported spreadsheet roles", allocator)
		}
		st.ai_turn_mutations += 1
		app_state_reload_roles(st)
		pill := fmt.tprintf("Imported %d roles from spreadsheet", imp)
		audit_log(st, profile_id, call, "import", 0, pill, "ok")
		return tool_ok(call, fmt.tprintf(`{{"ok":true,"imported":%d,"duplicate_or_skipped":%d,"blocked_by_blocklist":%d}}`, imp, parse_skipped + dup_s, blk_s), pill, allocator)

	case "import_role_from_url":
		dr: hunt.Discovered_Role
		from_bridge := false

		sync.mutex_lock(&st.tool_bridge.mu)
		if st.tool_bridge.has_pending_url_role {
			dr = st.tool_bridge.pending_url_role
			st.tool_bridge.pending_url_role = {}
			st.tool_bridge.has_pending_url_role = false
			from_bridge = true
		}
		sync.mutex_unlock(&st.tool_bridge.mu)

		defer {
			r_alloc := st.tool_bridge.allocator if from_bridge else context.allocator
			hunt.destroy_discovered_role(&dr, r_alloc)
		}

		if !from_bridge {
			url_s, has_u := arg_str(&args, "url")
			if !has_u || len(strings.trim_space(url_s)) == 0 {
				return tool_err(call, "url is required", allocator)
			}
			opts := hunt.Fetch_Options{
				transport         = st.ai_transport,
				dns_resolver      = st.ai_session.dns_resolver,
				dns_resolver_user = st.ai_session.dns_resolver_user,
			}
			f_dr, f_srcs, f_err, f_ok := hunt.fetch_and_extract_role_from_url(url_s, opts, context.allocator)
			for i in 0 ..< len(f_srcs) { model.destroy_job_source(&f_srcs[i], context.allocator) }
			if len(f_srcs) > 0 { delete(f_srcs, context.allocator) }
			if !f_ok {
				if f_dr.captcha_detected || f_dr.is_closed || f_dr.needs_browser {
					if len(f_err) > 0 { delete(f_err, context.allocator) }
					dr = f_dr
				} else {
					hunt.destroy_discovered_role(&f_dr, context.allocator)
					msg := f_err if len(f_err) > 0 else "Could not extract role from URL"
					res_e, pl_e := tool_err(call, msg, allocator)
					if len(f_err) > 0 { delete(f_err, context.allocator) }
					return res_e, pl_e
				}
			} else {
				if len(f_err) > 0 { delete(f_err, context.allocator) }
				dr = f_dr
			}
		}

		if dr.captcha_detected {
			audit_log(st, profile_id, call, "role", 0, "Blocked import_role_from_url: verification gate / CAPTCHA detected", "blocked")
			return tool_err(call, "Hard CAPTCHA Stop Rule: verification gate or CAPTCHA detected on this URL. Do not retry or bypass; ask the user to inspect or enter this role manually.", allocator)
		}
		if dr.is_closed {
			audit_log(st, profile_id, call, "role", 0, "Refused import_role_from_url: posting is closed", "blocked")
			return tool_err(call, "Posting appears closed or no longer available; role was not saved.", allocator)
		}

		r_alloc := st.tool_bridge.allocator if from_bridge else context.allocator
		if len(strings.trim_space(dr.apply_url)) == 0 {
			if raw_u, has_raw_u := arg_str(&args, "url"); has_raw_u {
				dr.apply_url = hunt.sanitize_discovered_https_url(raw_u, r_alloc)
			}
		}
		if len(strings.trim_space(dr.apply_url)) == 0 {
			return tool_err(call, "Invalid or non-HTTPS posting URL", allocator)
		}

		has_ov_c := false
		if ov_c, ok := arg_str(&args, "company_override"); ok && len(strings.trim_space(ov_c)) > 0 {
			if len(dr.company) > 0 { delete(dr.company, r_alloc) }
			dr.company = strings.clone(strings.trim_space(ov_c), r_alloc)
			has_ov_c = true
		}
		has_ov_t := false
		if ov_t, ok := arg_str(&args, "title_override"); ok && len(strings.trim_space(ov_t)) > 0 {
			if len(dr.title) > 0 { delete(dr.title, r_alloc) }
			dr.title = strings.clone(strings.trim_space(ov_t), r_alloc)
			has_ov_t = true
		}
		if dr.needs_browser {
			if !has_ov_c || !has_ov_t {
				return tool_err(call, "This page requires a browser to render job details (needs_browser=true); inspect in browser or pass both company_override and title_override.", allocator)
			}
			if len(dr.full_jd_mandate) > 0 { delete(dr.full_jd_mandate, r_alloc); dr.full_jd_mandate = "" }
			if len(dr.full_jd_responsibilities) > 0 { delete(dr.full_jd_responsibilities, r_alloc); dr.full_jd_responsibilities = "" }
			if len(dr.full_jd_requirements) > 0 { delete(dr.full_jd_requirements, r_alloc); dr.full_jd_requirements = "" }
			if len(dr.full_jd_benefits) > 0 { delete(dr.full_jd_benefits, r_alloc); dr.full_jd_benefits = "" }
		}
		if len(strings.trim_space(dr.company)) == 0 || len(strings.trim_space(dr.title)) == 0 {
			return tool_err(call, "Could not determine both company and title from URL; pass company_override/title_override", allocator)
		}

		if blk, pat := model.role_matches_blocklist(dr.company, dr.title, dr.apply_url, st.blocklist_rules[:]); blk {
			audit_log(st, profile_id, call, "role", 0, fmt.tprintf("Blocked import_role_from_url matching blocklist %s", pat), "blocked")
			return tool_err(call, fmt.tprintf("Blocked by workspace blocklist rule (%s)", pat), allocator)
		}

		canon_url := model.canonicalize_job_url(dr.apply_url, context.temp_allocator)
		if dup_id, is_dup, derr := store.find_duplicate_role_id(st.db_store, profile_id, dr.company, dr.title, canon_url); db.error_ok(derr) && is_dup {
			sb: strings.Builder
			strings.builder_init_len_cap(&sb, 0, 192, context.temp_allocator)
			strings.write_byte(&sb, '{')
			jnet.json_write_bool_field(&sb, "ok", true, false)
			jnet.json_write_bool_field(&sb, "duplicate", true, true)
			jnet.json_write_int_field(&sb, "role_id", dup_id, true)
			jnet.json_write_string_field(&sb, "company", ai.neutralize_web_data_tags(strings.trim_space(dr.company)), true)
			jnet.json_write_string_field(&sb, "title", ai.neutralize_web_data_tags(strings.trim_space(dr.title)), true)
			strings.write_byte(&sb, '}')
			return tool_ok(call, strings.to_string(sb), "", allocator)
		}

		st_s, _ := arg_str(&args, "stage")
		st_enum, st_ok := model.stage_from_label(st_s)
		if !st_ok { st_enum = .Up_Next }
		new_r := model.Role{
			company                  = strings.trim_space(dr.company),
			title                    = strings.trim_space(dr.title),
			comp_display             = dr.comp_display,
			pay_max_k                = dr.pay_max_k,
			location                 = dr.location if len(dr.location) > 0 else model.work_mode_label(dr.work_mode),
			work_mode                = dr.work_mode,
			apply_url                = canon_url,
			stage                    = st_enum,
			fit_score                = 75,
			fit_tier                 = .Solid_Fit,
			age_label                = "Today",
			source                   = dr.source_label if len(dr.source_label) > 0 else "URL Import",
			is_new                   = true,
			full_jd_mandate          = dr.full_jd_mandate,
			full_jd_responsibilities = dr.full_jd_responsibilities,
			full_jd_requirements     = dr.full_jd_requirements,
			full_jd_benefits         = dr.full_jd_benefits,
		}
		rid, cerr := store.create_role(st.db_store, profile_id, new_r)
		if !db.error_ok(cerr) {
			return tool_err(call, "Failed to save imported role", allocator)
		}
		st.ai_turn_mutations += 1
		if call.origin == .Direct {
			st.ask_roles_saved_this_turn += 1
		}
		app_state_reload_roles(st)
		_ = app_state_recompute_taste_and_rescore(st, false)
		final_fit := 75
		for r in st.roles {
			if r.id == rid {
				final_fit = r.fit_score
				break
			}
		}
		pill := fmt.tprintf("Imported %s - %s", new_r.company, new_r.title)
		audit_log(st, profile_id, call, "role", rid, pill, "ok")
		sb: strings.Builder
		strings.builder_init_len_cap(&sb, 0, 256, context.temp_allocator)
		strings.write_byte(&sb, '{')
		jnet.json_write_bool_field(&sb, "ok", true, false)
		jnet.json_write_int_field(&sb, "role_id", rid, true)
		jnet.json_write_string_field(&sb, "company", ai.neutralize_web_data_tags(new_r.company), true)
		jnet.json_write_string_field(&sb, "title", ai.neutralize_web_data_tags(new_r.title), true)
		jnet.json_write_string_field(&sb, "comp_display", ai.neutralize_web_data_tags(new_r.comp_display), true)
		jnet.json_write_string_field(&sb, "location", ai.neutralize_web_data_tags(new_r.location), true)
		jnet.json_write_string_field(&sb, "work_mode", model.work_mode_label(new_r.work_mode), true)
		jnet.json_write_int_field(&sb, "fit_score", i64(final_fit), true)
		jnet.json_write_bool_field(&sb, "needs_browser", dr.needs_browser, true)
		if len(strings.trim_space(dr.hybrid_warnings)) > 0 {
			jnet.json_write_string_field(&sb, "hybrid_warnings", ai.neutralize_web_data_tags(dr.hybrid_warnings), true)
		}
		strings.write_byte(&sb, '}')
		return tool_ok(call, strings.to_string(sb), pill, allocator)

	case "run_stale_link_audit":
		apply_closed, _ := arg_bool(&args, "apply_closed")
		if apply_closed && call.after_untrusted_web {
			audit_log(st, profile_id, call, "security", 0, "Blocked run_stale_link_audit(apply_closed=true) after untrusted web content", "blocked")
			return tool_err(call, "Archiving closed roles via run_stale_link_audit(apply_closed=true) is blocked after untrusted web data", allocator)
		}
		updates: []model.Stale_Audit_Update
		checked_cnt := 0
		manual_check_cnt := 0
		from_bridge := false

		sync.mutex_lock(&st.tool_bridge.mu)
		if st.tool_bridge.has_pending_stale_updates {
			updates = st.tool_bridge.pending_stale_updates
			checked_cnt = st.tool_bridge.pending_stale_checked
			manual_check_cnt = st.tool_bridge.pending_stale_manual_check
			st.tool_bridge.pending_stale_updates = nil
			st.tool_bridge.pending_stale_checked = 0
			st.tool_bridge.pending_stale_manual_check = 0
			st.tool_bridge.has_pending_stale_updates = false
			from_bridge = true
		}
		sync.mutex_unlock(&st.tool_bridge.mu)

		defer if len(updates) > 0 {
			u_alloc := st.tool_bridge.allocator if from_bridge else context.allocator
			for i in 0 ..< len(updates) {
				if len(updates[i].stale_reason) > 0 { delete(updates[i].stale_reason, u_alloc) }
			}
			delete(updates, u_alloc)
		}

		if !from_bridge {
			max_v, has_m := arg_i64(&args, "max_checks")
			limit := int(clamp(max_v, 1, 25)) if has_m else 10
			batch := make([dynamic]model.Role, 0, min(limit, len(st.roles)), context.temp_allocator)
			for r in st.roles {
				if len(batch) >= limit { break }
				if r.is_archived || len(strings.trim_space(r.apply_url)) == 0 { continue }
				append(&batch, r)
			}
			opts := hunt.Fetch_Options{
				transport         = st.ai_transport,
				dns_resolver      = st.ai_session.dns_resolver,
				dns_resolver_user = st.ai_session.dns_resolver_user,
			}
			updates = hunt.audit_stale_links(batch[:], opts, &checked_cnt, context.allocator, &manual_check_cnt)
		}

		stale_cnt := 0
		for u in updates {
			if u.is_stale { stale_cnt += 1 }
		}
		if len(updates) > 0 {
			_ = store.update_roles_stale_status(st.db_store, profile_id, updates)
		}
		archived_cnt := 0
		if apply_closed && stale_cnt > 0 {
			if ac, aerr := store.archive_stale_roles(st.db_store, profile_id); db.error_ok(aerr) {
				archived_cnt = ac
			}
		}
		st.ai_turn_mutations += 1
		app_state_reload_roles(st)
		pill := fmt.tprintf("Audited %d links (%d closed, %d manual check)", checked_cnt, stale_cnt, manual_check_cnt) if manual_check_cnt > 0 else fmt.tprintf("Audited %d links (%d closed)", checked_cnt, stale_cnt)
		audit_log(st, profile_id, call, "stale_audit", 0, pill, "ok")
		return tool_ok(call, fmt.tprintf(`{{"ok":true,"checked":%d,"stale_count":%d,"manual_check_count":%d,"archived":%d}}`, checked_cnt, stale_cnt, manual_check_cnt, archived_cnt), pill, allocator)
	}

	return tool_err(call, fmt.tprintf("Unknown app tool: %s", call.name), allocator)
}

@(private="file")
Hybrid_Tool_Ctx :: struct {
	bridge:    ^Tool_Dispatch_Bridge,
	turn_gen:  u64,
	disc_ctx:  ^hunt.Discovery_Tool_Ctx,
	disc_exec: ai.Tool_Executor,
}

@(private="package")
is_research_tool_name :: proc(name: string) -> bool {
	switch name {
	case "search_ats_board",
	     "search_hn_threads",
	     "fetch_job_description",
	     "discover_company_sources",
	     "get_taste_profile",
	     "research_interview_questions":
		return true
	}
	return false
}

@(private="file")
hybrid_tool_execute :: proc(
	user: rawptr,
	call: ai.Tool_Call,
	cancel_flag: ^bool,
	allocator: mem.Allocator,
) -> ai.Tool_Result {
	h := cast(^Hybrid_Tool_Ctx)user
	if h == nil {
		return ai.Tool_Result{
			tool_call_id = strings.clone(call.id, allocator),
			content      = strings.clone("Hybrid tool executor unavailable", allocator),
			is_error     = true,
		}
	}
	if strings.has_prefix(strings.trim_space(call.name), "_") {
		return ai.Tool_Result{
			tool_call_id = strings.clone(call.id, allocator),
			content      = strings.clone("Unknown app tool", allocator),
			is_error     = true,
		}
	}
	if is_research_tool_name(call.name) && h.disc_exec.execute != nil {
		return h.disc_exec.execute(h.disc_exec.user, call, cancel_flag, allocator)
	}

	switch call.name {
	case "inspect_import_file":
		if call.after_untrusted_web {
			return tool_bridge_invoke_gen(h.bridge, h.turn_gen, .Tool_Call, call, 0, cancel_flag, allocator)
		}
		args := parse_tool_args(call.arguments_json, context.temp_allocator)
		path_s, has_p := arg_str(&args, "path")
		if !has_p || len(strings.trim_space(path_s)) == 0 {
			return ai.Tool_Result{
				tool_call_id = strings.clone(call.id, allocator),
				content      = strings.clone("path is required", allocator),
				is_error     = true,
			}
		}
		sheet_s, _ := arg_str(&args, "sheet_name")
		summary, serr, sok := wa_sync.inspect_spreadsheet_file(path_s, sheet_s, allocator, cancel_flag)
		if !sok {
			return ai.Tool_Result{
				tool_call_id = strings.clone(call.id, allocator),
				content      = serr if len(serr) > 0 else strings.clone("Failed to inspect file", allocator),
				is_error     = true,
			}
		}
		if len(serr) > 0 { delete(serr, allocator) }
		return ai.Tool_Result{
			tool_call_id = strings.clone(call.id, allocator),
			content      = summary,
			is_error     = false,
		}

	case "import_spreadsheet_file":
		if call.after_untrusted_web {
			return tool_bridge_invoke_gen(h.bridge, h.turn_gen, .Tool_Call, call, 0, cancel_flag, allocator)
		}
		args := parse_tool_args(call.arguments_json, context.temp_allocator)
		path_s, has_p := arg_str(&args, "path")
		if !has_p || len(strings.trim_space(path_s)) == 0 {
			return ai.Tool_Result{
				tool_call_id = strings.clone(call.id, allocator),
				content      = strings.clone("path is required", allocator),
				is_error     = true,
			}
		}
		col_map, _ := arg_str(&args, "column_map_json")
		sheet_s, _ := arg_str(&args, "sheet_name")
		b := h.bridge
		entries, sk, cerr, cok := wa_sync.convert_spreadsheet_to_roles(path_s, col_map, sheet_s, b.allocator, cancel_flag)
		if !cok {
			msg := strings.clone(cerr if len(cerr) > 0 else "Failed to convert spreadsheet", allocator)
			if len(cerr) > 0 { delete(cerr, b.allocator) }
			return ai.Tool_Result{
				tool_call_id = strings.clone(call.id, allocator),
				content      = msg,
				is_error     = true,
			}
		}
		if len(cerr) > 0 { delete(cerr, b.allocator) }
		sync.mutex_lock(&b.mu)
		if b.cancelled || (h.turn_gen != 0 && b.turn_gen != h.turn_gen) || (cancel_flag != nil && sync.atomic_load(cancel_flag)) {
			sync.mutex_unlock(&b.mu)
			for i in 0 ..< len(entries) { model.destroy_csv_role_import(&entries[i], b.allocator) }
			delete(entries, b.allocator)
			return ai.Tool_Result{
				tool_call_id = strings.clone(call.id, allocator),
				content      = strings.clone("Tool execution cancelled", allocator),
				is_error     = true,
			}
		}
		if b.has_pending_sheet_entries {
			for i in 0 ..< len(b.pending_sheet_entries) { model.destroy_csv_role_import(&b.pending_sheet_entries[i], b.allocator) }
			delete(b.pending_sheet_entries, b.allocator)
		}
		b.pending_sheet_entries = entries
		b.pending_sheet_skipped = sk
		b.has_pending_sheet_entries = true
		sync.mutex_unlock(&b.mu)
		return tool_bridge_invoke_gen(b, h.turn_gen, .Tool_Call, call, 0, cancel_flag, allocator)

	case "import_role_from_url":
		args := parse_tool_args(call.arguments_json, context.temp_allocator)
		url_s, has_u := arg_str(&args, "url")
		if !has_u || len(strings.trim_space(url_s)) == 0 {
			return ai.Tool_Result{
				tool_call_id = strings.clone(call.id, allocator),
				content      = strings.clone("url is required", allocator),
				is_error     = true,
			}
		}
		b := h.bridge
		opts := hunt.Fetch_Options{cancel_flag = cancel_flag}
		if h.disc_ctx != nil {
			opts.transport = h.disc_ctx.transport
			opts.dns_resolver = h.disc_ctx.dns_resolver
			opts.dns_resolver_user = h.disc_ctx.dns_resolver_user
		}
		dr, srcs, ferr, fok := hunt.fetch_and_extract_role_from_url(url_s, opts, b.allocator)
		for i in 0 ..< len(srcs) { model.destroy_job_source(&srcs[i], b.allocator) }
		if len(srcs) > 0 { delete(srcs, b.allocator) }
		if !fok && !dr.captcha_detected && !dr.is_closed && !dr.needs_browser {
			hunt.destroy_discovered_role(&dr, b.allocator)
			msg := strings.clone(ferr if len(ferr) > 0 else "Failed to extract role from URL", allocator)
			if len(ferr) > 0 { delete(ferr, b.allocator) }
			return ai.Tool_Result{
				tool_call_id = strings.clone(call.id, allocator),
				content      = msg,
				is_error     = true,
			}
		}
		if len(ferr) > 0 { delete(ferr, b.allocator) }
		sync.mutex_lock(&b.mu)
		if b.cancelled || (h.turn_gen != 0 && b.turn_gen != h.turn_gen) || (cancel_flag != nil && sync.atomic_load(cancel_flag)) {
			sync.mutex_unlock(&b.mu)
			hunt.destroy_discovered_role(&dr, b.allocator)
			return ai.Tool_Result{
				tool_call_id = strings.clone(call.id, allocator),
				content      = strings.clone("Tool execution cancelled", allocator),
				is_error     = true,
			}
		}
		if b.has_pending_url_role {
			hunt.destroy_discovered_role(&b.pending_url_role, b.allocator)
		}
		b.pending_url_role = dr
		b.has_pending_url_role = true
		sync.mutex_unlock(&b.mu)
		return tool_bridge_invoke_gen(b, h.turn_gen, .Tool_Call, call, 0, cancel_flag, allocator)

	case "run_stale_link_audit":
		args := parse_tool_args(call.arguments_json, context.temp_allocator)
		apply_closed, _ := arg_bool(&args, "apply_closed")
		if apply_closed && call.after_untrusted_web {
			return tool_bridge_invoke_gen(h.bridge, h.turn_gen, .Tool_Call, call, 0, cancel_flag, allocator)
		}
		max_v, has_m := arg_i64(&args, "max_checks")
		limit := int(clamp(max_v, 1, 25)) if has_m else 10
		b := h.bridge
		snap_res := tool_bridge_invoke_gen(b, h.turn_gen, .Stale_Audit_Snapshot, call, limit, cancel_flag, context.temp_allocator)
		if snap_res.is_error {
			return ai.Tool_Result{
				tool_call_id = strings.clone(call.id, allocator),
				content      = strings.clone(snap_res.content, allocator),
				is_error     = true,
			}
		}
		sync.mutex_lock(&b.mu)
		audit_roles := b.pending_audit_roles
		b.pending_audit_roles = nil
		sync.mutex_unlock(&b.mu)
		defer if len(audit_roles) > 0 {
			for i in 0 ..< len(audit_roles) { model.destroy_role(&audit_roles[i], b.allocator) }
			delete(audit_roles, b.allocator)
		}
		opts := hunt.Fetch_Options{cancel_flag = cancel_flag}
		if h.disc_ctx != nil {
			opts.transport = h.disc_ctx.transport
			opts.dns_resolver = h.disc_ctx.dns_resolver
			opts.dns_resolver_user = h.disc_ctx.dns_resolver_user
		}
		checked_cnt := 0
		manual_check_cnt := 0
		updates := hunt.audit_stale_links(audit_roles, opts, &checked_cnt, b.allocator, &manual_check_cnt)
		sync.mutex_lock(&b.mu)
		if b.cancelled || (h.turn_gen != 0 && b.turn_gen != h.turn_gen) || (cancel_flag != nil && sync.atomic_load(cancel_flag)) {
			sync.mutex_unlock(&b.mu)
			for i in 0 ..< len(updates) {
				if len(updates[i].stale_reason) > 0 { delete(updates[i].stale_reason, b.allocator) }
			}
			delete(updates, b.allocator)
			return ai.Tool_Result{
				tool_call_id = strings.clone(call.id, allocator),
				content      = strings.clone("Tool execution cancelled", allocator),
				is_error     = true,
			}
		}
		if b.has_pending_stale_updates {
			for i in 0 ..< len(b.pending_stale_updates) {
				if len(b.pending_stale_updates[i].stale_reason) > 0 { delete(b.pending_stale_updates[i].stale_reason, b.allocator) }
			}
			delete(b.pending_stale_updates, b.allocator)
		}
		b.pending_stale_updates = updates
		b.pending_stale_checked = checked_cnt
		b.pending_stale_manual_check = manual_check_cnt
		b.has_pending_stale_updates = true
		sync.mutex_unlock(&b.mu)
		return tool_bridge_invoke_gen(b, h.turn_gen, .Tool_Call, call, 0, cancel_flag, allocator)
	}

	return tool_bridge_invoke_gen(h.bridge, h.turn_gen, .Tool_Call, call, 0, cancel_flag, allocator)
}

@(private="file")
hybrid_tool_destroy :: proc(user: rawptr, allocator: mem.Allocator) {
	h := cast(^Hybrid_Tool_Ctx)user
	if h == nil {
		return
	}
	if h.disc_exec.destroy_user != nil && h.disc_exec.user != nil {
		h.disc_exec.destroy_user(h.disc_exec.user, allocator)
		h.disc_exec.user = nil
	}
	h.disc_ctx = nil
	free(h, allocator)
}

make_hybrid_app_tool_executor :: proc(
	st: ^App_State,
	disc_ctx: ^hunt.Discovery_Tool_Ctx,
) -> ai.Tool_Executor {
	sync.mutex_lock(&st.tool_bridge.mu)
	gen := st.tool_bridge.turn_gen
	sync.mutex_unlock(&st.tool_bridge.mu)
	h := new(Hybrid_Tool_Ctx, st.allocator)
	h^ = Hybrid_Tool_Ctx{
		bridge    = &st.tool_bridge,
		turn_gen  = gen,
		disc_ctx  = disc_ctx,
		disc_exec = hunt.make_discovery_tool_executor(disc_ctx, true),
	}
	return ai.Tool_Executor{
		user         = h,
		execute      = hybrid_tool_execute,
		destroy_user = hybrid_tool_destroy,
	}
}
