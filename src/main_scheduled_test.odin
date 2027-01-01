package main

import "core:net"
import "core:testing"
import "jatelo:db"
import jnet "jatelo:net"
import "./model"
import store "./store"

@(private="file")
cli_test_dns :: proc(user: rawptr, host: string, allocator := context.temp_allocator) -> ([]net.Address, bool) {
	_ = user
	_ = host
	addrs := make([]net.Address, 1, allocator)
	addrs[0] = net.IP4_Address{93, 184, 216, 34}
	return addrs, true
}

@(test)
test_run_scheduled_cli_due_stale_force_and_profile_filter :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer store.close_store(s)

	pid_a, _ := store.create_profile(s, "Alex Runner", "Engineering Director", slug = "alex-runner")
	pid_b, _ := store.create_profile(s, "Jordan Other", "Staff Engineer", slug = "jordan-other")

	_, _, _ = store.upsert_job_source(s, pid_a, model.Job_Source{
		kind        = .Ashby,
		slug_or_url = "northstar",
		label       = "Northstar",
		enabled     = true,
	})
	rid_stale, _ := store.create_role(s, pid_a, model.Role{
		company   = "Old Co",
		title     = "Director of Eng",
		apply_url = "https://jobs.ashbyhq.com/oldco/closed-1",
		fit_score = 88,
	})
	_ = rid_stale

	now_ts :: i64(1_750_000_000)

	sid_due, _ := store.upsert_schedule(s, pid_a, model.Hunt_Schedule{
		name                = "Due Daily",
		cadence             = .Daily,
		interval_hours      = 24,
		run_hour            = 8,
		run_minute          = 0,
		include_stale_audit = true,
		enabled             = true,
		next_run_at         = now_ts - 60,
	})
	sid_future, _ := store.upsert_schedule(s, pid_a, model.Hunt_Schedule{
		name           = "Future Daily",
		cadence        = .Daily,
		interval_hours = 24,
		run_hour       = 20,
		run_minute     = 0,
		enabled        = true,
		next_run_at    = now_ts + 36000,
	})
	sid_disabled, _ := store.upsert_schedule(s, pid_a, model.Hunt_Schedule{
		name           = "Disabled Daily",
		cadence        = .Daily,
		interval_hours = 24,
		run_hour       = 8,
		run_minute     = 0,
		enabled        = false,
		next_run_at    = now_ts - 120,
	})
	sid_b, _ := store.upsert_schedule(s, pid_b, model.Hunt_Schedule{
		name           = "Other Profile Due",
		cadence        = .Daily,
		interval_hours = 24,
		run_hour       = 8,
		run_minute     = 0,
		enabled        = true,
		next_run_at    = now_ts - 60,
	})
	_ = sid_future
	_ = sid_disabled
	_ = sid_b

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)

	ashby_body := `{"jobs":[{"title":"VP Platform","location":"Remote US","isRemote":true,"jobUrl":"https://jobs.ashbyhq.com/northstar/vp-1","descriptionHtml":"<p>Own platform reliability.</p>"}]}`
	jnet.mock_on(&mt, .Get, "https://api.ashbyhq.com/posting-api/job-board/northstar?includeCompensation=true", 200, ashby_body)
	jnet.mock_on(&mt, .Get, "https://api.ashbyhq.com/posting-api/job-board/northstar", 200, ashby_body)
	jnet.mock_on(&mt, .Get, "https://api.ashbyhq.com/posting-api/job-board/oldco", 404, "{}")
	jnet.mock_on(&mt, .Head, "https://jobs.ashbyhq.com/oldco/closed-1", 404, "")
	jnet.mock_on(&mt, .Get, "https://jobs.ashbyhq.com/oldco/closed-1", 404, "not found")
	jnet.mock_on(&mt, .Head, "https://jobs.ashbyhq.com/northstar/vp-1", 200, "")
	jnet.mock_on(&mt, .Get, "https://jobs.ashbyhq.com/northstar/vp-1", 200, "active")

	exec1, new1, stale1, ok1 := run_scheduled_cli(s, "alex-runner", 0, false, jnet.mock_transport_as_transport(&mt), now_ts, cli_test_dns)
	testing.expect(t, ok1)
	testing.expect_value(t, exec1, 1)
	testing.expect_value(t, new1, 1)
	testing.expect_value(t, stale1, 1)

	got_due, found_due, gerr := store.get_schedule(s, pid_a, sid_due)
	testing.expect(t, db.error_ok(gerr))
	testing.expect(t, found_due)
	defer model.destroy_hunt_schedule(&got_due)
	testing.expect(t, got_due.next_run_at > now_ts)
	testing.expect_value(t, got_due.last_run_at, now_ts)

	runs_b, rb_err := store.list_schedule_runs(s, pid_b, 0, 10)
	testing.expect(t, db.error_ok(rb_err))
	defer {
		for i in 0 ..< len(runs_b) { model.destroy_schedule_run(&runs_b[i]) }
		delete(runs_b)
	}
	testing.expect_value(t, len(runs_b), 0)

	exec2, _, _, ok2 := run_scheduled_cli(s, "alex-runner", 0, false, jnet.mock_transport_as_transport(&mt), now_ts, cli_test_dns)
	testing.expect(t, ok2)
	testing.expect_value(t, exec2, 0)

	exec3, _, _, ok3 := run_scheduled_cli(s, "alex-runner", 0, true, jnet.mock_transport_as_transport(&mt), now_ts, cli_test_dns)
	testing.expect(t, ok3)
	testing.expect_value(t, exec3, 2)
}
