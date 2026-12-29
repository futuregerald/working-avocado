package hunt

import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"
import "../model"

@(test)
test_bench_hunt_200_postings_extract_and_score :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, 128 * 1024, context.temp_allocator)
	strings.write_string(&sb, `{"jobs":[`)
	for i in 0 ..< 200 {
		if i > 0 { strings.write_byte(&sb, ',') }
		strings.write_string(&sb, `{"title":"Engineering Director `)
		strings.write_int(&sb, i)
		strings.write_string(&sb, `","location":"Remote (US)","isRemote":true,"jobUrl":"https://jobs.ashbyhq.com/acme-cloud/`)
		strings.write_int(&sb, i)
		strings.write_string(&sb, `?utm_source=feed","descriptionHtml":"<p>Own distributed cloud platform scheduling and reliability.</p><h3>Responsibilities</h3><ul><li>Lead 30 engineers</li></ul><h3>Requirements</h3><ul><li>10 years distributed systems</li></ul>","compensation":{"compensationTierSummary":"$270K - $320K"}}`)
	}
	strings.write_string(&sb, `]}`)
	payload := strings.to_string(sb)

	resume := "Engineering Director distributed systems cloud platform scheduling reliability kubernetes leadership"
	taste := model.Profile_Taste{
		target_titles        = "Engineering Director, VP Platform",
		target_keywords      = "distributed, cloud, platform, reliability",
		preferred_industries = "cloud, devtools",
		preferred_work_mode  = .Remote,
		min_comp_k           = 260,
	}

	start := time.now()
	parsed, ok := parse_ashby_json(payload, "Acme Cloud", context.temp_allocator)
	testing.expectf(t, ok, "parse_ashby_json failed len=%d head=%q", len(payload), payload[:min(len(payload), 120)])
	testing.expect_value(t, len(parsed), 200)

	sctx: Scorer_Context
	scorer_context_init(&sctx, resume, "Engineering Director", taste, context.temp_allocator)
	defer scorer_context_destroy(&sctx)

	total_score := 0
	for p in parsed {
		r := model.Role{
			company                  = p.company,
			title                    = p.title,
			location                 = p.location,
			work_mode                = p.work_mode,
			pay_max_k                = p.pay_max_k,
			full_jd_mandate          = p.full_jd_mandate,
			full_jd_responsibilities = p.full_jd_responsibilities,
			full_jd_requirements     = p.full_jd_requirements,
			vibe_source              = "Public blog",
			vibe_text                = "Strong engineering writing culture.",
		}
		res := score_role_with_ctx(r, &sctx, context.temp_allocator)
		total_score += res.fit_score
	}
	elapsed_ms := time.duration_milliseconds(time.since(start))
	fmt.printf("hunt_200_extract_and_score: %.3f ms (total_score=%d, budget 25.0 ms)\n", elapsed_ms, total_score)
	testing.expect(t, total_score > 0)
	when ODIN_OPTIMIZATION_MODE >= .Speed {
		testing.expectf(t, elapsed_ms < 25.0, "200-posting extract+score exceeded 25.0 ms budget: %.3f ms", elapsed_ms)
	}
}

@(test)
test_bench_taste_rescore_500_roles :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	roles := make([]model.Role, 500, context.temp_allocator)
	for i in 0 ..< 500 {
		roles[i] = model.Role{
			id                       = i64(i + 1),
			company                  = "Harbor Cloud",
			title                    = "Engineering Director Platform" if i % 2 == 0 else "Staff Infrastructure Architect",
			work_mode                = .Remote if i % 3 != 0 else .Hybrid,
			pay_max_k                = 240 + (i % 100),
			full_jd_mandate          = "Lead distributed platform teams delivering multi-region scheduling and observability.",
			full_jd_requirements     = "Strong systems engineering and cross-functional leadership.",
			vibe_source              = "Blog" if i % 2 == 0 else "",
			vibe_text                = "High autonomy" if i % 2 == 0 else "",
		}
	}
	resume := "Engineering Director distributed systems cloud platform observability kubernetes leadership"
	taste := model.Profile_Taste{
		target_titles        = "Engineering Director, VP Engineering",
		target_keywords      = "distributed, platform, observability, scheduling",
		avoid_keywords       = "gambling, adtech",
		preferred_industries = "cloud, infrastructure",
		preferred_work_mode  = .Remote,
		min_comp_k           = 260,
		learned_boosts       = "scheduling:4,observability:3,platform:2",
		learned_penalties    = "adtech:4,onsite:3",
	}

	start := time.now()
	sctx: Scorer_Context
	scorer_context_init(&sctx, resume, "Engineering Director", taste, context.temp_allocator)
	defer scorer_context_destroy(&sctx)

	sum := 0
	for r in roles {
		res := score_role_with_ctx(r, &sctx, context.temp_allocator)
		sum += res.fit_score
	}
	elapsed_ms := time.duration_milliseconds(time.since(start))
	fmt.printf("taste_rescore_500_roles: %.3f ms (sum=%d, budget 5.0 ms)\n", elapsed_ms, sum)
	testing.expect(t, sum > 0)
	when ODIN_OPTIMIZATION_MODE >= .Speed {
		testing.expectf(t, elapsed_ms < 5.0, "500-role taste rescore exceeded 5.0 ms budget: %.3f ms", elapsed_ms)
	}
}

@(test)
test_bench_market_trends_500_roles :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	roles := make([]model.Role, 500, context.temp_allocator)
	for i in 0 ..< 500 {
		stages := [4]model.Stage{.Up_Next, .Applied, .Interviewing, .Offer}
		sources := [4]string{"Ashby", "Greenhouse", "Lever", "HN"}
		roles[i] = model.Role{
			id                       = i64(i + 1),
			company                  = "Harbor Cloud",
			title                    = "Engineering Director Platform",
			pay_max_k                = 0 if i % 5 == 0 else (240 + (i % 120)),
			fit_score                = 70 + (i % 28),
			fit_tier                 = .Solid_Fit if i % 4 != 0 else .Stretch,
			stage                    = stages[i % 4],
			age_days                 = i % 21,
			source                   = sources[i % 4],
			is_stale                 = (i % 17 == 0),
			full_jd_requirements     = "Go, Kubernetes, PostgreSQL, Terraform, Observability, Distributed Systems",
		}
	}
	resume := "Go Kubernetes PostgreSQL platform engineering leadership"

	start := time.now()
	mt := compute_market_trends(roles, resume, context.temp_allocator)
	elapsed_ms := time.duration_milliseconds(time.since(start))
	fmt.printf("market_trends_500_roles: %.3f ms (median=$%dk, budget 3.0 ms)\n", elapsed_ms, mt.comp_median_k)
	testing.expect_value(t, mt.total_roles, 500)
	testing.expect(t, mt.comp_median_k > 0)
	when ODIN_OPTIMIZATION_MODE >= .Speed {
		testing.expectf(t, elapsed_ms < 3.0, "500-role market trends exceeded 3.0 ms budget: %.3f ms", elapsed_ms)
	}
}

@(test)
test_bench_schedule_next_run_10000 :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	scheds := [4]model.Hunt_Schedule{
		{cadence = .Daily, run_hour = 8, run_minute = 30, timezone_offset_min = -300, enabled = true},
		{cadence = .Weekdays, run_hour = 9, run_minute = 0, timezone_offset_min = 0, enabled = true},
		{cadence = .Weekly, weekday = 1, run_hour = 7, run_minute = 45, timezone_offset_min = 60, enabled = true},
		{cadence = .Interval_Hours, interval_hours = 6, last_run_at = 1_750_000_000, enabled = true},
	}

	start := time.now()
	acc: i64 = 0
	for i in 0 ..< 10_000 {
		s := scheds[i & 3]
		acc += compute_next_run_unix(s, 1_750_000_000 + i64(i) * 900)
	}
	elapsed_ms := time.duration_milliseconds(time.since(start))
	fmt.printf("schedule_next_run_10000: %.3f ms (acc=%d, budget 2.0 ms)\n", elapsed_ms, acc)
	testing.expect(t, acc > 0)
	when ODIN_OPTIMIZATION_MODE >= .Speed {
		testing.expectf(t, elapsed_ms < 2.0, "10,000 schedule evaluations exceeded 2.0 ms budget: %.3f ms", elapsed_ms)
	}
}
