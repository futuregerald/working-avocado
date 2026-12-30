package ai

import "core:fmt"
import "core:mem"
import "core:strings"
import jnet "jatelo:net"

ACP_ACTION_OPEN_TAG  :: "<working_avocado_action>"
ACP_ACTION_CLOSE_TAG :: "</working_avocado_action>"

is_untrusted_web_tool :: proc(name: string) -> bool {
	switch name {
	case "search_ats_board",
	     "search_hn_threads",
	     "fetch_job_description",
	     "discover_company_sources",
	     "research_interview_questions",
	     "import_role_from_url",
	     "run_stale_link_audit":
		return true
	}
	return false
}

is_mutation_tool :: proc(name: string) -> bool {
	switch name {
	case "set_role_stage",
	     "set_role_feedback",
	     "update_role_fields",
	     "create_role",
	     "archive_stale_roles",
	     "add_or_update_note",
	     "delete_note",
	     "update_offer_details",
	     "add_offer_vault_text",
	     "save_cover_letter",
	     "update_resume_text",
	     "add_or_toggle_prep_item",
	     "manage_job_source",
	     "configure_schedule",
	     "update_ui_state",
	     "manage_blocklist",
	     "import_spreadsheet_file",
	     "import_role_from_url",
	     "update_agent_instructions",
	     "run_stale_link_audit":
		return true
	}
	return false
}

is_sensitive_mutation_tool :: proc(name: string) -> bool {
	switch name {
	case "update_resume_text",
	     "configure_schedule",
	     "delete_note",
	     "manage_job_source",
	     "archive_stale_roles",
	     "manage_blocklist",
	     "import_spreadsheet_file",
	     "update_agent_instructions":
		return true
	}
	return false
}

app_read_tool_defs :: proc(allocator := context.temp_allocator) -> []Tool_Def {
	defs := make([]Tool_Def, 9, allocator)
	defs[0] = Tool_Def{
		name              = "list_roles",
		description       = "List roles in the active workspace with optional stage, fit, work_mode, or text filter.",
		input_schema_json = `{"type":"object","properties":{"stage":{"type":"string"},"fit":{"type":"string","enum":["All","Solid Fit","Stretch"]},"work_mode":{"type":"string","enum":["Any","Remote","Hybrid"]},"search":{"type":"string"},"limit":{"type":"integer"}}}`,
	}
	defs[1] = Tool_Def{
		name              = "get_role_detail",
		description       = "Get full role details, JD, prep items, offer numbers, and opted-in notes for a role by role_id or company name.",
		input_schema_json = `{"type":"object","properties":{"role_id":{"type":"integer"},"company":{"type":"string"}}}`,
	}
	defs[2] = Tool_Def{
		name              = "get_market_trends",
		description       = "Compute compensation distribution, stage funnel, source counts, and top missing skills across active roles.",
		input_schema_json = `{"type":"object","properties":{}}`,
	}
	defs[3] = Tool_Def{
		name              = "get_schedules",
		description       = "List configured automated hunt schedules and recent scheduled run history for the active profile.",
		input_schema_json = `{"type":"object","properties":{}}`,
	}
	defs[4] = Tool_Def{
		name              = "get_app_state",
		description       = "Return current view, selected role, active filters, profile summary, provider display name, theme, and voice STT mode (never secrets).",
		input_schema_json = `{"type":"object","properties":{}}`,
	}
	defs[5] = Tool_Def{
		name              = "list_profiles",
		description       = "List available local workspaces (id, slug, display_name, subtitle).",
		input_schema_json = `{"type":"object","properties":{}}`,
	}
	defs[6] = Tool_Def{
		name              = "search_app_docs",
		description       = "Search Working Avocado's embedded User Guide and Job-Search Playbook for features, settings, shortcuts, workflows, or troubleshooting.",
		input_schema_json = `{"type":"object","properties":{"query":{"type":"string"},"section":{"type":"string"}},"required":["query"]}`,
	}
	defs[7] = Tool_Def{
		name              = "inspect_import_file",
		description       = "Inspect a local .csv, .tsv, .xlsx, or .json spreadsheet returning only sheet names, headers, row count, up to 5 sample rows, and suggested column mapping.",
		input_schema_json = `{"type":"object","properties":{"path":{"type":"string"},"sheet_name":{"type":"string"}},"required":["path"]}`,
	}
	defs[8] = Tool_Def{
		name              = "get_agent_context",
		description       = "Get active profile's custom agent instructions, attachment filename metadata (never full local paths or secrets), enabled blocklist rules, and saved job sources.",
		input_schema_json = `{"type":"object","properties":{}}`,
	}
	return defs
}

app_mutation_tool_defs :: proc(allocator := context.temp_allocator) -> []Tool_Def {
	defs := make([]Tool_Def, 20, allocator)
	defs[0] = Tool_Def{
		name              = "set_role_stage",
		description       = "Move a role to Up Next, Applied, Interviewing, or Offer (lookup by role_id or company).",
		input_schema_json = `{"type":"object","properties":{"role_id":{"type":"integer"},"company":{"type":"string"},"stage":{"type":"string","enum":["Up Next","Applied","Interviewing","Offer"]},"stage_note":{"type":"string"}},"required":["stage"]}`,
	}
	defs[1] = Tool_Def{
		name              = "set_role_feedback",
		description       = "Record like, pass, or none feedback on a role and recompute taste fit scores.",
		input_schema_json = `{"type":"object","properties":{"role_id":{"type":"integer"},"company":{"type":"string"},"kind":{"type":"string","enum":["like","pass","none"]},"reason":{"type":"string"}},"required":["kind"]}`,
	}
	defs[2] = Tool_Def{
		name              = "update_role_fields",
		description       = "Update editable fields (company, title, comp_display, pay_max_k, location, work_mode, apply_url, stage_note, org_note, why_fits, stretch_note) on an existing role.",
		input_schema_json = `{"type":"object","properties":{"role_id":{"type":"integer"},"company":{"type":"string"},"new_company":{"type":"string"},"title":{"type":"string"},"comp_display":{"type":"string"},"pay_max_k":{"type":"integer"},"location":{"type":"string"},"work_mode":{"type":"string","enum":["Remote","Hybrid","Onsite"]},"apply_url":{"type":"string"},"stage_note":{"type":"string"},"org_note":{"type":"string"},"why_fits":{"type":"string"},"stretch_note":{"type":"string"}}}`,
	}
	defs[3] = Tool_Def{
		name              = "create_role",
		description       = "Create a new tracked role in the active workspace.",
		input_schema_json = `{"type":"object","properties":{"company":{"type":"string"},"title":{"type":"string"},"comp_display":{"type":"string"},"pay_max_k":{"type":"integer"},"location":{"type":"string"},"work_mode":{"type":"string","enum":["Remote","Hybrid","Onsite"]},"apply_url":{"type":"string"},"stage":{"type":"string","enum":["Up Next","Applied","Interviewing","Offer"]},"why_fits":{"type":"string"}},"required":["company","title"]}`,
	}
	defs[4] = Tool_Def{
		name              = "archive_stale_roles",
		description       = "Archive roles currently flagged as stale in the active workspace.",
		input_schema_json = `{"type":"object","properties":{}}`,
	}
	defs[5] = Tool_Def{
		name              = "add_or_update_note",
		description       = "Create or update a private note on a role. Defaults ai_learn to false; setting ai_learn=true requires explicit_user_opt_in=true.",
		input_schema_json = `{"type":"object","properties":{"role_id":{"type":"integer"},"company":{"type":"string"},"note_id":{"type":"integer"},"body":{"type":"string"},"ai_learn":{"type":"boolean"},"explicit_user_opt_in":{"type":"boolean"}},"required":["body"]}`,
	}
	defs[6] = Tool_Def{
		name              = "delete_note",
		description       = "Delete a note by note_id in the active workspace.",
		input_schema_json = `{"type":"object","properties":{"note_id":{"type":"integer"}},"required":["note_id"]}`,
	}
	defs[7] = Tool_Def{
		name              = "update_offer_details",
		description       = "Update structured offer numbers (base_salary, annual_bonus, sign_on, equity, deadline, benefits, notes) for a role.",
		input_schema_json = `{"type":"object","properties":{"role_id":{"type":"integer"},"company":{"type":"string"},"base_salary":{"type":"integer"},"annual_bonus":{"type":"integer"},"sign_on":{"type":"integer"},"equity":{"type":"string"},"deadline":{"type":"string"},"benefits":{"type":"string"},"notes":{"type":"string"}}}`,
	}
	defs[8] = Tool_Def{
		name              = "add_offer_vault_text",
		description       = "Add a text entry to a role's Offer Vault. Defaults ai_learn to false; ai_learn=true requires explicit_user_opt_in=true.",
		input_schema_json = `{"type":"object","properties":{"role_id":{"type":"integer"},"company":{"type":"string"},"title":{"type":"string"},"category":{"type":"string"},"content":{"type":"string"},"ai_learn":{"type":"boolean"},"explicit_user_opt_in":{"type":"boolean"}},"required":["title","content"]}`,
	}
	defs[9] = Tool_Def{
		name              = "save_cover_letter",
		description       = "Save or update the cover letter text for a role.",
		input_schema_json = `{"type":"object","properties":{"role_id":{"type":"integer"},"company":{"type":"string"},"body":{"type":"string"}},"required":["body"]}`,
	}
	defs[10] = Tool_Def{
		name              = "update_resume_text",
		description       = "Replace the active workspace primary resume pasted text and re-score tracked roles.",
		input_schema_json = `{"type":"object","properties":{"body_text":{"type":"string"}},"required":["body_text"]}`,
	}
	defs[11] = Tool_Def{
		name              = "add_or_toggle_prep_item",
		description       = "Add a new interview prep question or improvement item, or toggle done on an existing prep_id.",
		input_schema_json = `{"type":"object","properties":{"role_id":{"type":"integer"},"company":{"type":"string"},"prep_id":{"type":"integer"},"done":{"type":"boolean"},"kind":{"type":"string","enum":["question","improvement"]},"prompt":{"type":"string"},"hint":{"type":"string"}}}`,
	}
	defs[12] = Tool_Def{
		name              = "manage_job_source",
		description       = "Add, enable, disable, or delete a job discovery source (ashby, greenhouse, lever, hn_algolia, careers_url, rss_blog).",
		input_schema_json = `{"type":"object","properties":{"action":{"type":"string","enum":["add","enable","disable","delete"]},"source_id":{"type":"integer"},"kind":{"type":"string","enum":["ashby","greenhouse","lever","hn_algolia","careers_url","rss_blog"]},"slug_or_url":{"type":"string"},"label":{"type":"string"}},"required":["action"]}`,
	}
	defs[13] = Tool_Def{
		name              = "configure_schedule",
		description       = "Create, update, enable, disable, delete, or trigger an automated scheduled job hunt.",
		input_schema_json = `{"type":"object","properties":{"action":{"type":"string","enum":["create","update","enable","disable","delete","run_now"]},"schedule_id":{"type":"integer"},"name":{"type":"string"},"cadence":{"type":"string","enum":["daily","weekdays","weekly","interval_hours"]},"run_hour":{"type":"integer"},"run_minute":{"type":"integer"},"weekday":{"type":"integer"},"interval_hours":{"type":"integer"},"include_stale_audit":{"type":"boolean"},"custom_queries":{"type":"string"},"enabled":{"type":"boolean"}},"required":["action"]}`,
	}
	defs[14] = Tool_Def{
		name              = "update_ui_state",
		description       = "Switch workbench view, search query, fit/work/recency/stage filters, sort, selected role, profile switch, dark theme, or reduced motion.",
		input_schema_json = `{"type":"object","properties":{"view":{"type":"string","enum":["workbench","kanban","resumes","offers","trends"]},"search":{"type":"string"},"fit":{"type":"string","enum":["All","Solid Fit","Stretch"]},"work_mode":{"type":"string","enum":["Any","Remote","Hybrid"]},"recency":{"type":"string","enum":["Any","3d","7d"]},"stage":{"type":"string"},"sort":{"type":"string"},"select_role_id":{"type":"integer"},"select_company":{"type":"string"},"profile_slug":{"type":"string"},"dark_theme":{"type":"boolean"},"reduced_motion":{"type":"boolean"}}}`,
	}
	defs[15] = Tool_Def{
		name              = "manage_blocklist",
		description       = "Add, enable, disable, or delete a wildcard blocklist rule (scope: any|company|domain|title, case-insensitive * and ? globs).",
		input_schema_json = `{"type":"object","properties":{"action":{"type":"string","enum":["add","enable","disable","delete"]},"scope":{"type":"string","enum":["any","company","domain","title"]},"pattern":{"type":"string"},"rule_id":{"type":"integer"},"note":{"type":"string"}},"required":["action"]}`,
	}
	defs[16] = Tool_Def{
		name              = "import_spreadsheet_file",
		description       = "Bulk-import roles from a local .csv, .tsv, .xlsx, or .json spreadsheet using a JSON column map, enforcing blocklist, canonical URL dedupe, and ai_learn=false.",
		input_schema_json = `{"type":"object","properties":{"path":{"type":"string"},"column_map_json":{"type":"string"},"sheet_name":{"type":"string"}},"required":["path","column_map_json"]}`,
	}
	defs[17] = Tool_Def{
		name              = "import_role_from_url",
		description       = "Fetch and extract a public HTTPS Ashby, Greenhouse, Lever, or company careers URL with SSRF protection, check blocklist/dedupe, score fit, and save to SQLite.",
		input_schema_json = `{"type":"object","properties":{"url":{"type":"string"},"stage":{"type":"string","enum":["Up Next","Applied","Interviewing","Offer"]},"company_override":{"type":"string"},"title_override":{"type":"string"}},"required":["url"]}`,
	}
	defs[18] = Tool_Def{
		name              = "update_agent_instructions",
		description       = "Save or replace the active profile's standing Custom Agent Instructions (up to 8192 bytes, encrypted at rest).",
		input_schema_json = `{"type":"object","properties":{"instructions":{"type":"string"}},"required":["instructions"]}`,
	}
	defs[19] = Tool_Def{
		name              = "run_stale_link_audit",
		description       = "Audit unchecked or open role apply URLs for liveness (default max_checks=10, max 25) and optionally archive confirmed closed/404 roles when apply_closed=true.",
		input_schema_json = `{"type":"object","properties":{"max_checks":{"type":"integer"},"apply_closed":{"type":"boolean"}}}`,
	}
	return defs
}

all_app_tool_defs :: proc(allocator := context.temp_allocator) -> []Tool_Def {
	disc := discovery_tool_defs(context.temp_allocator)
	reads := app_read_tool_defs(context.temp_allocator)
	muts := app_mutation_tool_defs(context.temp_allocator)
	total := len(disc) + len(reads) + len(muts)
	out := make([]Tool_Def, total, allocator)
	pos := 0
	for d in disc {
		out[pos] = d
		pos += 1
	}
	for r in reads {
		out[pos] = r
		pos += 1
	}
	for m in muts {
		out[pos] = m
		pos += 1
	}
	return out
}

@(private="file")
ascii_lower_ta :: proc(c: u8) -> u8 {
	if c >= 'A' && c <= 'Z' {
		return c + 32
	}
	return c
}

@(private="file")
ci_starts_with_ta :: proc(s: string, pos: int, needle_lower: string) -> bool {
	if pos + len(needle_lower) > len(s) {
		return false
	}
	for i in 0 ..< len(needle_lower) {
		if ascii_lower_ta(s[pos + i]) != needle_lower[i] {
			return false
		}
	}
	return true
}

@(private="file")
ci_find_ta :: proc(s: string, start: int, needle_lower: string) -> int {
	if len(needle_lower) == 0 || start >= len(s) {
		return -1
	}
	limit := len(s) - len(needle_lower)
	for i := start; i <= limit; i += 1 {
		if ci_starts_with_ta(s, i, needle_lower) {
			return i
		}
	}
	return -1
}

@(private="file")
parse_acp_action_json :: proc(raw_json: string, idx: int, allocator: mem.Allocator) -> (Tool_Call, bool) {
	trimmed := strings.trim_space(raw_json)
	if len(trimmed) == 0 {
		return {}, false
	}
	sc := jnet.json_scanner_init(trimmed)
	if !jnet.json_expect_byte(&sc, '{') {
		return {}, false
	}
	tool_name := ""
	args_raw := ""
	first := true
	for key, ok := jnet.json_object_next(&sc, &first, context.temp_allocator); ok; key, ok = jnet.json_object_next(&sc, &first, context.temp_allocator) {
		switch key {
		case "name", "tool":
			if v, vok := jnet.json_read_string(&sc, context.temp_allocator); vok {
				tool_name = strings.trim_space(v)
			} else {
				return {}, false
			}
		case "arguments", "args":
			jnet.json_skip_ws(&sc)
			start := sc.pos
			if !jnet.json_skip_value(&sc) {
				return {}, false
			}
			args_raw = strings.trim_space(sc.src[start:sc.pos])
		case:
			if !jnet.json_skip_value(&sc) {
				return {}, false
			}
		}
	}
	if sc.err || len(tool_name) == 0 {
		return {}, false
	}
	if len(args_raw) == 0 {
		args_raw = "{}"
	}
	return Tool_Call{
		id             = fmt.aprintf("acp-act-%d", idx + 1, allocator = allocator),
		name           = strings.clone(tool_name, allocator),
		arguments_json = strings.clone(args_raw, allocator),
		origin         = .ACP,
	}, true
}

extract_acp_action_blocks :: proc(
	text: string,
	allocator := context.allocator,
) -> (calls: []Tool_Call, clean_text: string) {
	if len(text) == 0 {
		return nil, ""
	}
	found := make([dynamic]Tool_Call, 0, 4, allocator)
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(text), allocator)

	pos := 0
	for pos < len(text) {
		open_idx := ci_find_ta(text, pos, ACP_ACTION_OPEN_TAG)
		if open_idx < 0 {
			strings.write_string(&sb, text[pos:])
			break
		}
		if open_idx > pos {
			strings.write_string(&sb, text[pos:open_idx])
		}
		body_start := open_idx + len(ACP_ACTION_OPEN_TAG)
		close_idx := ci_find_ta(text, body_start, ACP_ACTION_CLOSE_TAG)
		if close_idx < 0 {
			break
		}
		payload := text[body_start:close_idx]
		if tc, ok := parse_acp_action_json(payload, len(found), allocator); ok {
			append(&found, tc)
		}
		pos = close_idx + len(ACP_ACTION_CLOSE_TAG)
	}

	out_text := strings.to_string(sb)
	if len(found) == 0 {
		delete(found)
		return nil, out_text
	}
	return found[:], out_text
}

ACP_Action_Stream_Filter :: struct {
	pending:   [dynamic]u8,
	in_action: bool,
	allocator: mem.Allocator,
}

acp_stream_filter_init :: proc(f: ^ACP_Action_Stream_Filter, allocator := context.allocator) {
	if f == nil {
		return
	}
	f^ = ACP_Action_Stream_Filter{
		pending   = make([dynamic]u8, 0, 64, allocator),
		in_action = false,
		allocator = allocator,
	}
}

acp_stream_filter_destroy :: proc(f: ^ACP_Action_Stream_Filter) {
	if f == nil {
		return
	}
	delete(f.pending)
	f.pending = nil
	f.in_action = false
}

@(private="file")
is_ci_prefix_of_tag :: proc(buf: []u8, tag_lower: string) -> bool {
	if len(buf) > len(tag_lower) {
		return false
	}
	for i in 0 ..< len(buf) {
		if ascii_lower_ta(buf[i]) != tag_lower[i] {
			return false
		}
	}
	return true
}

acp_stream_filter_push :: proc(
	f: ^ACP_Action_Stream_Filter,
	chunk: string,
	sink: Event_Sink_Proc,
	sink_user: rawptr,
) {
	if f == nil || len(chunk) == 0 {
		return
	}
	emit_sb: strings.Builder
	strings.builder_init_len_cap(&emit_sb, 0, len(chunk) + len(f.pending), context.temp_allocator)

	for i in 0 ..< len(chunk) {
		ch := chunk[i]
		if f.in_action {
			append(&f.pending, ch)
			clen := len(ACP_ACTION_CLOSE_TAG)
			if len(f.pending) >= clen {
				tail := string(f.pending[len(f.pending) - clen:])
				if ci_starts_with_ta(tail, 0, ACP_ACTION_CLOSE_TAG) {
					clear(&f.pending)
					f.in_action = false
				} else if len(f.pending) > clen * 2 {
					keep := clen - 1
					copy(f.pending[:keep], f.pending[len(f.pending) - keep:])
					resize(&f.pending, keep)
				}
			}
			continue
		}

		if len(f.pending) == 0 {
			if ch == '<' {
				append(&f.pending, ch)
			} else {
				strings.write_byte(&emit_sb, ch)
			}
			continue
		}

		append(&f.pending, ch)
		if is_ci_prefix_of_tag(f.pending[:], ACP_ACTION_OPEN_TAG) {
			if len(f.pending) == len(ACP_ACTION_OPEN_TAG) {
				clear(&f.pending)
				f.in_action = true
			}
		} else {
			if ch == '<' {
				strings.write_bytes(&emit_sb, f.pending[:len(f.pending) - 1])
				clear(&f.pending)
				append(&f.pending, ch)
			} else {
				strings.write_bytes(&emit_sb, f.pending[:])
				clear(&f.pending)
			}
		}
	}

	if strings.builder_len(emit_sb) > 0 && sink != nil {
		sink(sink_user, Stream_Event{kind = .Delta, text = strings.to_string(emit_sb)})
	}
}

acp_stream_filter_flush :: proc(
	f: ^ACP_Action_Stream_Filter,
	sink: Event_Sink_Proc,
	sink_user: rawptr,
) {
	if f == nil {
		return
	}
	if !f.in_action && len(f.pending) > 0 && sink != nil {
		sink(sink_user, Stream_Event{kind = .Delta, text = string(f.pending[:])})
	}
	clear(&f.pending)
	f.in_action = false
}
