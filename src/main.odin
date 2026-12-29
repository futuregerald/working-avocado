package main

import "core:crypto"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import jatelo "jatelo:."
import cav "jatelo:cavendish"
import "jatelo:db"
import jnet "jatelo:net"
import "jatelo:platform"
import "jatelo:ui"
import "./ai"
import "./hunt"
import "./sec"
import store "./store"
import "./sys"
import wa_ui "./ui"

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
g_dark_override: Maybe(bool)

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
		} else if arg == "--open-trends" {
			g_open_trends_on_start = true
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
		} else if strings.has_prefix(arg, "--profile") {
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
	_ = wa_ui.app_state_attach_window(&g_state, w)
}

@(private="file")
app_init :: proc() {
	if g_dark_override != nil {
		g_state.settings.dark_theme = g_dark_override.?
	}
	wa_ui.app_state_apply_theme_and_motion(&g_state)
	ai.session_set_wake(&g_state.ai_session, ai_wake_cb, nil)
	hunt.runner_set_wake(&g_state.hunt_runner, ai_wake_cb, nil)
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
	hunt.runner_set_wake(&g_state.hunt_runner, nil, nil)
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
}

@(private="file")
app_view :: proc() -> ui.Node {
	return wa_ui.workbench_view(&g_state)
}

main :: proc() {
	parse_cli_args()

	theme_env := strings.to_lower(strings.trim_space(os.get_env("JATELO_THEME", context.temp_allocator)), context.temp_allocator)
	if theme_env == "dark" {
		g_dark_override = true
	} else if theme_env == "light" {
		g_dark_override = false
	}

	bypass_keychain := g_demo_mode || has_nonempty_env("JATELO_SMOKE_FRAMES") || has_nonempty_env("JATELO_BENCH_FRAMES")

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
		cerr := sec.cipher_init_or_create(&g_cipher, secrets)
		if cerr == .None {
			cipher_ptr = &g_cipher
		} else {
			fmt.eprintln("warning: System Keychain unavailable; local database encryption paused for this session")
		}
	}

	s, err := store.open_store(g_db_path, nil, context.allocator, cipher_ptr)
	if !db.error_ok(err) {
		e := err
		fmt.eprintf("failed to open database %s: %s\n", g_db_path, db.error_msg(&e))
		os.exit(1)
	}
	g_store = s

	if !bypass_keychain && cipher_ptr == nil {
		has_enc, he_err := store.has_encrypted_rows(g_store)
		if !db.error_ok(he_err) || has_enc {
			fmt.eprintln("error: System Keychain is locked or unavailable and this database contains encrypted records; unlock System Keychain before opening")
			store.close_store(g_store)
			g_store = nil
			os.exit(1)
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

	headless_or_smoke := os.get_env("JATELO_HEADLESS", context.temp_allocator) == "1" ||
		has_nonempty_env("JATELO_SMOKE_FRAMES") ||
		has_nonempty_env("JATELO_BENCH_FRAMES")
	wv_ops := sys.WebView_Ops{} if headless_or_smoke else sys.production_webview_ops(context.allocator)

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
	)

	init_dark := g_state.settings.dark_theme
	win_w := parse_env_dim("JATELO_WIDTH", 1440)
	win_h := parse_env_dim("JATELO_HEIGHT", 900)

	jatelo.run(jatelo.App{
		title          = "Working Avocado",
		size           = {win_w, win_h},
		tokens         = cav.tokens_dark() if init_dark else cav.tokens_light(),
		window         = platform.Window_Config{resizable = .Enabled, live_reflow = true, min_size = {960, 640}},
		init           = app_init,
		destroy        = app_destroy,
		on_window_open = app_on_window_open,
		view           = app_view,
	})
}
