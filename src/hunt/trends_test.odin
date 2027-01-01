package hunt

import "core:mem"
import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import jnet "jatelo:net"
import "../model"

@(private="file")
trends_test_dns :: proc(user: rawptr, host: string, allocator: mem.Allocator) -> ([]net.Address, bool) {
	_ = user
	if host == "rebind.example.com" {
		out := make([]net.Address, 1, allocator)
		out[0] = net.IP4_Address{10, 0, 0, 1}
		return out, true
	}
	if host == "127.0.0.1" || host == "169.254.169.254" || host == "10.0.0.1" {
		return nil, false
	}
	out := make([]net.Address, 1, allocator)
	out[0] = net.IP4_Address{93, 184, 216, 34}
	return out, true
}

@(test)
test_compute_market_trends_even_odd_median_and_coverage :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	roles := [5]model.Role{
		{id = 1, company = "A", title = "Director", pay_max_k = 300, fit_score = 92, fit_tier = .Solid_Fit, stage = .Up_Next, age_days = 2, source = "Ashby", full_jd_requirements = "Go, Kubernetes, Terraform"},
		{id = 2, company = "B", title = "VP Eng", pay_max_k = 340, fit_score = 88, fit_tier = .Solid_Fit, stage = .Applied, age_days = 6, source = "Ashby", is_stale = true, full_jd_requirements = "Go, Kubernetes, Kafka"},
		{id = 3, company = "C", title = "Head Platform", pay_max_k = 260, fit_score = 76, fit_tier = .Stretch, stage = .Interviewing, age_days = 18, source = "Greenhouse", full_jd_requirements = "Terraform, Kafka"},
		{id = 4, company = "D", title = "Staff Eng", pay_max_k = 0, fit_score = 84, fit_tier = .Solid_Fit, stage = .Offer, age_days = 3, source = "Lever", full_jd_requirements = "Go, PostgreSQL"},
		{id = 5, company = "Archived", title = "Old Role", pay_max_k = 999, fit_score = 99, fit_tier = .Solid_Fit, stage = .Offer, age_days = 1, source = "Ashby", is_archived = true},
	}

	resume := "Led platform teams using Go, Kubernetes, and PostgreSQL."
	mt := compute_market_trends(roles[:], resume, context.allocator)
	defer destroy_market_trends(&mt)

	testing.expect_value(t, mt.total_roles, 4)
	testing.expect_value(t, mt.stale_count, 1)
	testing.expect_value(t, mt.comp_listed_count, 3)
	testing.expect_value(t, mt.comp_unlisted_count, 1)
	testing.expect_value(t, mt.comp_min_k, 260)
	testing.expect_value(t, mt.comp_median_k, 300)
	testing.expect_value(t, mt.comp_max_k, 340)
	testing.expect_value(t, mt.solid_fit_count, 3)
	testing.expect_value(t, mt.stretch_count, 1)
	testing.expect_value(t, mt.avg_fit_score, 85)
	testing.expect_value(t, mt.stage_up_next, 1)
	testing.expect_value(t, mt.stage_applied, 1)
	testing.expect_value(t, mt.stage_interviewing, 1)
	testing.expect_value(t, mt.stage_offer, 1)
	testing.expect_value(t, mt.age_fresh_3d, 2)
	testing.expect_value(t, mt.age_aging_4_14d, 1)
	testing.expect_value(t, mt.age_stale_15d_plus, 1)

	testing.expect(t, len(mt.top_channels) >= 2)
	testing.expect_value(t, mt.top_channels[0].source, "Ashby")
	testing.expect_value(t, mt.top_channels[0].count, 2)

	found_go := false
	found_tf := false
	for sk in mt.top_skills {
		if sk.skill == "Go" {
			found_go = true
			testing.expect_value(t, sk.count, 3)
			testing.expect(t, sk.covered_in_resume)
		}
		if sk.skill == "Terraform" {
			found_tf = true
			testing.expect_value(t, sk.count, 2)
			testing.expect(t, !sk.covered_in_resume)
		}
	}
	testing.expect(t, found_go)
	testing.expect(t, found_tf)

	even_roles := [2]model.Role{
		{id = 10, pay_max_k = 280},
		{id = 11, pay_max_k = 320},
	}
	mt_even := compute_market_trends(even_roles[:], "", context.allocator)
	defer destroy_market_trends(&mt_even)
	testing.expect_value(t, mt_even.comp_median_k, 300)
}

@(test)
test_check_single_link_stale_matrix_and_ssrf_blocks :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)

	jnet.mock_on(&mt, .Head, "https://jobs.example.com/gone-404", 404, "")
	jnet.mock_on(&mt, .Head, "https://jobs.example.com/gone-410", 410, "")

	jnet.mock_on(&mt, .Head, "https://jobs.example.com/closed-copy", 405, "")
	jnet.mock_on(&mt, .Get, "https://jobs.example.com/closed-copy", 200, `<html><head><title>Careers</title></head><body><h1>Software Role</h1><p>This role is no longer accepting applications.</p></body></html>`)

	jnet.mock_on(&mt, .Head, "https://jobs.example.com/active-spa", 200, "")
	jnet.mock_on(
		&mt,
		.Get,
		"https://jobs.example.com/active-spa",
		200,
		`<html><head><title>Director of Engineering</title><script>window.__i18n={err:"404 not found",nf:"page not found"};</script></head><body><h1>Director of Engineering</h1><p>We are actively hiring a Director of Engineering to lead distributed cloud systems across Go, Kubernetes, and PostgreSQL.</p></body></html>`,
	)

	jnet.mock_on(&mt, .Head, "https://jobs.example.com/bot-wall-403", 403, "")
	jnet.mock_on(&mt, .Head, "https://jobs.example.com/rate-limit-429", 429, "")
	jnet.mock_on(&mt, .Head, "https://jobs.example.com/server-err-503", 503, "")

	redir_hdrs := [1]jnet.Header{{name = "Location", value = "https://10.0.0.1/internal"}}
	jnet.mock_on(&mt, .Head, "https://jobs.example.com/ssrf-redir", 302, "", redir_hdrs[:])

	opts := Fetch_Options{
		transport    = jnet.mock_transport_as_transport(&mt),
		dns_resolver = trends_test_dns,
	}

	r404 := check_single_link_stale(1, "https://jobs.example.com/gone-404", opts, context.allocator)
	defer if len(r404.reason) > 0 { delete(r404.reason) }
	testing.expect(t, r404.checked && r404.is_stale)

	r410 := check_single_link_stale(2, "https://jobs.example.com/gone-410", opts, context.allocator)
	defer if len(r410.reason) > 0 { delete(r410.reason) }
	testing.expect(t, r410.checked && r410.is_stale)

	rclosed := check_single_link_stale(3, "https://jobs.example.com/closed-copy", opts, context.allocator)
	defer if len(rclosed.reason) > 0 { delete(rclosed.reason) }
	testing.expect(t, rclosed.checked && rclosed.is_stale)

	rspa := check_single_link_stale(4, "https://jobs.example.com/active-spa", opts, context.allocator)
	defer if len(rspa.reason) > 0 { delete(rspa.reason) }
	testing.expect(t, rspa.checked && !rspa.is_stale)

	r403 := check_single_link_stale(5, "https://jobs.example.com/bot-wall-403", opts, context.allocator)
	testing.expect(t, !r403.checked && !r403.is_stale)

	r429 := check_single_link_stale(6, "https://jobs.example.com/rate-limit-429", opts, context.allocator)
	testing.expect(t, !r429.checked && !r429.is_stale)

	r503 := check_single_link_stale(7, "https://jobs.example.com/server-err-503", opts, context.allocator)
	testing.expect(t, !r503.checked && !r503.is_stale)

	rpriv1 := check_single_link_stale(8, "http://127.0.0.1/job", opts, context.allocator)
	testing.expect(t, !rpriv1.checked && !rpriv1.is_stale)

	rpriv2 := check_single_link_stale(9, "https://169.254.169.254/", opts, context.allocator)
	testing.expect(t, !rpriv2.checked && !rpriv2.is_stale)

	rrebind := check_single_link_stale(10, "https://rebind.example.com/job", opts, context.allocator)
	testing.expect(t, !rrebind.checked && !rrebind.is_stale)

	rredir := check_single_link_stale(11, "https://jobs.example.com/ssrf-redir", opts, context.allocator)
	testing.expect(t, !rredir.checked && !rredir.is_stale)

	for cap in mt.captured {
		testing.expect(t, !strings.contains(cap.url, "10.0.0.1"))
		testing.expect(t, !strings.contains(cap.url, "127.0.0.1"))
		testing.expect(t, !strings.contains(cap.url, "169.254.169.254"))
		testing.expect(t, !strings.contains(cap.url, "rebind.example.com"))
	}

	batch_roles := [2]model.Role{
		{id = 1, apply_url = "https://jobs.example.com/gone-404"},
		{id = 4, apply_url = "https://jobs.example.com/active-spa"},
	}
	prog := 0
	updates := audit_stale_links(batch_roles[:], opts, &prog, context.allocator)
	defer {
		for u in updates {
			if len(u.stale_reason) > 0 { delete(u.stale_reason) }
		}
		delete(updates)
	}
	testing.expect_value(t, sync.atomic_load(&prog), 2)
	testing.expect_value(t, len(updates), 2)
	testing.expect(t, updates[0].is_stale)
	testing.expect(t, !updates[1].is_stale)
}

@(test)
test_ats_aware_stale_audit_cache_large_board_workable_fallback_and_captcha :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)

	jnet.mock_on(&mt, .Get, "https://boards-api.greenhouse.io/v1/boards/acme/jobs/101", 200, `{"id":101,"title":"Live"}`)
	jnet.mock_on(&mt, .Get, "https://boards-api.greenhouse.io/v1/boards/acme/jobs/102", 404, `{"error":"gone"}`)
	jnet.mock_on(&mt, .Get, "https://api.lever.co/v0/postings/vela/lv-1?mode=json", 404, `{"ok":false}`)
	jnet.mock_on(&mt, .Get, "https://api.smartrecruiters.com/v1/companies/sr-co/postings/74399911", 200, `{"id":"74399911","active":false}`)
	jnet.mock_on(&mt, .Get, "https://rc-co.recruitee.com/api/offers/dir-eng", 200, `{"offer":{"slug":"dir-eng"}}`)

	big_pad := strings.repeat("x", 600 * 1024, context.temp_allocator)
	ashby_big := strings.concatenate([]string{
		`{"jobs":[{"title":"Live A","jobUrl":"https://jobs.ashbyhq.com/big-co/live-uuid","descriptionPlain":"`,
		big_pad,
		`"}]}`,
	}, context.temp_allocator)
	jnet.mock_on(&mt, .Get, "https://api.ashbyhq.com/posting-api/job-board/big-co", 200, ashby_big)

	jnet.mock_on(&mt, .Get, "https://pp-co.pinpointhq.com/postings.json", 200, `{"data":[{"id":"500","title":"Engineering Director","url":"https://pp-co.pinpointhq.com/postings/500"}]}`)

	jnet.mock_on(&mt, .Get, "https://apply.workable.com/api/v1/widget/accounts/wk-co", 200, `{"jobs":[]}`)
	jnet.mock_on(&mt, .Head, "https://apply.workable.com/wk-co/j/LIVE1234", 200, "")
	jnet.mock_on(&mt, .Get, "https://apply.workable.com/wk-co/j/LIVE1234", 200, `<html><body><h1>Director</h1><p>Hiring now for platform engineering team.</p></body></html>`)
	jnet.mock_on(&mt, .Head, "https://apply.workable.com/wk-co/j/GONE9999", 404, "")

	jnet.mock_on(&mt, .Head, "https://jobs.example.com/cf-200", 200, "")
	jnet.mock_on(&mt, .Get, "https://jobs.example.com/cf-200", 200, `<html><head><title>Just a moment...</title></head><body><div class="cf-challenge">Job not found verify you are human</div></body></html>`)

	jnet.mock_on(&mt, .Head, "https://jobs.example.com/jsonld-live", 200, "")
	jnet.mock_on(&mt, .Get, "https://jobs.example.com/jsonld-live", 200, `<html><head><script type="application/ld+json">{"@type":"JobPosting","title":"Live Role","description":"Active opening for systems leadership."}</script></head><body><p>Other similar position has been filled.</p></body></html>`)

	opts := Fetch_Options{
		transport    = jnet.mock_transport_as_transport(&mt),
		dns_resolver = trends_test_dns,
	}

	roles := [13]model.Role{
		{id = 1, apply_url = "https://boards.greenhouse.io/acme/jobs/101"},
		{id = 2, apply_url = "https://boards.greenhouse.io/acme/jobs/102"},
		{id = 3, apply_url = "https://jobs.lever.co/vela/lv-1"},
		{id = 4, apply_url = "https://jobs.smartrecruiters.com/sr-co/74399911-director"},
		{id = 5, apply_url = "https://rc-co.recruitee.com/o/dir-eng"},
		{id = 6, apply_url = "https://jobs.ashbyhq.com/big-co/live-uuid"},
		{id = 7, apply_url = "https://jobs.ashbyhq.com/big-co/missing-uuid"},
		{id = 8, apply_url = "https://pp-co.pinpointhq.com/postings/50"},
		{id = 9, apply_url = "https://apply.workable.com/wk-co/j/LIVE1234"},
		{id = 10, apply_url = "https://apply.workable.com/wk-co/j/GONE9999"},
		{id = 11, apply_url = "https://jobs.example.com/cf-200"},
		{id = 13, apply_url = "https://pp-co.pinpointhq.com/postings/500"},
		{id = 14, apply_url = "https://jobs.ashbyhq.com/big-co/live"},
	}

	manual_cnt := 0
	updates := audit_stale_links(roles[:], opts, nil, context.allocator, &manual_cnt)
	defer {
		for u in updates {
			if len(u.stale_reason) > 0 { delete(u.stale_reason) }
		}
		delete(updates)
	}

	testing.expect_value(t, manual_cnt, 1)
	testing.expect_value(t, len(updates), 12)

	ashby_fetches := 0
	for cap in mt.captured {
		if strings.contains(cap.url, "api.ashbyhq.com/posting-api/job-board/big-co") {
			ashby_fetches += 1
		}
	}
	testing.expect_value(t, ashby_fetches, 1)

	by_id := make(map[i64]bool, 16, context.temp_allocator)
	for u in updates {
		by_id[u.role_id] = u.is_stale
	}
	testing.expect_value(t, by_id[1], false)
	testing.expect_value(t, by_id[2], true)
	testing.expect_value(t, by_id[3], true)
	testing.expect_value(t, by_id[4], true)
	testing.expect_value(t, by_id[5], false)
	testing.expect_value(t, by_id[6], false)
	testing.expect_value(t, by_id[7], true)
	testing.expect_value(t, by_id[8], true)
	testing.expect_value(t, by_id[9], false)
	testing.expect_value(t, by_id[10], true)
	testing.expect_value(t, by_id[13], false)
	testing.expect_value(t, by_id[14], true)

	r_jsonld := check_single_link_stale(12, "https://jobs.example.com/jsonld-live", opts, context.allocator)
	defer if len(r_jsonld.reason) > 0 { delete(r_jsonld.reason) }
	testing.expect(t, r_jsonld.checked && !r_jsonld.is_stale)
}
