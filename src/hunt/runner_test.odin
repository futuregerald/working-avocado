package hunt

import "core:mem"
import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import jnet "jatelo:net"
import "../model"

@(private="file")
runner_test_dns :: proc(user: rawptr, host: string, allocator: mem.Allocator) -> ([]net.Address, bool) {
	_ = user
	_ = host
	out := make([]net.Address, 1, allocator)
	out[0] = net.IP4_Address{93, 184, 216, 34}
	return out, true
}

@(private="file")
Wake_Counter :: struct {
	hits: int,
}

@(private="file")
test_wake_cb :: proc(user: rawptr) {
	c := cast(^Wake_Counter)user
	if c != nil {
		sync.atomic_add(&c.hits, 1)
	}
}

@(test)
test_runner_async_hunt_dedup_scoring_and_source_discovery :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)

	jnet.mock_on(
		&mt,
		.Get,
		"https://api.ashbyhq.com/posting-api/job-board/acme-cloud?includeCompensation=true",
		200,
		`{"jobs":[
			{"title":"Existing Role","location":"Remote","isRemote":true,"jobUrl":"https://jobs.ashbyhq.com/acme-cloud/existing","compensation":{"compensationTierSummary":"$280K - $320K"}},
			{"title":"Director of Runtime","location":"Remote","isRemote":true,"jobUrl":"https://jobs.ashbyhq.com/acme-cloud/new-1?utm_source=x","descriptionHtml":"<p>Own distributed cloud runtime platform.</p>","compensation":{"compensationTierSummary":"$290K - $340K"}}
		]}`,
	)
	jnet.mock_on(
		&mt,
		.Get,
		"https://hn.algolia.com/api/v1/search_by_date?query=remote%20platform&tags=(comment,story)&hitsPerPage=30",
		200,
		`{"hits":[{"objectID":"55","comment_text":"Cedar Labs | VP Platform | Remote | $300k | https://boards.greenhouse.io/cedar-labs/jobs/9"}]}`,
	)

	r: Async_Runner
	runner_init(&r)
	defer runner_destroy(&r)

	wakes := Wake_Counter{}
	runner_set_wake(&r, test_wake_cb, &wakes)

	sources := [2]model.Job_Source{
		{id = 1, profile_id = 10, kind = .Ashby, slug_or_url = "acme-cloud", label = "Acme Cloud", enabled = true},
		{id = 2, profile_id = 10, kind = .HN_Algolia, slug_or_url = "remote platform", label = "HN Remote", enabled = true},
	}
	existing_urls := [1]string{"https://jobs.ashbyhq.com/acme-cloud/existing"}
	taste := model.Profile_Taste{
		profile_id          = 10,
		target_titles       = "Director, VP Platform",
		target_keywords     = "distributed, runtime, platform",
		preferred_work_mode = .Remote,
		min_comp_k          = 260,
	}
	opts := Fetch_Options{
		transport    = jnet.mock_transport_as_transport(&mt),
		dns_resolver = runner_test_dns,
	}

	started := runner_start_hunt(&r, 10, "Engineering Director", "Distributed cloud runtime platform leader", taste, sources[:], existing_urls[:], nil, opts)
	testing.expect(t, started)

	got := false
	batch: Hunt_Batch_Result
	for _ in 0 ..< 200 {
		if b, ok := runner_poll_hunt(&r); ok {
			batch = b
			got = true
			break
		}
		time.sleep(5 * time.Millisecond)
	}
	testing.expect(t, got)
	defer destroy_hunt_batch_result(&batch)

	testing.expect_value(t, batch.profile_id, i64(10))
	testing.expect_value(t, batch.checked_count, 2)
	testing.expect_value(t, len(batch.roles), 2)
	testing.expect(t, batch.roles[0].fit_score > 0)
	testing.expect(t, len(batch.discovered_sources) >= 1)
	testing.expect_value(t, batch.discovered_sources[0].kind, model.Job_Source_Kind.Greenhouse)
	testing.expect_value(t, batch.discovered_sources[0].slug_or_url, "cedar-labs")
	testing.expect(t, sync.atomic_load(&wakes.hits) >= 1)
	testing.expect_value(t, runner_status(&r), Runner_Status.Idle)
}

@(test)
test_runner_async_fetch_jd_and_cancel :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)

	jnet.mock_on(
		&mt,
		.Get,
		"https://acme.example.com/jobs/runtime",
		200,
		`<html><head><title>Director of Runtime | Acme</title></head><body><h1>Director of Runtime</h1><p>Lead multi-region runtime.</p><h2>Responsibilities</h2><ul><li>Scale clusters</li></ul><h2>Requirements</h2><ul><li>Distributed systems</li></ul><a href="https://jobs.lever.co/acme-eng/1">Apply</a></body></html>`,
	)

	r: Async_Runner
	runner_init(&r)
	defer runner_destroy(&r)

	opts := Fetch_Options{
		transport    = jnet.mock_transport_as_transport(&mt),
		dns_resolver = runner_test_dns,
	}

	ok_start := runner_start_fetch_jd(&r, 10, 42, "https://acme.example.com/jobs/runtime", opts)
	testing.expect(t, ok_start)

	got := false
	outcome: JD_Fetch_Outcome
	for _ in 0 ..< 200 {
		if o, ok := runner_poll_jd(&r); ok {
			outcome = o
			got = true
			break
		}
		time.sleep(5 * time.Millisecond)
	}
	testing.expect(t, got)
	defer destroy_jd_fetch_outcome(&outcome)

	testing.expect(t, outcome.ok)
	testing.expect_value(t, outcome.profile_id, i64(10))
	testing.expect_value(t, outcome.role_id, i64(42))
	testing.expect(t, strings.contains(outcome.jd.mandate, "Lead multi-region runtime"))
	testing.expect(t, strings.contains(outcome.jd.responsibilities, "Scale clusters"))
	testing.expect(t, len(outcome.discovered_sources) >= 1)

	runner_cancel(&r)
	testing.expect_value(t, runner_status(&r), Runner_Status.Idle)
}

@(test)
test_runner_async_prep_research_and_stale_audit :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)

	jnet.mock_on(&mt, .Head, "https://jobs.example.com/stale-1", 404, "")
	jnet.mock_on(&mt, .Head, "https://jobs.example.com/live-2", 200, "")
	jnet.mock_on(&mt, .Get, "https://jobs.example.com/live-2", 200, `<html><body><h1>Director</h1><p>Hiring now for platform leadership.</p></body></html>`)

	r: Async_Runner
	runner_init(&r)
	defer runner_destroy(&r)

	opts := Fetch_Options{
		transport    = jnet.mock_transport_as_transport(&mt),
		dns_resolver = runner_test_dns,
	}

	role := model.Role{
		id                   = 77,
		company              = "Northstar",
		title                = "Director Platform",
		full_jd_requirements = "Go, Kubernetes, Terraform",
	}
	testing.expect(t, runner_start_prep_research(&r, 10, role, "Go and Kubernetes", nil, opts))

	got_prep := false
	prep_out: Prep_Research_Outcome
	for _ in 0 ..< 200 {
		if o, ok := runner_poll_prep_research(&r); ok {
			prep_out = o
			got_prep = true
			break
		}
		time.sleep(5 * time.Millisecond)
	}
	testing.expect(t, got_prep)
	defer destroy_prep_research_outcome(&prep_out)
	testing.expect_value(t, prep_out.role_id, i64(77))
	testing.expect(t, len(prep_out.items) >= 4)

	audit_roles := [2]model.Role{
		{id = 1, apply_url = "https://jobs.example.com/stale-1"},
		{id = 2, apply_url = "https://jobs.example.com/live-2"},
	}
	testing.expect(t, runner_start_stale_audit(&r, 10, audit_roles[:], opts))

	got_audit := false
	audit_out: Stale_Audit_Outcome
	for _ in 0 ..< 200 {
		if o, ok := runner_poll_stale_audit(&r); ok {
			audit_out = o
			got_audit = true
			break
		}
		time.sleep(5 * time.Millisecond)
	}
	testing.expect(t, got_audit)
	defer destroy_stale_audit_outcome(&audit_out)
	testing.expect_value(t, audit_out.profile_id, i64(10))
	testing.expect_value(t, audit_out.checked_count, 2)
	testing.expect_value(t, audit_out.stale_count, 1)
	checked, total := runner_audit_progress(&r)
	testing.expect_value(t, checked, 2)
	testing.expect_value(t, total, 2)

	mt_offline: jnet.Mock_Transport
	jnet.mock_transport_init(&mt_offline)
	defer jnet.mock_transport_destroy(&mt_offline)
	jnet.mock_on(&mt_offline, .Head, "https://jobs.example.com/stale-1", 503, "")
	jnet.mock_on(&mt_offline, .Head, "https://jobs.example.com/live-2", 429, "")
	opts_off := Fetch_Options{
		transport    = jnet.mock_transport_as_transport(&mt_offline),
		dns_resolver = runner_test_dns,
	}
	testing.expect(t, runner_start_stale_audit(&r, 10, audit_roles[:], opts_off))
	got_off := false
	off_out: Stale_Audit_Outcome
	for _ in 0 ..< 200 {
		if o, ok := runner_poll_stale_audit(&r); ok {
			off_out = o
			got_off = true
			break
		}
		time.sleep(5 * time.Millisecond)
	}
	testing.expect(t, got_off)
	defer destroy_stale_audit_outcome(&off_out)
	testing.expect_value(t, off_out.checked_count, 0)
	testing.expect_value(t, off_out.stale_count, 0)
}

@(test)
test_hunt_enforces_blocklist_and_async_url_import :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)

	jnet.mock_on(
		&mt,
		.Get,
		"https://api.ashbyhq.com/posting-api/job-board/acme-cloud?includeCompensation=true",
		200,
		`{"jobs":[
			{"title":"Engineering Intern","location":"Remote","isRemote":true,"jobUrl":"https://jobs.ashbyhq.com/acme-cloud/intern-1"},
			{"title":"Director of Runtime","location":"Remote","isRemote":true,"jobUrl":"https://jobs.ashbyhq.com/acme-cloud/dir-1"}
		]}`,
	)
	jnet.mock_on(
		&mt,
		.Get,
		"https://api.lever.co/v0/postings/vela-sys/abc123?mode=json",
		200,
		`{"text":"VP of Infrastructure","hostedUrl":"https://jobs.lever.co/vela-sys/abc123","categories":{"location":"Remote US"},"descriptionPlain":"Lead cloud infrastructure ($310k - $350k)."}`,
	)

	opts := Fetch_Options{
		transport    = jnet.mock_transport_as_transport(&mt),
		dns_resolver = runner_test_dns,
	}
	sources := [1]model.Job_Source{
		{id = 1, profile_id = 10, kind = .Ashby, slug_or_url = "acme-cloud", label = "Acme Cloud", enabled = true},
	}
	rules := [1]model.Blocklist_Rule{
		{id = 1, profile_id = 10, scope = .Title, pattern = "*Intern*", enabled = true},
	}

	batch := run_hunt_sync(10, "Director", "Cloud runtime", model.Profile_Taste{}, sources[:], nil, nil, nil, opts, 0, context.allocator, rules[:])
	defer destroy_hunt_batch_result(&batch)
	testing.expect_value(t, len(batch.roles), 1)
	testing.expect_value(t, batch.roles[0].title, "Director of Runtime")

	r: Async_Runner
	runner_init(&r)
	defer runner_destroy(&r)

	testing.expect(t, runner_start_import_url(&r, 10, "https://jobs.lever.co/vela-sys/abc123", opts))
	got := false
	out: URL_Import_Outcome
	for _ in 0 ..< 200 {
		if o, ok := runner_poll_import_url(&r); ok {
			out = o
			got = true
			break
		}
		time.sleep(5 * time.Millisecond)
	}
	testing.expect(t, got)
	defer destroy_url_import_outcome(&out)
	testing.expect(t, out.ok)
	testing.expect_value(t, out.role.title, "VP of Infrastructure")
	testing.expect_value(t, out.role.pay_max_k, 350)
}
