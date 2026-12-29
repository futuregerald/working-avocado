package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import jatelo "jatelo:."
import cav "jatelo:cavendish"
import "jatelo:db"
import "jatelo:platform"
import "jatelo:ui"
import store "./store"
import "./sys"
import wa_ui "./ui"

@(private="file")
g_store: ^store.Store

@(private="file")
g_state: wa_ui.App_State

@(private="file")
g_db_path: string

@(private="file")
g_demo_mode: bool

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
parse_cli_args :: proc() {
	for i := 1; i < len(os.args); i += 1 {
		arg := os.args[i]
		if arg == "--demo" {
			g_demo_mode = true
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
app_init :: proc() {
	if g_dark_override != nil {
		g_state.settings.dark_theme = g_dark_override.?
	}
	wa_ui.app_state_apply_theme_and_motion(&g_state)
}

@(private="file")
app_destroy :: proc() {
	wa_ui.app_state_destroy(&g_state)
	if g_store != nil {
		store.close_store(g_store)
		g_store = nil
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

	if len(g_db_path) == 0 {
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

	s, err := store.open_store(g_db_path)
	if !db.error_ok(err) {
		e := err
		fmt.eprintf("failed to open database %s: %s\n", g_db_path, db.error_msg(&e))
		os.exit(1)
	}
	g_store = s

	if g_demo_mode {
		existing, perr := store.list_profiles(g_store, context.temp_allocator)
		if db.error_ok(perr) && len(existing) == 0 {
			_ = store.seed_demo_profiles(g_store)
		}
	}

	wa_ui.app_state_init(&g_state, g_store, sys.production_platform_ops(), g_dark_override)

	init_dark := g_state.settings.dark_theme
	win_w := parse_env_dim("JATELO_WIDTH", 1440)
	win_h := parse_env_dim("JATELO_HEIGHT", 900)

	jatelo.run(jatelo.App{
		title   = "Working Avocado",
		size    = {win_w, win_h},
		tokens  = cav.tokens_dark() if init_dark else cav.tokens_light(),
		window  = platform.Window_Config{resizable = .Enabled, live_reflow = true, min_size = {960, 640}},
		init    = app_init,
		destroy = app_destroy,
		view    = app_view,
	})
}
