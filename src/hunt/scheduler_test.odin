package hunt

import "core:net"
import "core:strings"
import "core:testing"
import jnet "jatelo:net"
import "../model"

@(test)
test_schedule_next_run_cadences_and_boundaries :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	day_2024_02_28_07_00_utc :: i64(1709103600)
	daily_sched := model.Hunt_Schedule{
		cadence             = .Daily,
		run_hour            = 8,
		run_minute          = 0,
		timezone_offset_min = 0,
		enabled             = true,
	}
	next_same_day := compute_next_run_unix(daily_sched, day_2024_02_28_07_00_utc)
	testing.expect_value(t, next_same_day, day_2024_02_28_07_00_utc + 3600)

	day_2024_02_28_09_00_utc :: i64(1709110800)
	next_leap_day := compute_next_run_unix(daily_sched, day_2024_02_28_09_00_utc)
	testing.expect_value(t, next_leap_day, day_2024_02_28_07_00_utc + 3600 + 86400)

	dec_31_2025_23_30_utc :: i64(1767223800)
	next_new_year := compute_next_run_unix(daily_sched, dec_31_2025_23_30_utc)
	testing.expect_value(t, next_new_year, i64(1767254400))

	tz_sched := model.Hunt_Schedule{
		cadence             = .Daily,
		run_hour            = 8,
		run_minute          = 30,
		timezone_offset_min = -300,
		enabled             = true,
	}
	next_tz := compute_next_run_unix(tz_sched, i64(1767225600))
	testing.expect_value(t, next_tz, i64(1767274200))

	fri_2026_01_02_18_00_utc :: i64(1767376800)
	weekdays_sched := model.Hunt_Schedule{
		cadence    = .Weekdays,
		run_hour   = 8,
		run_minute = 0,
		enabled    = true,
	}
	next_mon := compute_next_run_unix(weekdays_sched, fri_2026_01_02_18_00_utc)
	mon_2026_01_05_08_00_utc :: i64(1767600000)
	testing.expect_value(t, next_mon, mon_2026_01_05_08_00_utc)

	sat_2026_01_03_07_00_utc :: i64(1767423600)
	next_from_sat := compute_next_run_unix(weekdays_sched, sat_2026_01_03_07_00_utc)
	testing.expect_value(t, next_from_sat, mon_2026_01_05_08_00_utc)

	weekly_sched := model.Hunt_Schedule{
		cadence    = .Weekly,
		weekday    = 3,
		run_hour   = 9,
		run_minute = 15,
		enabled    = true,
	}
	wed_2026_01_07_09_15_utc :: i64(1767777300)
	testing.expect_value(t, compute_next_run_unix(weekly_sched, mon_2026_01_05_08_00_utc), wed_2026_01_07_09_15_utc)
	testing.expect_value(t, compute_next_run_unix(weekly_sched, wed_2026_01_07_09_15_utc), wed_2026_01_07_09_15_utc + 7 * 86400)

	interval_sched := model.Hunt_Schedule{
		cadence        = .Interval_Hours,
		interval_hours = 6,
		last_run_at    = 1_750_000_000,
		enabled        = true,
	}
	testing.expect_value(t, compute_next_run_unix(interval_sched, 1_750_010_000), i64(1_750_021_600))
	testing.expect(t, compute_next_run_unix(model.Hunt_Schedule{cadence = .Interval_Hours, interval_hours = 0}, 1000) == 4600)
	testing.expect(t, compute_next_run_unix(model.Hunt_Schedule{cadence = .Interval_Hours, interval_hours = 999}, 1000) == 1000 + 168 * 3600)

	due_sched := model.Hunt_Schedule{enabled = true, next_run_at = 1000}
	testing.expect(t, is_schedule_due(due_sched, 1000))
	testing.expect(t, !is_schedule_due(due_sched, 999))
	due_sched.enabled = false
	testing.expect(t, !is_schedule_due(due_sched, 1000))

	summary := format_schedule_cadence_summary(weekly_sched, context.temp_allocator)
	testing.expect_value(t, summary, "Weekly Wed at 09:15")

	queries := parse_custom_queries("Director of Eng, VP Platform\nStaff Infra; ;Principal", context.allocator)
	defer destroy_string_slice(queries)
	testing.expect_value(t, len(queries), 4)
	testing.expect_value(t, queries[0], "Director of Eng")
	testing.expect_value(t, queries[3], "Principal")
}

@(private="file")
sched_test_dns :: proc(user: rawptr, host: string, allocator := context.temp_allocator) -> ([]net.Address, bool) {
	_ = user
	_ = host
	addrs := make([]net.Address, 1, allocator)
	addrs[0] = net.IP4_Address{93, 184, 216, 34}
	return addrs, true
}

@(test)
test_run_hunt_sync_sources_and_custom_queries_dedup :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	mock: jnet.Mock_Transport
	jnet.mock_transport_init(&mock)
	defer jnet.mock_transport_destroy(&mock)

	ashby_body := `{"jobs":[{"title":"Director of Platform","location":"Remote US","isRemote":true,"jobUrl":"https://jobs.ashbyhq.com/northstar/1","descriptionHtml":"<p>Own cloud platform.</p>"},{"title":"Existing Role","location":"Remote US","isRemote":true,"jobUrl":"https://jobs.ashbyhq.com/northstar/existing","descriptionHtml":"<p>Already tracked.</p>"}]}`
	hn_body := `{"hits":[{"objectID":"101","comment_text":"Cedar Systems | VP Engineering | Remote | https://jobs.ashbyhq.com/cedar/vp","created_at_i":1750000000}]}`

	jnet.mock_on(&mock, .Get, "https://api.ashbyhq.com/posting-api/job-board/northstar?includeCompensation=true", 200, ashby_body)
	jnet.mock_on(&mock, .Get, "https://hn.algolia.com/api/v1/search_by_date?query=VP%20Engineering&tags=(comment,story)&hitsPerPage=30", 200, hn_body)

	sources := []model.Job_Source{
		{id = 10, profile_id = 1, kind = .Ashby, slug_or_url = "northstar", label = "Northstar", enabled = true},
	}
	existing_urls := []string{"https://jobs.ashbyhq.com/northstar/existing"}
	custom_queries := []string{"VP Engineering"}

	opts := Fetch_Options{
		transport    = jnet.mock_transport_as_transport(&mock),
		dns_resolver = sched_test_dns,
	}
	batch := run_hunt_sync(1, "Engineering Director", "platform cloud leadership", model.Profile_Taste{}, sources, custom_queries, existing_urls, nil, opts, 7, context.allocator)
	defer destroy_hunt_batch_result(&batch)

	testing.expect_value(t, batch.schedule_id, i64(7))
	testing.expect_value(t, batch.checked_count, 2)
	testing.expect_value(t, len(batch.source_outcomes), 1)
	testing.expect_value(t, batch.source_outcomes[0].source_id, i64(10))
	testing.expect(t, len(batch.roles) >= 1)

	found_platform := false
	found_existing := false
	for r in batch.roles {
		if strings.contains(r.title, "Director of Platform") { found_platform = true }
		if strings.contains(r.title, "Existing Role") { found_existing = true }
	}
	testing.expect(t, found_platform)
	testing.expect(t, !found_existing)
}

@(test)
test_schedule_local_summary_and_next_run_preview :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	testing.expect_value(t, format_hour_12h(0, 0), "12:00 AM")
	testing.expect_value(t, format_hour_12h(8, 30), "8:30 AM")
	testing.expect_value(t, format_hour_12h(12, 0), "12:00 PM")
	testing.expect_value(t, format_hour_12h(17, 45), "5:45 PM")

	wd_sched := model.Hunt_Schedule{cadence = .Weekdays, run_hour = 8, run_minute = 30, timezone_offset_min = -240, enabled = true}
	testing.expect_value(t, format_schedule_local_summary(wd_sched, "EDT", context.temp_allocator), "Weekdays at 8:30 AM EDT")
	testing.expect_value(t, format_schedule_cadence_summary(wd_sched, context.temp_allocator), "Weekdays at 08:30")

	int_sched := model.Hunt_Schedule{cadence = .Interval_Hours, interval_hours = 6, enabled = true}
	testing.expect_value(t, format_schedule_local_summary(int_sched, "EDT", context.temp_allocator), "Every 6h")

	now_utc := i64(1767225600)
	next_utc := compute_next_run_unix(model.Hunt_Schedule{
		cadence             = .Daily,
		run_hour            = 8,
		run_minute          = 30,
		timezone_offset_min = -300,
		enabled             = true,
	}, now_utc)
	prev := format_next_run_preview(next_utc, now_utc, -300, "EST", context.temp_allocator)
	testing.expect_value(t, prev, "Next run: Tomorrow 8:30 AM EST")
}
