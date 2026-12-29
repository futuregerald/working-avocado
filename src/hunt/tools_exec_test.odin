package hunt

import "core:mem"
import "core:net"
import "core:strings"
import "core:testing"
import jnet "jatelo:net"
import "../ai"

@(private="file")
exec_test_dns :: proc(user: rawptr, host: string, allocator: mem.Allocator) -> ([]net.Address, bool) {
	_ = user
	if host == "169.254.169.254" || host == "localhost" {
		return nil, false
	}
	out := make([]net.Address, 1, allocator)
	out[0] = net.IP4_Address{93, 184, 216, 34}
	return out, true
}

@(test)
test_discovery_tool_executor_all_five_tools_and_ssrf_block :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)

	jnet.mock_on(
		&mt,
		.Get,
		"https://api.ashbyhq.com/posting-api/job-board/acme-cloud?includeCompensation=true",
		200,
		`{"jobs":[{"title":"Director of Platform","location":"Remote","isRemote":true,"jobUrl":"https://jobs.ashbyhq.com/acme-cloud/1","compensation":{"compensationTierSummary":"$280K - $320K"}}]}`,
	)
	jnet.mock_on(
		&mt,
		.Get,
		"https://hn.algolia.com/api/v1/search_by_date?query=remote%20platform&tags=(comment,story)&hitsPerPage=30",
		200,
		`{"hits":[{"objectID":"10","comment_text":"Cedar | Platform Lead | Remote | https://jobs.ashbyhq.com/cedar/1"}]}`,
	)
	jnet.mock_on(
		&mt,
		.Get,
		"https://acme.example.com/jobs/1",
		200,
		`<html><head><title>Director of Platform | Acme</title></head><body><h1>Director of Platform</h1><p>Lead cloud runtime. $280k - $320k Remote.</p><a href="https://boards.greenhouse.io/acme-cloud/jobs/5">Apply</a></body></html>`,
	)

	ctx := Discovery_Tool_Ctx{
		transport         = jnet.mock_transport_as_transport(&mt),
		dns_resolver      = exec_test_dns,
		taste_summary     = "Target titles: Engineering Director | Preferred mode: Remote | Floor: $260k",
		profile_subtitle  = "Engineering Director",
	}
	exec := make_discovery_tool_executor(&ctx)
	cancel := false

	r1 := exec.execute(exec.user, ai.Tool_Call{id = "1", name = "search_ats_board", arguments_json = `{"kind":"ashby","slug":"acme-cloud"}`}, &cancel, context.allocator)
	defer ai.destroy_tool_result(&r1)
	testing.expect(t, !r1.is_error)
	testing.expect(t, strings.contains(r1.content, "Director of Platform"))

	r2 := exec.execute(exec.user, ai.Tool_Call{id = "2", name = "search_hn_threads", arguments_json = `{"query":"remote platform"}`}, &cancel, context.allocator)
	defer ai.destroy_tool_result(&r2)
	testing.expect(t, !r2.is_error)
	testing.expect(t, strings.contains(r2.content, "Cedar"))

	r3 := exec.execute(exec.user, ai.Tool_Call{id = "3", name = "fetch_job_description", arguments_json = `{"url":"https://acme.example.com/jobs/1"}`}, &cancel, context.allocator)
	defer ai.destroy_tool_result(&r3)
	testing.expect(t, !r3.is_error)
	testing.expect(t, strings.contains(r3.content, "Lead cloud runtime"))

	r4 := exec.execute(exec.user, ai.Tool_Call{id = "4", name = "discover_company_sources", arguments_json = `{"url":"https://acme.example.com/jobs/1"}`}, &cancel, context.allocator)
	defer ai.destroy_tool_result(&r4)
	testing.expect(t, !r4.is_error)
	testing.expect(t, strings.contains(r4.content, "acme-cloud"))

	r5 := exec.execute(exec.user, ai.Tool_Call{id = "5", name = "get_taste_profile", arguments_json = `{}`}, &cancel, context.allocator)
	defer ai.destroy_tool_result(&r5)
	testing.expect(t, !r5.is_error)
	testing.expect(t, strings.contains(r5.content, "Engineering Director"))

	r_ssrf := exec.execute(exec.user, ai.Tool_Call{id = "6", name = "fetch_job_description", arguments_json = `{"url":"https://169.254.169.254/latest/meta-data"}`}, &cancel, context.allocator)
	defer ai.destroy_tool_result(&r_ssrf)
	testing.expect(t, r_ssrf.is_error)

	r_unk := exec.execute(exec.user, ai.Tool_Call{id = "7", name = "unknown_tool", arguments_json = `{}`}, &cancel, context.allocator)
	defer ai.destroy_tool_result(&r_unk)
	testing.expect(t, r_unk.is_error)

	r_prep := exec.execute(exec.user, ai.Tool_Call{id = "8", name = "research_interview_questions", arguments_json = `{"company":"Acme Cloud","title":"Director of Platform","focus":"architecture"}`}, &cancel, context.allocator)
	defer ai.destroy_tool_result(&r_prep)
	testing.expect(t, !r_prep.is_error)
	testing.expect(t, strings.contains(r_prep.content, "Acme Cloud"))
}
