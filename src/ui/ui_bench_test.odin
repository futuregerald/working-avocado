package wa_ui

import "core:fmt"
import "core:slice"
import "core:testing"
import "core:time"
import cav "jatelo:cavendish"
import "jatelo:db"
import "jatelo:render"
import "jatelo:scene"
import "jatelo:ui"
import "../ai"
import store "../store"
import "../sys"

@(test)
test_bench_workbench_headless_frame :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer store.close_store(s)
	testing.expect(t, db.error_ok(store.seed_demo_profiles(s)))

	mock: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock)
	defer sys.mock_platform_destroy(&mock)

	st: App_State
	app_state_init(&st, s, sys.mock_platform_ops(&mock), false)
	defer app_state_destroy(&st)

	r, ok := render.renderer_init_headless(with_gpu = false)
	testing.expect(t, ok)
	defer render.renderer_destroy(r)
	r.fb_size = {1440, 900}
	r.fb_size_px = {1440, 900}

	hh: ui.Headless_Host
	ui.headless_host_init(&hh, dark = false)
	defer ui.headless_host_destroy(&hh)
	hh.fc.sctx.renderer = r
	hh.fc.window_size = {1440, 900}

	_ = cav.load_fonts(r)

	FRAMES :: 120
	samples := make([]f64, FRAMES)
	defer delete(samples)
	t_ns := i64(1_000_000)

	for _ in 0 ..< 5 {
		t_ns += 16_000_000
		ui.headless_host_begin_frame(&hh, now_ns = t_ns)
		scene.widget_store_begin_frame(&hh.ws, hh.inp)
		root := workbench_view(&st)
		ui.headless_host_render(&hh, root)
		_ = ui.headless_host_end_frame(&hh)
		free_all(context.temp_allocator)
	}

	for i in 0 ..< FRAMES {
		t_ns += 16_000_000
		t0 := time.tick_now()
		ui.headless_host_begin_frame(&hh, now_ns = t_ns)
		scene.widget_store_begin_frame(&hh.ws, hh.inp)
		root := workbench_view(&st)
		ui.headless_host_render(&hh, root)
		_ = ui.headless_host_end_frame(&hh)
		samples[i] = time.duration_seconds(time.tick_since(t0)) * 1000.0
		free_all(context.temp_allocator)
	}

	slice.sort(samples)
	p50 := samples[FRAMES / 2]
	p95 := samples[(FRAMES * 95) / 100]
	mx := samples[FRAMES - 1]
	fmt.printf("workbench_headless_frame: p50=%.3fms p95=%.3fms max=%.3fms\n", p50, p95, mx)

	when ODIN_OPTIMIZATION_MODE >= .Speed {
		testing.expectf(t, p95 < 2.5, "expected workbench frame p95 < 2.5ms, got %.3fms", p95)
	} else {
		testing.expectf(t, p95 < 30.0, "expected debug workbench frame p95 < 30.0ms, got %.3fms", p95)
	}
}

@(test)
test_bench_ai_tool_dispatch_500_mutations :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer store.close_store(s)
	testing.expect(t, db.error_ok(store.seed_demo_profiles(s)))

	mock: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock)
	defer sys.mock_platform_destroy(&mock)

	st: App_State
	app_state_init(&st, s, sys.mock_platform_ops(&mock), false)
	defer app_state_destroy(&st)

	rid := st.roles[0].id
	stages := [4]string{"Up Next", "Applied", "Interviewing", "Offer"}

	start := time.now()
	for i in 0 ..< 500 {
		st.ai_turn_mutations = 0
		args := fmt.tprintf(`{{"role_id":%d,"stage":"%s"}}`, rid, stages[i & 3])
		res, pill := execute_app_tool_sync(&st, ai.Tool_Call{
			id             = "bench",
			name           = "set_role_stage",
			arguments_json = args,
		}, context.temp_allocator)
		testing.expect(t, !res.is_error)
		_ = pill
	}
	elapsed_ms := time.duration_milliseconds(time.since(start))
	fmt.printf("ai_tool_dispatch_500_mutations: %.3f ms (budget 25.0 ms)\n", elapsed_ms)
	when ODIN_OPTIMIZATION_MODE >= .Speed {
		testing.expectf(t, elapsed_ms < 25.0, "500 AI mutations exceeded 25.0 ms budget: %.3f ms", elapsed_ms)
	}
}
