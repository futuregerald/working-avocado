package wa_store

import "core:fmt"
import "core:os"
import "core:slice"
import "core:testing"
import "core:time"
import "jatelo:db"
import "../model"

@(test)
test_bench_sqlite_500_roles_query_and_fts :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	dir := fmt.tprintf("/tmp/wa-bench-sql-%d", time.now()._nsec)
	path := fmt.tprintf("%s/bench.db", dir)
	defer {
		_ = os.remove(fmt.tprintf("%s-wal", path))
		_ = os.remove(fmt.tprintf("%s-shm", path))
		_ = os.remove(path)
		_ = os.remove(dir)
	}

	s, err := open_store(path)
	testing.expect(t, db.error_ok(err))
	defer close_store(s)

	pid_a, _ := create_profile(s, "Bench Profile A", "Eng Director")
	pid_b, _ := create_profile(s, "Bench Profile B", "Exec Assistant")

	stages := [4]model.Stage{.Up_Next, .Applied, .Interviewing, .Offer}
	for i in 0 ..< 500 {
		pid := pid_a if (i % 2 == 0) else pid_b
		role := model.Role{
			slug            = fmt.tprintf("role-%d", i),
			company         = fmt.tprintf("Cloudworks %d", i),
			title           = "Director of Engineering, Distributed Runtime" if (i % 3 == 0) else "Senior Platform Lead",
			comp_display    = "$280k-$340k",
			pay_max_k       = 260 + (i % 120),
			location        = "100% Remote (US)",
			work_mode       = .Remote if (i % 4 != 0) else .Hybrid,
			fit_score       = 70 + (i % 29),
			fit_tier        = .Solid_Fit if (i % 5 != 0) else .Stretch,
			age_label       = fmt.tprintf("%dd ago", i % 10),
			age_days        = i % 10,
			stage           = stages[i % 4],
			why_fits        = "Multi-team developer platform, Go, TypeScript, Kubernetes, and durable workflows.",
			vibe_text       = "Written-first async engineering culture with clear reliability targets.",
			full_jd_mandate = "Lead platform infrastructure teams delivering deterministic cloud sandboxes.",
		}
		_, cerr := create_role(s, pid, role)
		testing.expect(t, db.error_ok(cerr))
	}

	ITERS :: 100
	samples := make([]f64, ITERS)
	defer delete(samples)

	filt := model.Role_Filter{
		search    = "Distributed",
		fit       = .Solid_Fit,
		work_mode = .Remote,
		recency   = .Days_7,
		sort      = .Best_Match,
	}

	for _ in 0 ..< 5 {
		rs, qerr := search_roles(s, pid_a, filt, false, context.temp_allocator)
		testing.expect(t, db.error_ok(qerr))
		for i in 0 ..< len(rs) {
			model.destroy_role(&rs[i], context.temp_allocator)
		}
		free_all(context.temp_allocator)
	}

	for i in 0 ..< ITERS {
		t0 := time.tick_now()
		rs, qerr := search_roles(s, pid_a, filt, false, context.temp_allocator)
		samples[i] = time.duration_seconds(time.tick_since(t0)) * 1000.0
		testing.expect(t, db.error_ok(qerr))
		testing.expect(t, len(rs) > 0)
		for j in 0 ..< len(rs) {
			model.destroy_role(&rs[j], context.temp_allocator)
		}
		free_all(context.temp_allocator)
	}

	slice.sort(samples)
	p50 := samples[ITERS / 2]
	p95 := samples[(ITERS * 95) / 100]
	mx := samples[ITERS - 1]
	fmt.printf("sqlite_500_roles: p50=%.3fms p95=%.3fms max=%.3fms\n", p50, p95, mx)

	when ODIN_OPTIMIZATION_MODE >= .Speed {
		testing.expectf(t, p95 < 5.0, "expected sqlite 500-role p95 < 5.0ms, got %.3fms", p95)
	} else {
		testing.expectf(t, p95 < 35.0, "expected debug sqlite 500-role p95 < 35.0ms, got %.3fms", p95)
	}
}
