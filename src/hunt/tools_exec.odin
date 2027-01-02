package hunt

import "core:fmt"
import "core:mem"
import "core:strings"
import jnet "jatelo:net"
import "../ai"
import "../model"

Discovery_Tool_Ctx :: struct {
	transport:        jnet.Transport,
	dns_resolver:     ai.DNS_Resolver_Proc,
	dns_resolver_user: rawptr,
	taste_summary:    string,
	profile_subtitle: string,
}

destroy_discovery_tool_ctx :: proc(ctx: ^Discovery_Tool_Ctx, alloc := context.allocator) {
	if ctx == nil {
		return
	}
	if len(ctx.taste_summary) > 0 { delete(ctx.taste_summary, alloc); ctx.taste_summary = "" }
	if len(ctx.profile_subtitle) > 0 { delete(ctx.profile_subtitle, alloc); ctx.profile_subtitle = "" }
	free(ctx, alloc)
}

@(private="file")
destroy_discovery_tool_ctx_raw :: proc(user: rawptr, alloc: mem.Allocator) {
	destroy_discovery_tool_ctx(cast(^Discovery_Tool_Ctx)user, alloc)
}

@(private="file")
extract_json_string_arg :: proc(args_json: string, wanted_key: string, allocator := context.temp_allocator) -> (string, bool) {
	sc := jnet.json_scanner_init(args_json)
	if !jnet.json_expect_byte(&sc, '{') {
		return "", false
	}
	first := true
	for k, ok := jnet.json_object_next(&sc, &first, context.temp_allocator); ok; k, ok = jnet.json_object_next(&sc, &first, context.temp_allocator) {
		if k == wanted_key {
			ch, pok := jnet.json_peek_byte(&sc)
			if pok && ch == '"' {
				return jnet.json_read_string(&sc, allocator)
			}
			_ = jnet.json_skip_value(&sc)
			return "", false
		}
		_ = jnet.json_skip_value(&sc)
	}
	return "", false
}

@(private="file")
format_discovered_roles_summary :: proc(roles: []Discovered_Role, allocator: mem.Allocator) -> string {
	if len(roles) == 0 {
		return strings.clone("No open roles found.", allocator)
	}
	limit := min(len(roles), 15)
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, limit * 160 + 64, allocator)
	fmt.sbprintf(&sb, "Found %d postings (showing up to %d):\n", len(roles), limit)
	for i in 0 ..< limit {
		r := roles[i]
		fmt.sbprintf(&sb, "- %s | %s | %s", r.company, r.title, r.location)
		if len(r.comp_display) > 0 {
			fmt.sbprintf(&sb, " | %s", r.comp_display)
		}
		if len(r.apply_url) > 0 {
			fmt.sbprintf(&sb, " | %s", r.apply_url)
		}
		strings.write_byte(&sb, '\n')
	}
	return strings.to_string(sb)
}

@(private="file")
execute_discovery_tool :: proc(
	user: rawptr,
	call: ai.Tool_Call,
	cancel_flag: ^bool,
	allocator: mem.Allocator,
) -> ai.Tool_Result {
	ctx := cast(^Discovery_Tool_Ctx)user
	if ctx == nil {
		return ai.Tool_Result{
			tool_call_id = strings.clone(call.id, allocator),
			content      = strings.clone("Discovery tool context unavailable", allocator),
			is_error     = true,
		}
	}

	opts := Fetch_Options{
		transport         = ctx.transport,
		dns_resolver      = ctx.dns_resolver,
		dns_resolver_user = ctx.dns_resolver_user,
		cancel_flag       = cancel_flag,
	}

	switch call.name {
	case "search_ats_board":
		kind_str, kok := extract_json_string_arg(call.arguments_json, "kind", context.temp_allocator)
		slug, sok := extract_json_string_arg(call.arguments_json, "slug", context.temp_allocator)
		if !kok || !sok {
			return ai.Tool_Result{
				tool_call_id = strings.clone(call.id, allocator),
				content      = strings.clone("Invalid kind or board slug", allocator),
				is_error     = true,
			}
		}
		kind_lower := strings.to_lower(strings.trim_space(kind_str), context.temp_allocator)
		trimmed_slug := strings.trim_space(slug)
		if kind_lower == "recruitee" || kind_lower == "pinpoint" {
			if !validate_subdomain_slug(trimmed_slug) {
				return ai.Tool_Result{
					tool_call_id = strings.clone(call.id, allocator),
					content      = strings.clone("Invalid subdomain board slug", allocator),
					is_error     = true,
				}
			}
		} else if !validate_board_slug(trimmed_slug) {
			return ai.Tool_Result{
				tool_call_id = strings.clone(call.id, allocator),
				content      = strings.clone("Invalid kind or board slug", allocator),
				is_error     = true,
			}
		}
		roles: []Discovered_Role
		err_msg := ""
		ok := false
		switch kind_lower {
		case "ashby":
			roles, err_msg, ok = fetch_ashby_board(trimmed_slug, "", opts, context.temp_allocator)
		case "greenhouse":
			roles, err_msg, ok = fetch_greenhouse_board(trimmed_slug, "", opts, context.temp_allocator)
		case "lever":
			roles, err_msg, ok = fetch_lever_board(trimmed_slug, "", opts, context.temp_allocator)
		case "smartrecruiters":
			roles, err_msg, ok = fetch_smartrecruiters_board(trimmed_slug, "", opts, context.temp_allocator)
		case "workable":
			roles, err_msg, ok = fetch_workable_board(trimmed_slug, "", opts, context.temp_allocator)
		case "recruitee":
			roles, err_msg, ok = fetch_recruitee_board(trimmed_slug, "", opts, context.temp_allocator)
		case "pinpoint":
			roles, err_msg, ok = fetch_pinpoint_board(trimmed_slug, "", opts, context.temp_allocator)
		case:
			return ai.Tool_Result{
				tool_call_id = strings.clone(call.id, allocator),
				content      = strings.clone("Unsupported ATS board kind", allocator),
				is_error     = true,
			}
		}
		if !ok {
			return ai.Tool_Result{
				tool_call_id = strings.clone(call.id, allocator),
				content      = strings.clone(err_msg if len(err_msg) > 0 else "Failed to fetch ATS board", allocator),
				is_error     = true,
			}
		}
		return ai.Tool_Result{
			tool_call_id = strings.clone(call.id, allocator),
			content      = format_discovered_roles_summary(roles, allocator),
			is_error     = false,
		}

	case "search_hn_threads":
		query, qok := extract_json_string_arg(call.arguments_json, "query", context.temp_allocator)
		if !qok || len(strings.trim_space(query)) == 0 {
			query = "Who is hiring remote"
		}
		roles, srcs, err_msg, ok := fetch_hn_algolia(query, opts, context.temp_allocator)
		if !ok {
			return ai.Tool_Result{
				tool_call_id = strings.clone(call.id, allocator),
				content      = strings.clone(err_msg if len(err_msg) > 0 else "Failed to search HN threads", allocator),
				is_error     = true,
			}
		}
		sb: strings.Builder
		strings.builder_init_len_cap(&sb, 0, 1024, allocator)
		roles_txt := format_discovered_roles_summary(roles, context.temp_allocator)
		strings.write_string(&sb, roles_txt)
		if len(srcs) > 0 {
			strings.write_string(&sb, "\nDiscovered ATS Sources:\n")
			for s in srcs {
				fmt.sbprintf(&sb, "- %s: %s\n", model.job_source_kind_label(s.kind), s.slug_or_url)
			}
		}
		return ai.Tool_Result{
			tool_call_id = strings.clone(call.id, allocator),
			content      = strings.to_string(sb),
			is_error     = false,
		}

	case "fetch_job_description":
		url, uok := extract_json_string_arg(call.arguments_json, "url", context.temp_allocator)
		if !uok || len(strings.trim_space(url)) == 0 {
			return ai.Tool_Result{
				tool_call_id = strings.clone(call.id, allocator),
				content      = strings.clone("Missing url parameter", allocator),
				is_error     = true,
			}
		}
		jd, _, err_msg, ok := fetch_and_parse_jd(url, opts, context.temp_allocator)
		if !ok && !jd.captcha_detected && !jd.needs_browser && !jd.is_closed {
			return ai.Tool_Result{
				tool_call_id = strings.clone(call.id, allocator),
				content      = strings.clone(err_msg if len(err_msg) > 0 else "Failed to fetch job description", allocator),
				is_error     = true,
			}
		}
		sb: strings.Builder
		strings.builder_init_len_cap(&sb, 0, 1024, allocator)
		fmt.sbprintf(&sb, "Title: %s\nCompany: %s\nWork Mode: %s\n", jd.title, jd.company, model.work_mode_label(jd.work_mode))
		if len(jd.comp_display) > 0 {
			fmt.sbprintf(&sb, "Comp: %s\n", jd.comp_display)
		}
		if len(jd.detected_platform) > 0 {
			fmt.sbprintf(&sb, "Platform: %s\n", jd.detected_platform)
		}
		if len(jd.extraction_method) > 0 {
			fmt.sbprintf(&sb, "Extraction: %s\n", jd.extraction_method)
		}
		if len(jd.hybrid_warnings) > 0 {
			fmt.sbprintf(&sb, "Hybrid/Onsite Warnings: %s\n", jd.hybrid_warnings)
		}
		fmt.sbprintf(&sb, "Needs Browser: %v\nCAPTCHA Detected: %v\nClosed: %v\n", jd.needs_browser, jd.captcha_detected, jd.is_closed)
		if !ok && len(err_msg) > 0 {
			fmt.sbprintf(&sb, "Status Note: %s\n", err_msg)
		}
		if len(jd.mandate) > 0 {
			fmt.sbprintf(&sb, "\nMandate:\n%s\n", jd.mandate)
		}
		if len(jd.responsibilities) > 0 {
			fmt.sbprintf(&sb, "\nResponsibilities:\n%s\n", jd.responsibilities)
		}
		if len(jd.requirements) > 0 {
			fmt.sbprintf(&sb, "\nRequirements:\n%s\n", jd.requirements)
		}
		return ai.Tool_Result{
			tool_call_id = strings.clone(call.id, allocator),
			content      = strings.to_string(sb),
			is_error     = false,
		}

	case "discover_company_sources":
		url, uok := extract_json_string_arg(call.arguments_json, "url", context.temp_allocator)
		if !uok || len(strings.trim_space(url)) == 0 {
			return ai.Tool_Result{
				tool_call_id = strings.clone(call.id, allocator),
				content      = strings.clone("Missing url parameter", allocator),
				is_error     = true,
			}
		}
		_, srcs, err_msg, ok := fetch_and_parse_jd(url, opts, context.temp_allocator)
		if !ok {
			return ai.Tool_Result{
				tool_call_id = strings.clone(call.id, allocator),
				content      = strings.clone(err_msg if len(err_msg) > 0 else "Failed to inspect company URL", allocator),
				is_error     = true,
			}
		}
		if len(srcs) == 0 {
			return ai.Tool_Result{
				tool_call_id = strings.clone(call.id, allocator),
				content      = strings.clone("No ATS boards or careers links discovered on that page.", allocator),
				is_error     = false,
			}
		}
		sb: strings.Builder
		strings.builder_init_len_cap(&sb, 0, len(srcs) * 64 + 32, allocator)
		strings.write_string(&sb, "Discovered job sources:\n")
		for s in srcs {
			fmt.sbprintf(&sb, "- %s: %s (%s)\n", model.job_source_kind_label(s.kind), s.slug_or_url, s.label)
		}
		return ai.Tool_Result{
			tool_call_id = strings.clone(call.id, allocator),
			content      = strings.to_string(sb),
			is_error     = false,
		}

	case "get_taste_profile":
		sb: strings.Builder
		strings.builder_init_len_cap(&sb, 0, len(ctx.taste_summary) + len(ctx.profile_subtitle) + 64, allocator)
		if len(ctx.profile_subtitle) > 0 {
			fmt.sbprintf(&sb, "Profile focus: %s\n", ctx.profile_subtitle)
		}
		if len(ctx.taste_summary) > 0 {
			strings.write_string(&sb, ctx.taste_summary)
		} else {
			strings.write_string(&sb, "No explicit taste profile saved yet.")
		}
		return ai.Tool_Result{
			tool_call_id = strings.clone(call.id, allocator),
			content      = strings.to_string(sb),
			is_error     = false,
		}

	case "research_interview_questions":
		company, cok := extract_json_string_arg(call.arguments_json, "company", context.temp_allocator)
		title, tok := extract_json_string_arg(call.arguments_json, "title", context.temp_allocator)
		focus, _ := extract_json_string_arg(call.arguments_json, "focus", context.temp_allocator)
		if !cok || len(strings.trim_space(company)) == 0 || !tok || len(strings.trim_space(title)) == 0 {
			return ai.Tool_Result{
				tool_call_id = strings.clone(call.id, allocator),
				content      = strings.clone("Missing required company or title parameter", allocator),
				is_error     = true,
			}
		}
		synth := generate_study_prep(0, model.Role{company = company, title = title, full_jd_requirements = focus}, "", nil, opts, context.temp_allocator)
		sb: strings.Builder
		strings.builder_init_len_cap(&sb, 0, 1024, allocator)
		fmt.sbprintf(&sb, "Interview prep signals for %s (%s)", strings.trim_space(company), strings.trim_space(title))
		if len(strings.trim_space(focus)) > 0 {
			fmt.sbprintf(&sb, " [focus: %s]", strings.trim_space(focus))
		}
		strings.write_string(&sb, ":\n")
		if synth.used_offline_fallback {
			strings.write_string(&sb, "- Offline synthesis active; grounded in role focus and leadership themes.\n")
		} else {
			fmt.sbprintf(&sb, "- Incorporated %d public discussion signal(s).\n", synth.online_signals_count)
		}
		strings.write_string(&sb, "\nSuggested questions:\n")
		shown := 0
		for item in synth.items {
			if item.kind != .Question {
				continue
			}
			fmt.sbprintf(&sb, "- [%s] %s (%s)\n", item.source, item.prompt, item.hint)
			shown += 1
			if shown >= 5 {
				break
			}
		}
		return ai.Tool_Result{
			tool_call_id = strings.clone(call.id, allocator),
			content      = strings.to_string(sb),
			is_error     = false,
		}
	}

	return ai.Tool_Result{
		tool_call_id = strings.clone(call.id, allocator),
		content      = fmt.aprintf("Unknown discovery tool: %s", call.name, allocator = allocator),
		is_error     = true,
	}
}

make_discovery_tool_executor :: proc(ctx: ^Discovery_Tool_Ctx, owned := false) -> ai.Tool_Executor {
	return ai.Tool_Executor{
		user         = ctx,
		execute      = execute_discovery_tool,
		destroy_user = destroy_discovery_tool_ctx_raw if owned else nil,
	}
}
