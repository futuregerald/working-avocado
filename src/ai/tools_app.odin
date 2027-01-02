package ai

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
	     "run_stale_link_audit",
	     "update_profile_search_prefs",
	     "record_discovery_memory":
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
	defs := make([]Tool_Def, 10, allocator)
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
	defs[9] = Tool_Def{
		name              = "search_discovery_memory",
		description       = "Search profile-scoped discovery memory: checked non-board leads, evaluated/rejected/held/closed roles, tracked roles, due held roles, and due careers URLs for rotation.",
		input_schema_json = `{"type":"object","properties":{"query":{"type":"string"},"due_days":{"type":"integer"},"limit":{"type":"integer"}}}`,
	}
	return defs
}

app_mutation_tool_defs :: proc(allocator := context.temp_allocator) -> []Tool_Def {
	defs := make([]Tool_Def, 22, allocator)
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
		description       = "Add, enable, disable, or delete a job discovery source (ashby, greenhouse, lever, smartrecruiters, workable, recruitee, pinpoint, hn_algolia, careers_url, rss_blog).",
		input_schema_json = `{"type":"object","properties":{"action":{"type":"string","enum":["add","enable","disable","delete"]},"source_id":{"type":"integer"},"kind":{"type":"string","enum":["ashby","greenhouse","lever","smartrecruiters","workable","recruitee","pinpoint","hn_algolia","careers_url","rss_blog"]},"slug_or_url":{"type":"string"},"label":{"type":"string"}},"required":["action"]}`,
	}
	defs[13] = Tool_Def{
		name              = "configure_schedule",
		description       = "Create, update, enable, disable, delete, or trigger an automated scheduled job hunt.",
		input_schema_json = `{"type":"object","properties":{"action":{"type":"string","enum":["create","update","enable","disable","delete","run_now"]},"schedule_id":{"type":"integer"},"name":{"type":"string"},"cadence":{"type":"string","enum":["daily","weekdays","weekly","interval_hours"]},"run_hour":{"type":"integer"},"run_minute":{"type":"integer"},"weekday":{"type":"integer"},"interval_hours":{"type":"integer"},"include_stale_audit":{"type":"boolean"},"custom_queries":{"type":"string"},"enabled":{"type":"boolean"}},"required":["action"]}`,
	}
	defs[14] = Tool_Def{
		name              = "update_ui_state",
		description       = "Switch workbench view, search query, fit/work/recency/stage filters, sort, selected role, profile switch, dark theme, or reduced motion.",
		input_schema_json = `{"type":"object","properties":{"view":{"type":"string","enum":["home","workbench","kanban","resumes","offers","trends"]},"search":{"type":"string"},"fit":{"type":"string","enum":["All","Solid Fit","Stretch"]},"work_mode":{"type":"string","enum":["Any","Remote","Hybrid"]},"recency":{"type":"string","enum":["Any","3d","7d"]},"stage":{"type":"string"},"sort":{"type":"string"},"select_role_id":{"type":"integer"},"select_company":{"type":"string"},"profile_slug":{"type":"string"},"dark_theme":{"type":"boolean"},"reduced_motion":{"type":"boolean"}}}`,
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
		description       = "Fetch and extract a public HTTPS Ashby, Greenhouse, Lever, SmartRecruiters, Workable, Recruitee, Pinpoint, or company careers URL with SSRF protection and JSON-LD/CAPTCHA/closed checks, check blocklist/dedupe, score fit, and save to SQLite.",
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
	defs[20] = Tool_Def{
		name              = "update_profile_search_prefs",
		description       = "Save or update the active profile's target role, preferred location or work mode, and minimum compensation floor (also syncing scoring taste).",
		input_schema_json = `{"type":"object","properties":{"target_role":{"type":"string"},"target_location":{"type":"string"},"target_min_comp":{"type":"string"}}}`,
	}
	defs[21] = Tool_Def{
		name              = "record_discovery_memory",
		description       = "Record a checked non-board lead (kind='lead') or an evaluated/rejected/held/closed role (kind='role') in profile-scoped discovery memory with optional cooldown recheck_days.",
		input_schema_json = `{"type":"object","properties":{"kind":{"type":"string","enum":["lead","role"]},"lead_key":{"type":"string"},"channel":{"type":"string"},"source":{"type":"string"},"title":{"type":"string"},"url":{"type":"string"},"summary":{"type":"string"},"companies_mentioned":{"type":"string"},"company":{"type":"string"},"status":{"type":"string","enum":["rejected","held_reach","held_runner_up","closed"]},"reason":{"type":"string"},"recheck_days":{"type":"integer"}},"required":["kind"]}`,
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

is_known_app_tool :: proc(name: string) -> bool {
	if len(name) == 0 {
		return false
	}
	defs := all_app_tool_defs(context.temp_allocator)
	for d in defs {
		if d.name == name {
			return true
		}
	}
	return false
}
