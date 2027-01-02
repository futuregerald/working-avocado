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

@(private="file")
Stream_Test_Transport_State :: struct {
	mu:              sync.Mutex,
	release_second:  bool,
	second_entered:  bool,
}

@(private="file")
stream_test_http_handler :: proc(req: jnet.Request, attempt: int, user: rawptr, allocator: mem.Allocator) -> jnet.Response {
	_ = attempt
	st := cast(^Stream_Test_Transport_State)user
	if strings.contains(req.url, "first-board") {
		body := `{"jobs":[{"title":"Director of Platform","location":"Remote","isRemote":true,"jobUrl":"https://jobs.ashbyhq.com/first-board/1","compensation":{"compensationTierSummary":"$290K - $330K"}}]}`
		b := make([]u8, len(body), allocator)
		copy(b, transmute([]u8)body)
		return jnet.Response{status_code = 200, body = b, allocator = allocator}
	}
	sync.atomic_store(&st.second_entered, true)
	for _ in 0 ..< 200 {
		if sync.atomic_load(&st.release_second) {
			break
		}
		time.sleep(5 * time.Millisecond)
	}
	body := `{"jobs":[{"title":"VP of Engineering","location":"Remote","isRemote":true,"jobUrl":"https://jobs.ashbyhq.com/second-board/2","compensation":{"compensationTierSummary":"$310K - $360K"}}]}`
	b := make([]u8, len(body), allocator)
	copy(b, transmute([]u8)body)
	return jnet.Response{status_code = 200, body = b, allocator = allocator}
}

@(test)
test_runner_incremental_streamed_roles_and_stale_generation_drop :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)

	hst := Stream_Test_Transport_State{}
	jnet.mock_on_handler(&mt, .Get, "https://api.ashbyhq.com/posting-api/job-board/first-board?includeCompensation=true", stream_test_http_handler, &hst)
	jnet.mock_on_handler(&mt, .Get, "https://api.ashbyhq.com/posting-api/job-board/second-board?includeCompensation=true", stream_test_http_handler, &hst)

	r: Async_Runner
	runner_init(&r)
	defer runner_destroy(&r)

	wakes := Wake_Counter{}
	runner_set_wake(&r, test_wake_cb, &wakes)

	sources := [2]model.Job_Source{
		{id = 1, profile_id = 10, kind = .Ashby, slug_or_url = "first-board", label = "First Board", enabled = true},
		{id = 2, profile_id = 10, kind = .Ashby, slug_or_url = "second-board", label = "Second Board", enabled = true},
	}
	opts := Fetch_Options{
		transport    = jnet.mock_transport_as_transport(&mt),
		dns_resolver = runner_test_dns,
	}

	testing.expect(t, runner_start_hunt(&r, 10, "Director", "Cloud platform", model.Profile_Taste{}, sources[:], nil, nil, opts))

	streamed := make([dynamic]model.Role, 0, 4, context.allocator)
	defer {
		for i in 0 ..< len(streamed) { model.destroy_role(&streamed[i]) }
		delete(streamed)
	}

	got_first_before_finish := false
	for _ in 0 ..< 200 {
		n := runner_poll_streamed_roles(&r, &streamed, 10, context.allocator)
		if n > 0 && runner_status(&r) == .Hunting {
			got_first_before_finish = true
			break
		}
		time.sleep(5 * time.Millisecond)
	}
	testing.expect(t, got_first_before_finish)
	testing.expect_value(t, len(streamed), 1)
	testing.expect_value(t, streamed[0].title, "Director of Platform")
	testing.expect(t, sync.atomic_load(&wakes.hits) >= 1)

	sync.atomic_store(&hst.release_second, true)

	got_batch := false
	batch: Hunt_Batch_Result
	for _ in 0 ..< 200 {
		_ = runner_poll_streamed_roles(&r, &streamed, 10, context.allocator)
		if b, ok := runner_poll_hunt(&r); ok {
			batch = b
			got_batch = true
			break
		}
		time.sleep(5 * time.Millisecond)
	}
	testing.expect(t, got_batch)
	defer destroy_hunt_batch_result(&batch)
	_ = runner_poll_streamed_roles(&r, &streamed, 10, context.allocator)
	testing.expect_value(t, len(streamed), 2)
	testing.expect_value(t, len(batch.roles), 2)

	sync.atomic_store(&hst.release_second, false)
	sync.atomic_store(&hst.second_entered, false)
	testing.expect(t, runner_start_hunt(&r, 10, "Director", "Cloud platform", model.Profile_Taste{}, sources[:], nil, nil, opts))
	for _ in 0 ..< 200 {
		if sync.atomic_load(&hst.second_entered) {
			break
		}
		time.sleep(5 * time.Millisecond)
	}
	runner_cancel(&r)
	sync.atomic_store(&hst.release_second, true)

	stale_out := make([dynamic]model.Role, 0, 4, context.allocator)
	defer {
		for i in 0 ..< len(stale_out) { model.destroy_role(&stale_out[i]) }
		delete(stale_out)
	}
	dropped_n := runner_poll_streamed_roles(&r, &stale_out, 10, context.allocator)
	testing.expect_value(t, dropped_n, 0)
	testing.expect_value(t, len(stale_out), 0)
}

@(test)
test_runner_7ats_dispatch_posting_count_suppressed_memory_and_manual_check :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)

	jnet.mock_on(&mt, .Get, "https://api.smartrecruiters.com/v1/companies/sr-co/postings?limit=100&offset=0", 200, `{"totalFound":2,"content":[{"id":"100","name":"Suppressed URL Role","company":{"name":"SR Co"},"location":{"remote":true}},{"id":"101","name":"Keep Role","company":{"name":"SR Co"},"location":{"remote":true}}]}`)
	jnet.mock_on(&mt, .Get, "https://apply.workable.com/api/v1/widget/accounts/wk-co", 200, `{"jobs":[{"title":"Suppressed Key Role","shortcode":"W1","url":"https://apply.workable.com/wk-co/j/W1","telecommuting":true}]}`)
	jnet.mock_on(&mt, .Get, "https://rc-co.recruitee.com/api/offers/", 200, `{"offers":[{"title":"Recruitee Director","slug":"rec-dir","remote":true,"careers_url":"https://rc-co.recruitee.com/o/rec-dir"}]}`)
	jnet.mock_on(&mt, .Get, "https://pp-co.pinpointhq.com/postings.json", 200, `{"data":[{"id":"77","title":"Pinpoint VP","url":"https://pp-co.pinpointhq.com/postings/77","workplace_type":"remote"}]}`)

	jnet.mock_on(&mt, .Head, "https://jobs.example.com/bot-403", 403, "")

	opts := Fetch_Options{
		transport    = jnet.mock_transport_as_transport(&mt),
		dns_resolver = runner_test_dns,
	}

	sources := [4]model.Job_Source{
		{id = 11, profile_id = 10, kind = .SmartRecruiters, slug_or_url = "sr-co", label = "SR Co", enabled = true},
		{id = 12, profile_id = 10, kind = .Workable, slug_or_url = "wk-co", label = "WK Co", enabled = true},
		{id = 13, profile_id = 10, kind = .Recruitee, slug_or_url = "rc-co", label = "RC Co", enabled = true},
		{id = 14, profile_id = 10, kind = .Pinpoint, slug_or_url = "pp-co", label = "PP Co", enabled = true},
	}
	sup_urls := [1]string{"https://jobs.smartrecruiters.com/sr-co/100"}
	sup_keys := [1]string{"wk co|suppressed key role"}

	batch := run_hunt_sync(
		10,
		"Director",
		"Distributed systems",
		model.Profile_Taste{},
		sources[:],
		nil,
		nil,
		nil,
		opts,
		0,
		context.allocator,
		nil,
		nil,
		nil,
		sup_urls[:],
		sup_keys[:],
	)
	defer destroy_hunt_batch_result(&batch)

	testing.expect_value(t, batch.checked_count, 4)
	testing.expect_value(t, len(batch.source_outcomes), 4)
	testing.expect_value(t, batch.source_outcomes[0].posting_count, 2)
	testing.expect_value(t, batch.source_outcomes[1].posting_count, 1)
	testing.expect_value(t, len(batch.roles), 3)
	for role in batch.roles {
		testing.expect(t, role.title != "Suppressed URL Role")
		testing.expect(t, role.title != "Suppressed Key Role")
	}

	r: Async_Runner
	runner_init(&r)
	defer runner_destroy(&r)

	audit_roles := [1]model.Role{{id = 5, apply_url = "https://jobs.example.com/bot-403"}}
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
	testing.expect_value(t, audit_out.manual_check_count, 1)
}
