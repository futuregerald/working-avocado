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
		"https://boards-api.greenhouse.io/v1/boards/northstar-cloud/jobs/445566?content=true&pay_transparency=true",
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

@(test)
test_subdomain_slug_sanitization_and_7ats_clients :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	testing.expect(t, validate_subdomain_slug("northstar-hq"))
	testing.expect(t, validate_subdomain_slug("a1"))
	testing.expect(t, !validate_subdomain_slug(""))
	testing.expect(t, !validate_subdomain_slug("-leading"))
	testing.expect(t, !validate_subdomain_slug("trailing-"))
	testing.expect(t, !validate_subdomain_slug("a.b"))
	testing.expect(t, !validate_subdomain_slug("a_b"))
	testing.expect(t, !validate_subdomain_slug("../x"))
	testing.expect(t, !validate_subdomain_slug(strings.repeat("a", 64, context.temp_allocator)))

	dirty := "\x1b[31mDirector\x1b[0m \u202eSpoof\u202c\x07\tRole"
	clean := sanitize_untrusted_text(dirty, 120, false, context.temp_allocator)
	testing.expect_value(t, clean, "Director Spoof Role")

	pub_ip := [1]net.Address{net.IP4_Address{93, 184, 216, 34}}
	entries := [?]Test_DNS_Entry{
		{host = "api.smartrecruiters.com", addrs = pub_ip[:]},
		{host = "apply.workable.com", addrs = pub_ip[:]},
		{host = "harbor-co.recruitee.com", addrs = pub_ip[:]},
		{host = "meadow-hq.pinpointhq.com", addrs = pub_ip[:]},
		{host = "boards-api.greenhouse.io", addrs = pub_ip[:]},
		{host = "api.lever.co", addrs = pub_ip[:]},
		{host = "api.ashbyhq.com", addrs = pub_ip[:]},
	}
	dns := Test_DNS{entries = entries[:]}

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)

	sr_page1_sb: strings.Builder
	strings.builder_init_len_cap(&sr_page1_sb, 0, 8192, context.temp_allocator)
	strings.write_string(&sr_page1_sb, `{"totalFound":101,"content":[`)
	for i in 0 ..< 100 {
		if i > 0 { strings.write_byte(&sr_page1_sb, ',') }
		strings.write_string(&sr_page1_sb, `{"id":"74399900`)
		strings.write_int(&sr_page1_sb, i)
		strings.write_string(&sr_page1_sb, `","name":"Eng Role","company":{"name":"Northstar"},"location":{"city":"Remote","remote":true}}`)
	}
	strings.write_string(&sr_page1_sb, `]}`)
	jnet.mock_on(&mt, .Get, "https://api.smartrecruiters.com/v1/companies/northstar/postings?limit=100&offset=0", 200, strings.to_string(sr_page1_sb))
	jnet.mock_on(&mt, .Get, "https://api.smartrecruiters.com/v1/companies/northstar/postings?limit=100&offset=100", 200, `{"totalFound":101,"content":[{"id":"743999999","name":"VP Engineering","company":{"name":"Northstar"},"location":{"city":"Austin","region":"TX","remote":true}}]}`)

	jnet.mock_on(&mt, .Get, "https://apply.workable.com/api/v1/widget/accounts/cedar-co", 200, `{"jobs":[{"title":"Director of Platform","shortcode":"AB12CD34","url":"https://apply.workable.com/cedar-co/j/AB12CD34/","city":"Boston","state":"MA","telecommuting":true}]}`)
	jnet.mock_on(&mt, .Get, "https://harbor-co.recruitee.com/api/offers/", 200, `{"offers":[{"title":"Head of Systems","slug":"head-of-systems","location":"Remote US","remote":true,"careers_url":"https://harbor-co.recruitee.com/o/head-of-systems","description":"<p>Lead platform engineering ($270,000 - $320,000).</p>"}]}`)
	jnet.mock_on(&mt, .Get, "https://meadow-hq.pinpointhq.com/postings.json", 200, `{"data":[{"id":"881","title":"Principal Platform Eng","url":"https://meadow-hq.pinpointhq.com/postings/881","location":{"name":"Remote (US)"},"workplace_type":"remote","description":"<p>Distributed systems.</p>","compensation_minimum":265000.5,"compensation_maximum":315000.0,"compensation_currency":"USD","compensation_frequency":"yearly"}]}`)

	opts := Fetch_Options{
		transport         = jnet.mock_transport_as_transport(&mt),
		dns_resolver      = test_dns_resolve,
		dns_resolver_user = &dns,
	}

	sr_roles, sr_err, sr_ok := fetch_smartrecruiters_board("northstar", "Northstar", opts)
	defer destroy_discovered_roles(sr_roles)
	defer if len(sr_err) > 0 { delete(sr_err) }
	testing.expectf(t, sr_ok, "smartrecruiters err: %s", sr_err)
	testing.expect_value(t, len(sr_roles), 101)
	testing.expect_value(t, sr_roles[100].title, "VP Engineering")
	testing.expect_value(t, sr_roles[100].apply_url, "https://jobs.smartrecruiters.com/northstar/743999999")

	wk_roles, wk_err, wk_ok := fetch_workable_board("cedar-co", "Cedar Co", opts)
	defer destroy_discovered_roles(wk_roles)
	defer if len(wk_err) > 0 { delete(wk_err) }
	testing.expectf(t, wk_ok, "workable err: %s", wk_err)
	testing.expect_value(t, len(wk_roles), 1)
	testing.expect_value(t, wk_roles[0].work_mode, model.Work_Mode.Remote)
	testing.expect_value(t, wk_roles[0].apply_url, "https://apply.workable.com/cedar-co/j/AB12CD34")

	rc_roles, rc_err, rc_ok := fetch_recruitee_board("harbor-co", "Harbor Co", opts)
	defer destroy_discovered_roles(rc_roles)
	defer if len(rc_err) > 0 { delete(rc_err) }
	testing.expectf(t, rc_ok, "recruitee err: %s", rc_err)
	testing.expect_value(t, len(rc_roles), 1)
	testing.expect_value(t, rc_roles[0].pay_max_k, 320)

	pp_roles, pp_err, pp_ok := fetch_pinpoint_board("meadow-hq", "Meadow HQ", opts)
	defer destroy_discovered_roles(pp_roles)
	defer if len(pp_err) > 0 { delete(pp_err) }
	testing.expectf(t, pp_ok, "pinpoint err: %s", pp_err)
	testing.expect_value(t, len(pp_roles), 1)
	testing.expect_value(t, pp_roles[0].pay_max_k, 315)
	testing.expect_value(t, pp_roles[0].comp_display, "$265k - $315k")

	_, bad_rc_err, bad_rc_ok := fetch_recruitee_board("evil.host", "Evil", opts)
	defer if len(bad_rc_err) > 0 { delete(bad_rc_err) }
	testing.expect(t, !bad_rc_ok)

	_, bad_pp_err, bad_pp_ok := fetch_pinpoint_board("bad_slug", "Bad", opts)
	defer if len(bad_pp_err) > 0 { delete(bad_pp_err) }
	testing.expect(t, !bad_pp_ok)

	ashby_comp_roles, ac_ok := parse_ashby_json(`{"jobs":[{"title":"Director Core","jobUrl":"https://jobs.ashbyhq.com/x/1","isRemote":true,"compensation":{"summaryComponents":[{"compensationType":"Salary","currencyCode":"USD","minValue":275000.0,"maxValue":325000.5}]}}]}`, "X Co", context.temp_allocator)
	testing.expect(t, ac_ok && len(ashby_comp_roles) == 1)
	testing.expect_value(t, ashby_comp_roles[0].pay_max_k, 325)

	lever_comp_roles, lc_ok := parse_lever_json(`[{"text":"Director Core","hostedUrl":"https://jobs.lever.co/x/1","salaryRange":{"currency":"USD","min":250000,"max":300000.5,"interval":"per-year-salary"},"lists":[{"text":"Requirements","content":"<li>10+ years Go</li>"}]}]`, "X Co", context.temp_allocator)
	testing.expect(t, lc_ok && len(lever_comp_roles) == 1)
	testing.expect_value(t, lever_comp_roles[0].pay_max_k, 300)
	testing.expect(t, strings.contains(lever_comp_roles[0].full_jd_requirements, "10+ years Go"))
}

@(test)
test_parse_ats_urls_all_7_and_single_posting_closed_and_fallback :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	gh_eu := parse_ats_posting_url("https://job-boards.eu.greenhouse.io/euro-co/jobs/99123?utm_source=x")
	testing.expect(t, gh_eu.matched)
	testing.expect_value(t, gh_eu.kind, model.Job_Source_Kind.Greenhouse)
	testing.expect_value(t, gh_eu.slug, "euro-co")
	testing.expect_value(t, gh_eu.posting_id, "99123")

	gh_jid := parse_ats_posting_url("https://boards.greenhouse.io/acme-cloud?gh_jid=554433&utm_source=li")
	testing.expect(t, gh_jid.matched)
	testing.expect_value(t, gh_jid.kind, model.Job_Source_Kind.Greenhouse)
	testing.expect_value(t, gh_jid.slug, "acme-cloud")
	testing.expect_value(t, gh_jid.posting_id, "554433")

	sr_ref := parse_ats_posting_url("https://jobs.smartrecruiters.com/northstar/743999123456-director-of-engineering")
	testing.expect(t, sr_ref.matched)
	testing.expect_value(t, sr_ref.kind, model.Job_Source_Kind.SmartRecruiters)
	testing.expect_value(t, sr_ref.slug, "northstar")
	testing.expect_value(t, sr_ref.posting_id, "743999123456")

	wk_ref := parse_ats_posting_url("https://apply.workable.com/cedar-co/j/AB12CD34/")
	testing.expect(t, wk_ref.matched)
	testing.expect_value(t, wk_ref.kind, model.Job_Source_Kind.Workable)
	testing.expect_value(t, wk_ref.slug, "cedar-co")
	testing.expect_value(t, wk_ref.posting_id, "AB12CD34")

	wk_bad := parse_ats_posting_url("https://apply.workable.com/j/AB12CD34/")
	testing.expect(t, !wk_bad.matched)

	rc_ref := parse_ats_posting_url("https://harbor-co.recruitee.com/o/head-of-systems")
	testing.expect(t, rc_ref.matched)
	testing.expect_value(t, rc_ref.kind, model.Job_Source_Kind.Recruitee)
	testing.expect_value(t, rc_ref.slug, "harbor-co")
	testing.expect_value(t, rc_ref.posting_id, "head-of-systems")

	pp_ref := parse_ats_posting_url("https://meadow-hq.pinpointhq.com/en/postings/881")
	testing.expect(t, pp_ref.matched)
	testing.expect_value(t, pp_ref.kind, model.Job_Source_Kind.Pinpoint)
	testing.expect_value(t, pp_ref.slug, "meadow-hq")
	testing.expect_value(t, pp_ref.posting_id, "881")

	bad_sub := parse_ats_posting_url("https://a.b.recruitee.com/o/test")
	testing.expect(t, !bad_sub.matched)

	pub := [1]net.Address{net.IP4_Address{93, 184, 216, 34}}
	entries := [?]Test_DNS_Entry{
		{host = "boards-api.greenhouse.io", addrs = pub[:]},
		{host = "api.smartrecruiters.com", addrs = pub[:]},
		{host = "apply.workable.com", addrs = pub[:]},
		{host = "api.ashbyhq.com", addrs = pub[:]},
		{host = "meadow-hq.pinpointhq.com", addrs = pub[:]},
	}
	dns := Test_DNS{entries = entries[:]}

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)

	jnet.mock_on(
		&mt,
		.Get,
		"https://boards-api.greenhouse.io/v1/boards/acme-cloud/jobs/554433?content=true&pay_transparency=true",
		200,
		`{"title":"Director Core","absolute_url":"https://boards.greenhouse.io/acme-cloud/jobs/554433","location":{"name":"Remote"},"content":"<p>Platform role.</p>","pay_input_ranges":[{"currency_type":"USD","min_cents":27500000.0,"max_cents":32500000.0}]}`,
	)
	jnet.mock_on(
		&mt,
		.Get,
		"https://boards-api.greenhouse.io/v1/boards/acme-cloud/jobs/999999?content=true&pay_transparency=true",
		404,
		`{"error":"not found"}`,
	)
	jnet.mock_on(
		&mt,
		.Get,
		"https://api.smartrecruiters.com/v1/companies/northstar/postings/743999123456",
		200,
		`{"id":"743999123456","name":"Closed Role","active":false}`,
	)
	jnet.mock_on(
		&mt,
		.Get,
		"https://apply.workable.com/api/v1/widget/accounts/cedar-co?details=true",
		200,
		`{"jobs":[]}`,
	)
	jnet.mock_on(
		&mt,
		.Get,
		"https://apply.workable.com/cedar-co/j/AB12CD34",
		200,
		`<html><head><script type="application/ld+json">{"@type":"JobPosting","title":"Staff Runtime Eng","hiringOrganization":{"name":"Cedar Co"},"jobLocationType":"TELECOMMUTE","description":"<p>Build reliable runtime systems.</p>","baseSalary":{"currency":"USD","value":{"minValue":250000,"maxValue":295000}}}</script></head><body><h1>Staff Runtime Eng</h1></body></html>`,
	)
	jnet.mock_on(
		&mt,
		.Get,
		"https://api.ashbyhq.com/posting-api/job-board/acme-cloud?includeCompensation=true",
		200,
		`{"jobs":[{"title":"Other Role","jobUrl":"https://jobs.ashbyhq.com/acme-cloud/other-1"}]}`,
	)

	opts := Fetch_Options{
		transport         = jnet.mock_transport_as_transport(&mt),
		dns_resolver      = test_dns_resolve,
		dns_resolver_user = &dns,
	}

	r_gh, _, err_gh, ok_gh := fetch_and_extract_role_from_url("https://boards.greenhouse.io/acme-cloud?gh_jid=554433", opts)
	defer destroy_discovered_role(&r_gh)
	defer if len(err_gh) > 0 { delete(err_gh) }
	testing.expectf(t, ok_gh, "gh pay transparency failed: %s", err_gh)
	testing.expect_value(t, r_gh.pay_max_k, 325)
	testing.expect_value(t, r_gh.comp_display, "$275k - $325k")

	r_gh404, _, err_gh404, ok_gh404 := fetch_and_extract_role_from_url("https://boards.greenhouse.io/acme-cloud/jobs/999999", opts)
	defer destroy_discovered_role(&r_gh404)
	defer if len(err_gh404) > 0 { delete(err_gh404) }
	testing.expect(t, !ok_gh404 && r_gh404.is_closed)

	r_sr_inact, _, err_sr, ok_sr := fetch_and_extract_role_from_url("https://jobs.smartrecruiters.com/northstar/743999123456-director", opts)
	defer destroy_discovered_role(&r_sr_inact)
	defer if len(err_sr) > 0 { delete(err_sr) }
	testing.expect(t, !ok_sr && r_sr_inact.is_closed)

	r_ash_miss, _, err_ash, ok_ash := fetch_and_extract_role_from_url("https://jobs.ashbyhq.com/acme-cloud/missing-uuid", opts)
	defer destroy_discovered_role(&r_ash_miss)
	defer if len(err_ash) > 0 { delete(err_ash) }
	testing.expect(t, !ok_ash && r_ash_miss.is_closed)

	r_wk_fb, _, err_wk, ok_wk := fetch_and_extract_role_from_url("https://apply.workable.com/cedar-co/j/AB12CD34", opts)
	defer destroy_discovered_role(&r_wk_fb)
	defer if len(err_wk) > 0 { delete(err_wk) }
	testing.expectf(t, ok_wk, "workable fallback failed: %s", err_wk)
	testing.expect_value(t, r_wk_fb.title, "Staff Runtime Eng")
	testing.expect_value(t, r_wk_fb.company, "Cedar Co")
	testing.expect_value(t, r_wk_fb.pay_max_k, 295)
}

@(test)
test_jsonld_currency_guard_hybrid_captcha_and_closed_signals :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	jsonld_html := `<!doctype html><html><head>
	<meta property="og:title" content="OG Fallback Title">
	<meta property="og:site_name" content="OG Site">
	<script type="application/ld+json">
	<!--
	{"@context":"https://schema.org","@graph":[{"@type":"Organization","name":"GraphOrg"},{"@type":"JobPosting","title":"Director of Infrastructure","hiringOrganization":{"@type":"Organization","name":"Solstice Cloud"},"jobLocationType":"TELECOMMUTE","applicantLocationRequirements":{"name":"United States"},"baseSalary":{"@type":"MonetaryAmount","currency":"USD","value":{"@type":"QuantitativeValue","minValue":"280000","maxValue":335000.0,"unitText":"YEAR"}},"description":"<p>Lead global cloud infrastructure. Note: this role expects 3 days in office per week in Boston.</p>"}]}
	-->
	</script></head><body><h1>Fallback</h1></body></html>`

	jd := extract_readable_jd(jsonld_html, "https://solstice.myworkdayjobs.com/en-US/careers/job/123")
	defer destroy_extracted_jd(&jd)
	testing.expect_value(t, jd.extraction_method, "jsonld")
	testing.expect_value(t, jd.detected_platform, "workday")
	testing.expect_value(t, jd.title, "Director of Infrastructure")
	testing.expect_value(t, jd.company, "Solstice Cloud")
	testing.expect_value(t, jd.work_mode, model.Work_Mode.Remote)
	testing.expect_value(t, jd.pay_max_k, 335)
	testing.expect_value(t, jd.comp_display, "$280k - $335k")
	testing.expect(t, len(jd.hybrid_warnings) > 0)
	testing.expect(t, !jd.needs_browser && !jd.captcha_detected && !jd.is_closed)

	multi_comp := "US Base: $270,000 - $310,000 USD. Canada: CA$240,000 - CA$380,000 CAD. UK: £150,000 GBP. EU: €140,000 EUR."
	c_disp, c_max := parse_comp_from_text(multi_comp, context.temp_allocator)
	testing.expect_value(t, c_max, 310)
	testing.expect_value(t, c_disp, "$270k - $310k")

	cad_only_disp, cad_only_max := parse_comp_from_text("Salary range: CA$250,000 - $280,000 CAD", context.temp_allocator)
	testing.expect_value(t, cad_only_max, 0)
	testing.expect_value(t, cad_only_disp, "")

	thin_spa := `<html><head><title>Careers</title></head><body><div id="root">Please enable JavaScript to view this job.</div></body></html>`
	jd_spa := extract_readable_jd(thin_spa, "https://ats.rippling.com/acme/jobs/1")
	defer destroy_extracted_jd(&jd_spa)
	testing.expect_value(t, jd_spa.detected_platform, "rippling")
	testing.expect(t, jd_spa.needs_browser && !jd_spa.captcha_detected)

	pub := [1]net.Address{net.IP4_Address{93, 184, 216, 34}}
	entries := [1]Test_DNS_Entry{{host = "careers.example.com", addrs = pub[:]}}
	dns := Test_DNS{entries = entries[:]}
	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)

	jnet.mock_on(&mt, .Get, "https://careers.example.com/cf-block", 403, `<html><head><title>Just a moment...</title></head><body><div class="cf-challenge">Checking your browser</div></body></html>`)
	jnet.mock_on(&mt, .Get, "https://careers.example.com/gone-410", 410, `<html><head><title>410 Gone</title></head><body><p>Job closed.</p></body></html>`)

	opts := Fetch_Options{
		transport         = jnet.mock_transport_as_transport(&mt),
		dns_resolver      = test_dns_resolve,
		dns_resolver_user = &dns,
	}

	jd_cf, _, err_cf, ok_cf := fetch_and_parse_jd("https://careers.example.com/cf-block", opts)
	defer destroy_extracted_jd(&jd_cf)
	defer if len(err_cf) > 0 { delete(err_cf) }
	testing.expect(t, !ok_cf)
	testing.expect(t, jd_cf.captcha_detected && !jd_cf.needs_browser)
	testing.expect_value(t, jd_cf.title, "")

	jd_410, _, err_410, ok_410 := fetch_and_parse_jd("https://careers.example.com/gone-410", opts)
	defer destroy_extracted_jd(&jd_410)
	defer if len(err_410) > 0 { delete(err_410) }
	testing.expect(t, !ok_410 && jd_410.is_closed)
	testing.expect_value(t, jd_410.title, "")

	disc_html := `<a href="https://jobs.smartrecruiters.com/acme-sr/123">SR</a>
	<a href="https://apply.workable.com/acme-wk/j/XYZ123">WK</a>
	<a href="https://acme-rc.recruitee.com/o/eng-dir">RC</a>
	<a href="https://acme-pp.pinpointhq.com/postings/77">PP</a>
	<a href="/work-with-us">Join</a>
	<a href="/hiring">Hiring</a>`
	srcs := discover_sources_from_html(disc_html, "https://example.com/")
	defer free_sources(srcs)
	found_sr, found_wk, found_rc, found_pp, found_wwu, found_hiring := false, false, false, false, false, false
	for s in srcs {
		if s.kind == .SmartRecruiters && s.slug_or_url == "acme-sr" { found_sr = true }
		if s.kind == .Workable && s.slug_or_url == "acme-wk" { found_wk = true }
		if s.kind == .Recruitee && s.slug_or_url == "acme-rc" { found_rc = true }
		if s.kind == .Pinpoint && s.slug_or_url == "acme-pp" { found_pp = true }
		if s.kind == .Careers_URL && s.slug_or_url == "https://example.com/work-with-us" { found_wwu = true }
		if s.kind == .Careers_URL && s.slug_or_url == "https://example.com/hiring" { found_hiring = true }
	}
	testing.expect(t, found_sr && found_wk && found_rc && found_pp && found_wwu && found_hiring)

	long_pad := strings.repeat("Distributed platform engineering leadership experience with cloud infrastructure and reliability. ", 25, context.temp_allocator)
	legit_sec_html := strings.concatenate([]string{
		`<html><head><title>Director of Security Platform | Northwind</title></head><body><h1>Director of Security Platform</h1><p>`,
		long_pad,
		`Candidates complete a standard security check and build IAM access denied auditing pipelines.</p></body></html>`,
	}, context.temp_allocator)
	jd_legit := extract_readable_jd(legit_sec_html, "https://northwind.example.com/jobs/sec")
	defer destroy_extracted_jd(&jd_legit)
	testing.expect(t, !jd_legit.captcha_detected)
	testing.expect_value(t, jd_legit.title, "Director of Security Platform")

	unclosed_scripts := strings.repeat(`<script type="application/ld+json">{"@type":"JobPosting"`, 200, context.temp_allocator)
	jp_unclosed := extract_jsonld_job_posting(unclosed_scripts, context.temp_allocator)
	testing.expect(t, !jp_unclosed.found)

	deep_salary := `<html><head><script type="application/ld+json">{"@type":"JobPosting","title":"Deep Salary Role","description":"Systems work","baseSalary":[[[[[[[[[[[{"currency":"USD","value":300000}]]]]]]]]]]]}</script></head><body></body></html>`
	jp_deep := extract_jsonld_job_posting(deep_salary, context.temp_allocator)
	testing.expect(t, jp_deep.found)
	testing.expect_value(t, jp_deep.pay_max_k, 0)

	gh_ansi := `{"jobs":[{"title":"Director\u001b[31m Red\u001b[0m","location":{"name":"Remote"},"absolute_url":"https://boards.greenhouse.io/acme/jobs/1","content":"<p>Must be in office 3 days per week in Boston.</p>"}]}`
	gh_roles, gh_ok := parse_greenhouse_json(gh_ansi, "Acme\u202ECorp", context.allocator)
	defer destroy_discovered_roles(gh_roles)
	testing.expect(t, gh_ok && len(gh_roles) == 1)
	testing.expect_value(t, gh_roles[0].title, "Director Red")
	testing.expect_value(t, gh_roles[0].company, "AcmeCorp")
	testing.expect(t, len(gh_roles[0].hybrid_warnings) > 0)

	rc_no_url := `{"offers":[{"slug":"staff-eng","title":"Staff Engineer","remote":true}]}`
	rc_roles, rc_ok := parse_recruitee_json(rc_no_url, "Tellent", context.allocator, "tellent")
	defer destroy_discovered_roles(rc_roles)
	testing.expect(t, rc_ok && len(rc_roles) == 1)
	testing.expect_value(t, rc_roles[0].apply_url, "https://tellent.recruitee.com/o/staff-eng")
}
