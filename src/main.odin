package main

import "core:crypto"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"
import jatelo "jatelo:."
import cav "jatelo:cavendish"
import "jatelo:db"
import jnet "jatelo:net"
import "jatelo:platform"
import "jatelo:ui"
import "./ai"
import "./hunt"
import "./model"
import "./sec"
import store "./store"
import "./sys"
import wa_ui "./ui"
import "./voice"

@(private="file")
g_store: ^store.Store

@(private="file")
g_state: wa_ui.App_State

@(private="file")
g_cipher: sec.Cipher

@(private="file")
g_demo_secrets: sec.Mock_Secret_Store

@(private="file")
g_use_demo_secrets: bool

@(private="file")
g_db_path: string

@(private="file")
g_demo_mode: bool

@(private="file")
g_open_ask_on_start: bool

@(private="file")
g_open_settings_on_start: bool

@(private="file")
g_open_full_jd_on_start: bool

@(private="file")
g_open_browser_on_start: bool

@(private="file")
g_open_prep_on_start: bool

@(private="file")
g_open_trends_on_start: bool

@(private="file")
g_run_scheduled: bool

@(private="file")
g_show_version: bool

@(private="file")
g_mcp_server_mode: bool

@(private="file")
g_schedule_force: bool

@(private="file")
g_schedule_id_filter: i64

@(private="file")
g_profile_filter: string

@(private="file")
g_dark_override: Maybe(bool)

@(private="file")
g_vibe_override: Maybe(model.Desk_Vibe)

@(private="file")
parse_env_dim :: proc(name: string, fallback: i32) -> i32 {
	raw := strings.trim_space(os.get_env(name, context.temp_allocator))
	if len(raw) == 0 {
		return fallback
	}
	v, ok := strconv.parse_int(raw)
	if !ok || v < 640 || v > 4096 {
		return fallback
	}
	return i32(v)
}

@(private="file")
has_nonempty_env :: proc(name: string) -> bool {
	return len(strings.trim_space(os.get_env(name, context.temp_allocator))) > 0
}

@(private="file")
parse_cli_args :: proc() {
	for i := 1; i < len(os.args); i += 1 {
		arg := os.args[i]
		if arg == "--demo" {
			g_demo_mode = true
		} else if arg == "--open-ask" {
			g_open_ask_on_start = true
		} else if arg == "--open-settings" {
			g_open_settings_on_start = true
		} else if arg == "--open-full-jd" {
			g_open_full_jd_on_start = true
		} else if arg == "--open-browser" {
			g_open_browser_on_start = true
		} else if arg == "--open-prep" {
			g_open_prep_on_start = true
		} else if arg == "--open-trends" || arg == "--open-schedules" {
			g_open_trends_on_start = true
		} else if arg == "--run-scheduled" {
			g_run_scheduled = true
		} else if arg == "--version" || arg == "-v" {
			g_show_version = true
		} else if arg == "--mcp-server" {
			g_mcp_server_mode = true
		} else if arg == "--force" {
			g_schedule_force = true
		} else if strings.has_prefix(arg, "--schedule-id=") {
			if v, ok := strconv.parse_i64(arg[14:]); ok && v > 0 {
				g_schedule_id_filter = v
			}
		} else if strings.has_prefix(arg, "--profile=") {
			if len(g_profile_filter) > 0 {
				delete(g_profile_filter)
			}
			g_profile_filter = strings.clone(strings.trim_space(arg[10:]))
		} else if strings.has_prefix(arg, "--db=") {
			if len(g_db_path) > 0 {
				delete(g_db_path)
			}
			g_db_path = strings.clone(arg[5:])
		} else if arg == "--db" && i + 1 < len(os.args) {
			i += 1
			if len(g_db_path) > 0 {
				delete(g_db_path)
			}
			g_db_path = strings.clone(os.args[i])
		} else if arg == "--profile" || strings.has_prefix(arg, "--profile-budget-ms=") {
			continue
		}
	}
}

@(private="file")
ai_wake_cb :: proc(user: rawptr) {
	_ = user
	if b := jatelo.active_bundle(); b != nil {
		_ = jatelo.wake_app(b)
	}
}

@(private="file")
app_on_window_open :: proc(w: platform.Window_Handle) {
	if !sys.is_headless_run() {
		_ = sys.apply_app_window_icon(w)
	}
	_ = wa_ui.app_state_attach_window(&g_state, w)
}

@(private="file")
app_init :: proc() {
	if g_dark_override != nil {
		g_state.settings.dark_theme = g_dark_override.?
	}
	if g_vibe_override != nil {
		g_state.settings.desk_vibe = g_vibe_override.?
	}
	wa_ui.app_state_apply_theme_and_motion(&g_state)
	ai.session_set_wake(&g_state.ai_session, ai_wake_cb, nil)
	wa_ui.tool_bridge_set_wake(&g_state.tool_bridge, ai_wake_cb, nil)
	hunt.runner_set_wake(&g_state.hunt_runner, ai_wake_cb, nil)
	voice.voice_session_set_wake(&g_state.voice_session, ai_wake_cb, nil)
	voice.voice_session_set_wake(&g_state.voice_dl_session, ai_wake_cb, nil)
	if g_open_ask_on_start {
		g_state.ask_drawer_open = true
	} else if g_open_settings_on_start {
		g_state.settings_modal_open = true
	} else if g_open_full_jd_on_start {
		g_state.view = .Workbench
		g_state.detail_tab = .Overview
		g_state.overview_sub = .Full_JD
	} else if g_open_browser_on_start {
		g_state.view = .Workbench
		g_state.detail_tab = .Overview
		g_state.overview_sub = .In_App_Browser
	} else if g_open_prep_on_start {
		g_state.view = .Workbench
		g_state.detail_tab = .Prep
	} else if g_open_trends_on_start {
		g_state.view = .Trends
	}
}

@(private="file")
app_destroy :: proc() {
	ai.session_set_wake(&g_state.ai_session, nil, nil)
	wa_ui.tool_bridge_set_wake(&g_state.tool_bridge, nil, nil)
	hunt.runner_set_wake(&g_state.hunt_runner, nil, nil)
	voice.voice_session_set_wake(&g_state.voice_session, nil, nil)
	voice.voice_session_set_wake(&g_state.voice_dl_session, nil, nil)
	wa_ui.app_state_destroy(&g_state)
	if g_store != nil {
		store.close_store(g_store)
		g_store = nil
	}
	sec.cipher_destroy(&g_cipher)
	if g_use_demo_secrets {
		sec.mock_secret_store_destroy(&g_demo_secrets)
		g_use_demo_secrets = false
	}
	if len(g_db_path) > 0 {
		delete(g_db_path)
		g_db_path = ""
	}
	if len(g_profile_filter) > 0 {
		delete(g_profile_filter)
		g_profile_filter = ""
	}
}

run_scheduled_cli :: proc(
	s: ^store.Store,
	profile_filter: string,
	schedule_id_filter: i64,
	force_run: bool,
	transport: jnet.Transport = {},
	now_unix: i64 = 0,
	dns_resolver: ai.DNS_Resolver_Proc = nil,
	dns_user: rawptr = nil,
) -> (executed: int, total_new_roles: int, total_stale: int, ok: bool) {
	if s == nil {
		return 0, 0, 0, false
	}
	eff_now := now_unix if now_unix > 0 else time.to_unix_seconds(time.now())
	eff_transport := transport
	if eff_transport.send == nil {
		eff_transport = jnet.default_transport()
	}

	profiles, perr := store.list_profiles(s, context.allocator)
	if !db.error_ok(perr) {
		return 0, 0, 0, false
	}
	defer {
		for i in 0 ..< len(profiles) {
			model.destroy_profile(&profiles[i])
		}
		delete(profiles)
	}

	trimmed_filter := strings.trim_space(profile_filter)
	all_ok := true

	for prof in profiles {
		if len(trimmed_filter) > 0 {
			id_str := fmt.tprintf("%d", prof.id)
			if prof.slug != trimmed_filter && id_str != trimmed_filter {
				continue
			}
		}

		scheds, serr := store.list_schedules(s, prof.id, context.allocator)
		if !db.error_ok(serr) {
			all_ok = false
			continue
		}
		defer {
			for i in 0 ..< len(scheds) {
				model.destroy_hunt_schedule(&scheds[i])
			}
			delete(scheds)
		}

		sources, src_err := store.list_job_sources(s, prof.id, true, context.allocator)
		if !db.error_ok(src_err) {
			all_ok = false
			continue
		}
		defer {
			for i in 0 ..< len(sources) {
				model.destroy_job_source(&sources[i])
			}
			delete(sources)
		}

		bl_rules, bl_err := store.list_blocklist_rules(s, prof.id, true, context.allocator)
		if !db.error_ok(bl_err) {
			all_ok = false
			continue
		}
		defer {
			for i in 0 ..< len(bl_rules) {
				model.destroy_blocklist_rule(&bl_rules[i])
			}
			delete(bl_rules)
		}

		taste, _, terr := store.get_profile_taste(s, prof.id, context.allocator)
		if !db.error_ok(terr) {
			all_ok = false
			continue
		}
		defer model.destroy_profile_taste(&taste)

		res, has_res, rerr := store.get_primary_resume(s, prof.id, context.allocator)
		if !db.error_ok(rerr) {
			all_ok = false
			continue
		}
		defer if has_res {
			model.destroy_resume_record(&res)
		}
		resume_txt := res.body_text if has_res else ""

		for sched in scheds {
			if !sched.enabled {
				continue
			}
			if schedule_id_filter > 0 && sched.id != schedule_id_filter {
				continue
			}
			if !force_run && !hunt.is_schedule_due(sched, eff_now) {
				continue
			}

			existing_roles, rl_err := store.list_roles(s, prof.id, context.allocator, true)
			if !db.error_ok(rl_err) {
				all_ok = false
				continue
			}
			existing_urls := make([dynamic]string, 0, len(existing_roles), context.temp_allocator)
			existing_keys := make([dynamic]string, 0, len(existing_roles), context.temp_allocator)
			for er in existing_roles {
				if len(er.apply_url) > 0 {
					append(&existing_urls, er.apply_url)
				}
				append(&existing_keys, fmt.tprintf("%s|%s", er.company, er.title))
			}

			queries := hunt.parse_custom_queries(sched.custom_queries, context.temp_allocator)
			opts := hunt.Fetch_Options{
				transport         = eff_transport,
				dns_resolver      = dns_resolver,
				dns_resolver_user = dns_user,
			}

			sup_urls, sup_keys, _ := store.list_active_suppressed_memory(s, prof.id, context.temp_allocator)
			started_at := eff_now
			eff_target := strings.trim_space(prof.target_role) if len(strings.trim_space(prof.target_role)) > 0 else prof.subtitle
			batch := hunt.run_hunt_sync(
				prof.id,
				eff_target,
				resume_txt,
				taste,
				sources,
				queries,
				existing_urls[:],
				existing_keys[:],
				opts,
				sched.id,
				context.allocator,
				bl_rules,
				nil,
				nil,
				sup_urls,
				sup_keys,
			)
			for i in 0 ..< len(existing_roles) {
				model.destroy_role(&existing_roles[i])
			}
			delete(existing_roles)

			src_updates := make([]store.Source_Status_Update, len(batch.source_outcomes), context.temp_allocator)
			for oc, idx in batch.source_outcomes {
				src_updates[idx] = store.Source_Status_Update{
					source_id     = oc.source_id,
					last_error    = oc.err_msg,
					posting_count = oc.posting_count,
				}
			}

			new_roles, new_sources, aerr := store.apply_hunt_batch(s, prof.id, src_updates, batch.discovered_sources, batch.roles)
			checked_cnt := batch.checked_count
			batch_err := strings.clone(batch.err_msg, context.temp_allocator) if len(batch.err_msg) > 0 else ""
			hunt.destroy_hunt_batch_result(&batch)

			stale_flagged := 0
			if db.error_ok(aerr) && sched.include_stale_audit {
				audit_roles, ar_err := store.list_roles(s, prof.id, context.allocator, false)
				if db.error_ok(ar_err) {
					updates := hunt.audit_stale_links(audit_roles, opts, nil, context.allocator)
					for u in updates {
						if u.is_stale {
							stale_flagged += 1
						}
					}
					_ = store.update_roles_stale_status(s, prof.id, updates)
					for i in 0 ..< len(updates) {
						if len(updates[i].stale_reason) > 0 {
							delete(updates[i].stale_reason)
						}
					}
					delete(updates)
					for i in 0 ..< len(audit_roles) {
						model.destroy_role(&audit_roles[i])
					}
					delete(audit_roles)
				}
			}

			finished_at := time.to_unix_seconds(time.now()) if now_unix == 0 else eff_now
			status_str := "ok"
			err_str := batch_err
			if !db.error_ok(aerr) {
				status_str = "error"
				ae := aerr
				err_str = db.error_msg(&ae)
				all_ok = false
			}
			summary := fmt.tprintf("Checked %d sources, %d new roles, %d stale flagged", checked_cnt, new_roles, stale_flagged)
			next_ts := hunt.compute_next_run_unix(sched, finished_at)
			_, rec_err := store.record_schedule_run(s, prof.id, model.Schedule_Run{
				schedule_id     = sched.id,
				started_at      = started_at,
				finished_at     = finished_at,
				status          = status_str,
				sources_checked = checked_cnt,
				new_roles       = new_roles,
				new_sources     = new_sources,
				stale_flagged   = stale_flagged,
				summary         = summary,
				err_msg         = err_str,
			}, next_ts)
			if !db.error_ok(rec_err) {
				all_ok = false
			}

			executed += 1
			total_new_roles += new_roles
			total_stale += stale_flagged
		}
	}

	return executed, total_new_roles, total_stale, all_ok
}

@(private="file")
app_view :: proc() -> ui.Node {
	return wa_ui.workbench_view(&g_state)
}

@(private="file")
IPC_Proxy_Ctx :: struct {
	addr:  string,
	token: string,
}

@(private="file")
ipc_proxy_mcp_tool_handler :: proc(
	user: rawptr,
	tool_name: string,
	args_json: string,
	allocator: mem.Allocator,
) -> (content: string, is_error: bool) {
	p := cast(^IPC_Proxy_Ctx)user
	if p == nil {
		return strings.clone("IPC proxy unavailable", allocator), true
	}
	req_line := ai.mcp_encode_ipc_request(p.token, tool_name, args_json, context.temp_allocator)
	raw, ok := sys.ipc_client_call(p.addr, req_line, sys.IPC_DEFAULT_TIMEOUT_MS, nil, context.temp_allocator)
	if !ok {
		return strings.clone("Failed to reach Working Avocado GUI IPC bridge", allocator), true
	}
	resp, dec_ok := ai.mcp_decode_ipc_response(raw, context.temp_allocator)
	if !dec_ok {
		return strings.clone("Invalid IPC bridge response", allocator), true
	}
	if !resp.ok {
		msg := resp.err_msg if len(resp.err_msg) > 0 else (resp.content if len(resp.content) > 0 else "IPC bridge rejected tool call")
		return strings.clone(msg, allocator), true
	}
	return strings.clone(resp.content, allocator), resp.is_error
}

@(private="file")
cleanup_cli_globals :: proc() {
	if len(g_db_path) > 0 {
		delete(g_db_path)
		g_db_path = ""
	}
	if len(g_profile_filter) > 0 {
		delete(g_profile_filter)
		g_profile_filter = ""
	}
}

main :: proc() {
	parse_cli_args()

	if g_show_version {
		fmt.println(model.app_version_cli_line(context.temp_allocator))
		cleanup_cli_globals()
		os.exit(0)
	}

	if g_mcp_server_mode {
		ipc_addr := strings.trim_space(os.get_env("WA_MCP_IPC_ADDR", context.allocator))
		ipc_token := strings.trim_space(os.get_env("WA_MCP_IPC_TOKEN", context.allocator))
		if len(ipc_addr) > 0 && len(ipc_token) > 0 {
			proxy := IPC_Proxy_Ctx{addr = ipc_addr, token = ipc_token}
			ai.mcp_serve_stdio(os.stdin, os.stdout, ipc_proxy_mcp_tool_handler, &proxy)
			sys.ipc_wipe_string(&ipc_token, context.allocator)
			delete(ipc_addr, context.allocator)
			cleanup_cli_globals()
			os.exit(0)
		}
		if len(ipc_addr) > 0 { delete(ipc_addr, context.allocator) }
		if len(ipc_token) > 0 { sys.ipc_wipe_string(&ipc_token, context.allocator) }
	}

	theme_env := strings.to_lower(strings.trim_space(os.get_env("JATELO_THEME", context.temp_allocator)), context.temp_allocator)
	if theme_env == "dark" {
		g_dark_override = true
	} else if theme_env == "light" {
		g_dark_override = false
	}

	vibe_env := strings.to_lower(strings.trim_space(os.get_env("JATELO_VIBE", context.temp_allocator)), context.temp_allocator)
	if vibe_env == "quiet_linen" || vibe_env == "quiet-linen" || vibe_env == "linen" {
		g_vibe_override = .Quiet_Linen
	} else if vibe_env == "sunshine" {
		g_vibe_override = .Sunshine
	}

	bypass_keychain := g_demo_mode ||
		has_nonempty_env("JATELO_SMOKE_FRAMES") ||
		has_nonempty_env("JATELO_BENCH_FRAMES") ||
		(g_run_scheduled && len(g_db_path) > 0 && !os.exists(g_db_path))

	if len(g_db_path) == 0 {
		if bypass_keychain {
			g_db_path = strings.clone(":memory:")
		} else {
			dir, ok := sys.default_app_data_dir()
			if !ok {
				fmt.eprintln("failed to resolve private app data directory; pass --db=<path> or check WORKING_AVOCADO_DATA_DIR")
				os.exit(1)
			}
			defer delete(dir)
			joined, jerr := os.join_path([]string{dir, "working-avocado.db"}, context.allocator)
			if jerr != nil || len(joined) == 0 {
				fmt.eprintln("failed to construct database path inside private app data directory")
				os.exit(1)
			}
			g_db_path = joined
		}
	}

	secrets: sec.Secret_Store
	cipher_ptr: ^sec.Cipher = nil

	if bypass_keychain {
		sec.mock_secret_store_init(&g_demo_secrets)
		g_use_demo_secrets = true
		secrets = sec.mock_secret_store_as_store(&g_demo_secrets)
		ephem_key: [sec.MASTER_KEY_BYTES]u8
		crypto.rand_bytes(ephem_key[:])
		if sec.cipher_init_from_key(&g_cipher, ephem_key[:]) == .None {
			cipher_ptr = &g_cipher
		}
		crypto.zero_explicit(&ephem_key, len(ephem_key))
	} else {
		secrets = sec.production_secret_store()
	}

	s, err := store.open_store(g_db_path, nil, context.allocator, cipher_ptr)
	if !db.error_ok(err) {
		e := err
		fmt.eprintf("failed to open database %s: %s\n", g_db_path, db.error_msg(&e))
		cleanup_cli_globals()
		os.exit(1)
	}
	g_store = s

	if !bypass_keychain {
		has_enc, he_err := store.has_encrypted_rows(g_store)
		if !db.error_ok(he_err) {
			e := he_err
			fmt.eprintf("error: failed to inspect database encryption state: %s\n", db.error_msg(&e))
			store.close_store(g_store)
			g_store = nil
			cleanup_cli_globals()
			os.exit(1)
		}
		if has_enc {
			cerr := sec.cipher_init_existing(&g_cipher, secrets)
			if cerr != .None {
				fmt.eprintln("error: System Keychain is locked or unavailable and this database contains encrypted records; unlock System Keychain before opening")
				sec.cipher_destroy(&g_cipher)
				store.close_store(g_store)
				g_store = nil
				cleanup_cli_globals()
				os.exit(1)
			}
			store.attach_cipher(g_store, &g_cipher)
		}
	}

	if store.is_encrypted(g_store) {
		allow_migrate := true
		if bypass_keychain && g_db_path != ":memory:" {
			has_existing, hex_err := store.has_any_data(g_store)
			if !db.error_ok(hex_err) || has_existing {
				allow_migrate = false
			}
		}
		if allow_migrate {
			_, merr := store.migrate_encrypt_plaintext(g_store)
			if !db.error_ok(merr) {
				fmt.eprintln("warning: legacy plaintext encryption migration did not complete")
			}
		}
	}

	if g_demo_mode {
		existing, perr := store.list_profiles(g_store, context.temp_allocator)
		if db.error_ok(perr) && len(existing) == 0 {
			_ = store.seed_demo_profiles(g_store)
		}
	}

	if g_mcp_server_mode {
		_, _ = db.exec(g_store.conn, "PRAGMA busy_timeout = 5000;")
		wa_ui.run_headless_mcp_server(g_store, os.stdin, os.stdout, jnet.default_transport(), nil, nil, secrets)
		store.close_store(g_store)
		g_store = nil
		sec.cipher_destroy(&g_cipher)
		if g_use_demo_secrets {
			sec.mock_secret_store_destroy(&g_demo_secrets)
			g_use_demo_secrets = false
		}
		cleanup_cli_globals()
		os.exit(0)
	}

	if g_run_scheduled {
		exec_cnt, new_cnt, stale_cnt, ok := run_scheduled_cli(
			g_store,
			g_profile_filter,
			g_schedule_id_filter,
			g_schedule_force,
			jnet.default_transport(),
		)
		fmt.printf("scheduled_hunts executed=%d new_roles=%d stale_flagged=%d\n", exec_cnt, new_cnt, stale_cnt)
		store.close_store(g_store)
		g_store = nil
		sec.cipher_destroy(&g_cipher)
		if g_use_demo_secrets {
			sec.mock_secret_store_destroy(&g_demo_secrets)
			g_use_demo_secrets = false
		}
		if len(g_db_path) > 0 {
			delete(g_db_path)
			g_db_path = ""
		}
		if len(g_profile_filter) > 0 {
			delete(g_profile_filter)
			g_profile_filter = ""
		}
		os.exit(0 if ok else 1)
	}

	headless_or_smoke := os.get_env("JATELO_HEADLESS", context.temp_allocator) == "1" ||
		has_nonempty_env("JATELO_SMOKE_FRAMES") ||
		has_nonempty_env("JATELO_BENCH_FRAMES")
	wv_ops := sys.WebView_Ops{} if headless_or_smoke else sys.production_webview_ops(context.allocator)
	audio_ops := sys.Audio_Capture_Ops{} if headless_or_smoke else sys.production_audio_capture_ops(context.allocator)

	wa_ui.app_state_init(
		&g_state,
		g_store,
		sys.production_platform_ops(),
		g_dark_override,
		context.allocator,
		secrets,
		jnet.default_transport(),
		nil,
		wv_ops,
		audio_ops,
		voice.production_stt_engine(),
	)

	if g_vibe_override != nil {
		g_state.settings.desk_vibe = g_vibe_override.?
	}

	init_dark := g_state.settings.dark_theme
	init_vibe := g_state.settings.desk_vibe
	win_w := parse_env_dim("JATELO_WIDTH", 1440)
	win_h := parse_env_dim("JATELO_HEIGHT", 900)

	jatelo.run(jatelo.App{
		title          = "Working Avocado",
		size           = {win_w, win_h},
		tokens         = wa_ui.resolve_app_tokens(init_dark, init_vibe),
		window         = platform.Window_Config{resizable = .Enabled, live_reflow = true, min_size = {960, 640}},
		max_fps        = 60 if g_state.settings.cap_60hz else 0,
		init           = app_init,
		destroy        = app_destroy,
		on_window_open = app_on_window_open,
		view           = app_view,
	})
}
