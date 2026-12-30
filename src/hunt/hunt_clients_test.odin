package hunt

import "core:mem"
import "core:net"
import "core:strings"
import "core:testing"
import jnet "jatelo:net"
import "../ai"
import "../model"

@(private="file")
Test_DNS_Entry :: struct {
	host:  string,
	addrs: []net.Address,
}

@(private="file")
Test_DNS :: struct {
	entries: []Test_DNS_Entry,
}

@(private="file")
test_dns_resolve :: proc(user: rawptr, host: string, allocator: mem.Allocator) -> ([]net.Address, bool) {
	m := cast(^Test_DNS)user
	if m == nil {
		return nil, false
	}
	lower := strings.to_lower(host, context.temp_allocator)
	for e in m.entries {
		if strings.to_lower(e.host, context.temp_allocator) == lower {
			out := make([]net.Address, len(e.addrs), allocator)
			copy(out, e.addrs)
			return out, true
		}
	}
	return nil, false
}

@(private="file")
free_sources :: proc(srcs: []model.Job_Source) {
	for i in 0 ..< len(srcs) {
		model.destroy_job_source(&srcs[i])
	}
	delete(srcs)
}

@(test)
test_safe_http_get_redirects_ssrf_and_size_caps :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	pub_ip := [1]net.Address{net.IP4_Address{93, 184, 216, 34}}
	entries := [?]Test_DNS_Entry{
		{host = "jobs.example.com", addrs = pub_ip[:]},
		{host = "boards.example.org", addrs = pub_ip[:]},
	}
	dns := Test_DNS{entries = entries[:]}

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)

	h_hop1 := [1]jnet.Header{{name = "Location", value = "/step2"}}
	h_hop2 := [1]jnet.Header{{name = "Location", value = "//boards.example.org/final?ok=1"}}
	jnet.mock_on(&mt, .Get, "https://jobs.example.com/start", 302, "", h_hop1[:])
	jnet.mock_on(&mt, .Get, "https://jobs.example.com/step2", 301, "", h_hop2[:])
	jnet.mock_on(&mt, .Get, "https://boards.example.org/final?ok=1", 200, "hello world")

	opts := Fetch_Options{
		transport         = jnet.mock_transport_as_transport(&mt),
		dns_resolver      = test_dns_resolve,
		dns_resolver_user = &dns,
		timeout_ms        = 5000,
		max_bytes         = 1024,
	}

	res := safe_http_get("https://jobs.example.com/start", opts)
	defer destroy_fetch_result(&res)
	testing.expect(t, res.ok)
	testing.expect_value(t, res.status_code, 200)
	testing.expect_value(t, res.body, "hello world")
	testing.expect_value(t, res.final_url, "https://boards.example.org/final?ok=1")

	h_ssrf := [1]jnet.Header{{name = "Location", value = "https://169.254.169.254/latest/meta-data"}}
	jnet.mock_on(&mt, .Get, "https://jobs.example.com/ssrf-hop", 302, "", h_ssrf[:])
	res_ssrf := safe_http_get("https://jobs.example.com/ssrf-hop", opts)
	defer destroy_fetch_result(&res_ssrf)
	testing.expect(t, !res_ssrf.ok)

	h_downgrade := [1]jnet.Header{{name = "Location", value = "http://boards.example.org/plain"}}
	jnet.mock_on(&mt, .Get, "https://jobs.example.com/downgrade", 302, "", h_downgrade[:])
	res_dg := safe_http_get("https://jobs.example.com/downgrade", opts)
	defer destroy_fetch_result(&res_dg)
	testing.expect(t, !res_dg.ok)

	h_loop1 := [1]jnet.Header{{name = "Location", value = "/l2"}}
	h_loop2 := [1]jnet.Header{{name = "Location", value = "/l3"}}
	h_loop3 := [1]jnet.Header{{name = "Location", value = "/l4"}}
	h_loop4 := [1]jnet.Header{{name = "Location", value = "/l5"}}
	jnet.mock_on(&mt, .Get, "https://jobs.example.com/l1", 302, "", h_loop1[:])
	jnet.mock_on(&mt, .Get, "https://jobs.example.com/l2", 302, "", h_loop2[:])
	jnet.mock_on(&mt, .Get, "https://jobs.example.com/l3", 302, "", h_loop3[:])
	jnet.mock_on(&mt, .Get, "https://jobs.example.com/l4", 302, "", h_loop4[:])
	jnet.mock_on(&mt, .Get, "https://jobs.example.com/l5", 200, "too far")
	res_loop := safe_http_get("https://jobs.example.com/l1", opts)
	defer destroy_fetch_result(&res_loop)
	testing.expect(t, !res_loop.ok)

	testing.expect(t, !validate_board_slug("."))
	testing.expect(t, !validate_board_slug(".hidden"))
	testing.expect(t, !validate_board_slug("trailing."))
	testing.expect_value(
		t,
		resolve_redirect_url("https://jobs.example.com/a/b", "/login?next=https://other.example.com/x", context.temp_allocator),
		"https://jobs.example.com/login?next=https://other.example.com/x",
	)
	testing.expect_value(t, sanitize_discovered_https_url("http://evil.example.com/job", context.temp_allocator), "")
	testing.expect_value(t, sanitize_discovered_https_url("javascript:alert(1)", context.temp_allocator), "")
	testing.expect_value(t, sanitize_discovered_https_url("https://169.254.169.254/latest", context.temp_allocator), "")

	big_body := strings.repeat("A", 2048, context.temp_allocator)
	jnet.mock_on(&mt, .Get, "https://jobs.example.com/big", 200, big_body)
	res_big := safe_http_get("https://jobs.example.com/big", opts)
	defer destroy_fetch_result(&res_big)
	testing.expect(t, !res_big.ok)
}

@(test)
test_ats_and_hn_clients_parse_fixtures :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	pub_ip := [1]net.Address{net.IP4_Address{93, 184, 216, 34}}
	entries := [?]Test_DNS_Entry{
		{host = "api.ashbyhq.com", addrs = pub_ip[:]},
		{host = "boards-api.greenhouse.io", addrs = pub_ip[:]},
		{host = "api.lever.co", addrs = pub_ip[:]},
		{host = "hn.algolia.com", addrs = pub_ip[:]},
	}
	dns := Test_DNS{entries = entries[:]}

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)

	ashby_json := `{
		"jobs": [
			{
				"title": "Director of Platform Engineering",
				"location": "Remote (US)",
				"isRemote": true,
				"jobUrl": "https://jobs.ashbyhq.com/acme-cloud/111?utm_source=feed",
				"descriptionHtml": "<p>Lead core distributed runtime.</p><h3>Responsibilities</h3><ul><li>Scale compute fleet</li></ul><h3>Requirements</h3><ul><li>10+ years systems</li></ul>",
				"compensation": {"compensationTierSummary": "$280K - $330K"}
			}
		]
	}`
	jnet.mock_on(&mt, .Get, "https://api.ashbyhq.com/posting-api/job-board/acme-cloud?includeCompensation=true", 200, ashby_json)

	gh_json := `{
		"jobs": [
			{
				"title": "Principal Infrastructure Architect",
				"absolute_url": "https://boards.greenhouse.io/harbor-labs/jobs/42?gh_src=abc&gh_jid=42",
				"location": {"name": "Remote - North America"},
				"content": "&lt;p&gt;Own multi-region storage. Salary $260,000 - $310,000.&lt;/p&gt;"
			}
		]
	}`
	jnet.mock_on(&mt, .Get, "https://boards-api.greenhouse.io/v1/boards/harbor-labs/jobs?content=true", 200, gh_json)

	lever_json := `[
		{
			"text": "Staff Security Engineer",
			"hostedUrl": "https://jobs.lever.co/pine-sec/9988",
			"categories": {"location": "Hybrid - New York", "commitment": "Full-time"},
			"workplaceType": "hybrid",
			"descriptionPlain": "Own cloud isolation and zero trust architecture. Compensation $240k - $275k."
		}
	]`
	jnet.mock_on(&mt, .Get, "https://api.lever.co/v0/postings/pine-sec?mode=json", 200, lever_json)

	hn_json := `{
		"hits": [
			{
				"objectID": "9001",
				"author": "founder_demo",
				"comment_text": "Cedar Systems | Engineering Director | REMOTE (US) | $270k-$310k | Apply at https:&#x2F;&#x2F;jobs.ashbyhq.com&#x2F;cedar-systems&#x2F;role-7 or email hiring@example.com"
			}
		]
	}`
	jnet.mock_on(&mt, .Get, "https://hn.algolia.com/api/v1/search_by_date?query=remote%20director%20%26%20platform&tags=(comment,story)&hitsPerPage=30", 200, hn_json)

	opts := Fetch_Options{
		transport         = jnet.mock_transport_as_transport(&mt),
		dns_resolver      = test_dns_resolve,
		dns_resolver_user = &dns,
	}

	ashby_roles, a_err, a_ok := fetch_ashby_board("acme-cloud", "Acme Cloud", opts)
	defer destroy_discovered_roles(ashby_roles)
	testing.expectf(t, a_ok, "ashby error: %s", a_err)
	testing.expect_value(t, len(ashby_roles), 1)
	testing.expect_value(t, ashby_roles[0].company, "Acme Cloud")
	testing.expect_value(t, ashby_roles[0].work_mode, model.Work_Mode.Remote)
	testing.expect_value(t, ashby_roles[0].pay_max_k, 330)
	testing.expect_value(t, ashby_roles[0].apply_url, "https://jobs.ashbyhq.com/acme-cloud/111")

	gh_roles, g_err, g_ok := fetch_greenhouse_board("harbor-labs", "Harbor Labs", opts)
	defer destroy_discovered_roles(gh_roles)
	testing.expectf(t, g_ok, "gh error: %s", g_err)
	testing.expect_value(t, len(gh_roles), 1)
	testing.expect_value(t, gh_roles[0].pay_max_k, 310)
	testing.expect(t, strings.contains(gh_roles[0].apply_url, "gh_jid=42"))
	testing.expect(t, !strings.contains(gh_roles[0].apply_url, "gh_src"))

	lv_roles, l_err, l_ok := fetch_lever_board("pine-sec", "Pine Sec", opts)
	defer destroy_discovered_roles(lv_roles)
	testing.expectf(t, l_ok, "lever error: %s", l_err)
	testing.expect_value(t, len(lv_roles), 1)
	testing.expect_value(t, lv_roles[0].work_mode, model.Work_Mode.Hybrid)
	testing.expect_value(t, lv_roles[0].pay_max_k, 275)

	lv_bad, lv_bad_ok := parse_lever_json(`[{"text":"Bad URL Role","hostedUrl":"http://evil.example.com/job"}]`, "Evil", context.temp_allocator)
	testing.expect(t, lv_bad_ok && len(lv_bad) == 1)
	testing.expect_value(t, lv_bad[0].apply_url, "")

	hn_roles, hn_srcs, h_err, h_ok := fetch_hn_algolia("remote director & platform", opts)
	defer destroy_discovered_roles(hn_roles)
	defer free_sources(hn_srcs)
	testing.expectf(t, h_ok, "hn error: %s", h_err)
	testing.expect_value(t, len(hn_roles), 1)
	testing.expect_value(t, hn_roles[0].company, "Cedar Systems")
	testing.expect_value(t, hn_roles[0].pay_max_k, 310)
	testing.expect(t, len(hn_srcs) >= 1)
	testing.expect_value(t, hn_srcs[0].kind, model.Job_Source_Kind.Ashby)
	testing.expect_value(t, hn_srcs[0].slug_or_url, "cedar-systems")
	testing.expect(t, hn_srcs[0].auto_discovered)
}

@(test)
test_html_jd_extraction_and_source_discovery :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	html := `<!doctype html>
<html>
<head><title>Director of Runtime | Meadow Cloud</title><style>.hidden{display:none}</style><script>alert("xss")</script></head>
<body>
<nav>Home Pricing Login</nav>
<main>
<h1>Director of Runtime</h1>
<p>Build reliable distributed clusters. Latency < 32ms ($275,000 &ndash; $315,000 Remote US).</p>
<h2>Responsibilities</h2>
<ul><li>Lead platform reliability &amp; scheduling</li><li>Partner with product leadership</li></ul>
<h2>Requirements</h2>
<ul><li>8+ years building cloud systems</li><li>Clear written communication</li></ul>
<h2>Benefits &amp; Compensation</h2>
<p>Full health coverage, 401k match, and equity.</p>
<p>See all openings at https://jobs.ashbyhq.com/meadow-cloud, https://boards.greenhouse.io/embed/job_board, https://boards.greenhouse.io/willow-ops/jobs/10), and <a href="/careers">Careers</a>.</p>
</main>
<footer>Copyright Meadow Cloud</footer>
<script>unclosed_trailing_script()`

	jd := extract_readable_jd(html, "https://meadow.example.com/jobs/runtime")
	defer destroy_extracted_jd(&jd)

	testing.expect_value(t, jd.title, "Director of Runtime")
	testing.expect_value(t, jd.work_mode, model.Work_Mode.Remote)
	testing.expect_value(t, jd.pay_max_k, 315)
	testing.expect(t, !strings.contains(jd.plain_text, "alert"))
	testing.expect(t, !strings.contains(jd.plain_text, "display:none"))
	testing.expect(t, !strings.contains(jd.plain_text, "Home Pricing Login"))
	testing.expect(t, !strings.contains(jd.plain_text, "Copyright Meadow Cloud"))
	testing.expect(t, strings.contains(jd.plain_text, "Latency < 32ms"))
	testing.expect(t, strings.contains(jd.responsibilities, "Lead platform reliability & scheduling"))
	testing.expect(t, strings.contains(jd.requirements, "8+ years building cloud systems"))
	testing.expect(t, strings.contains(jd.benefits, "401k match"))

	srcs := discover_sources_from_html(html, "https://meadow.example.com/blog/hiring")
	defer free_sources(srcs)

	found_ashby := false
	found_gh := false
	found_careers := false
	found_embed := false
	for s in srcs {
		testing.expect(t, s.auto_discovered)
		if s.kind == .Ashby && s.slug_or_url == "meadow-cloud" { found_ashby = true }
		if s.kind == .Greenhouse && s.slug_or_url == "willow-ops" { found_gh = true }
		if s.kind == .Greenhouse && s.slug_or_url == "embed" { found_embed = true }
		if s.kind == .Careers_URL && s.slug_or_url == "https://meadow.example.com/careers" { found_careers = true }
	}
	testing.expect(t, found_ashby)
	testing.expect(t, found_gh)
	testing.expect(t, found_careers)
	testing.expect(t, !found_embed)
}

@(test)
test_extract_role_from_ats_and_careers_urls_and_ssrf_block :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	gh_ref := parse_ats_posting_url("https://boards.greenhouse.io/northstar-cloud/jobs/445566?utm_source=x")
	testing.expect(t, gh_ref.matched)
	testing.expect_value(t, gh_ref.kind, model.Job_Source_Kind.Greenhouse)
	testing.expect_value(t, gh_ref.slug, "northstar-cloud")
	testing.expect_value(t, gh_ref.posting_id, "445566")

	lv_ref := parse_ats_posting_url("https://jobs.lever.co/vela-sys/99ab-12cd")
	testing.expect(t, lv_ref.matched)
	testing.expect_value(t, lv_ref.kind, model.Job_Source_Kind.Lever)
	testing.expect_value(t, lv_ref.slug, "vela-sys")
	testing.expect_value(t, lv_ref.posting_id, "99ab-12cd")

	ash_ref := parse_ats_posting_url("https://jobs.ashbyhq.com/meadow-cloud/job-uuid-42/application")
	testing.expect(t, ash_ref.matched)
	testing.expect_value(t, ash_ref.kind, model.Job_Source_Kind.Ashby)
	testing.expect_value(t, ash_ref.slug, "meadow-cloud")
	testing.expect_value(t, ash_ref.posting_id, "job-uuid-42")

	bad_ref := parse_ats_posting_url("https://boards.greenhouse.io/../bad/jobs/123")
	testing.expect(t, !bad_ref.matched)

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)

	jnet.mock_on(
		&mt,
		.Get,
		"https://boards-api.greenhouse.io/v1/boards/northstar-cloud/jobs/445566?content=true",
		200,
		`{"title":"Director of Platform","absolute_url":"https://boards.greenhouse.io/northstar-cloud/jobs/445566","location":{"name":"Remote (US)"},"content":"<p>Lead platform engineering ($300,000 - $340,000).</p>"}`,
	)
	jnet.mock_on(
		&mt,
		.Get,
		"https://careers.example.com/roles/vp-eng",
		200,
		`<html><head><title>VP Engineering | Example Co</title></head><body><h1>VP Engineering</h1><p>Remote US leadership role ($320k - $360k).</p></body></html>`,
	)

	pub := [1]net.Address{net.IP4_Address{93, 184, 216, 34}}
	entries := [2]Test_DNS_Entry{
		{host = "boards-api.greenhouse.io", addrs = pub[:]},
		{host = "careers.example.com", addrs = pub[:]},
	}
	dns := Test_DNS{entries = entries[:]}

	opts := Fetch_Options{
		transport         = jnet.mock_transport_as_transport(&mt),
		dns_resolver      = test_dns_resolve,
		dns_resolver_user = &dns,
	}

	r_gh, s_gh, e_gh, ok_gh := fetch_and_extract_role_from_url("https://boards.greenhouse.io/northstar-cloud/jobs/445566", opts)
	defer destroy_discovered_role(&r_gh)
	defer free_sources(s_gh)
	defer if len(e_gh) > 0 { delete(e_gh) }
	testing.expectf(t, ok_gh, "gh url extract failed: %s", e_gh)
	testing.expect_value(t, r_gh.title, "Director of Platform")
	testing.expect_value(t, r_gh.pay_max_k, 340)

	r_web, s_web, e_web, ok_web := fetch_and_extract_role_from_url("https://careers.example.com/roles/vp-eng", opts)
	defer destroy_discovered_role(&r_web)
	defer free_sources(s_web)
	defer if len(e_web) > 0 { delete(e_web) }
	testing.expectf(t, ok_web, "careers url extract failed: %s", e_web)
	testing.expect_value(t, r_web.title, "VP Engineering")
	testing.expect_value(t, r_web.company, "Example Co")

	_, _, e_ssrf, ok_ssrf := fetch_and_extract_role_from_url("http://127.0.0.1:8080/internal", opts)
	defer if len(e_ssrf) > 0 { delete(e_ssrf) }
	testing.expect(t, !ok_ssrf)
}
