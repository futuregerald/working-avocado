package hunt

import "core:mem"
import "core:net"
import "core:strings"
import "core:testing"
import jnet "jatelo:net"
import "../model"

@(private="file")
prep_test_dns :: proc(user: rawptr, host: string, allocator: mem.Allocator) -> ([]net.Address, bool) {
	_ = user
	if host == "169.254.169.254" || host == "localhost" || host == "127.0.0.1" {
		return nil, false
	}
	out := make([]net.Address, 1, allocator)
	out[0] = net.IP4_Address{93, 184, 216, 34}
	return out, true
}

@(test)
test_generate_study_prep_online_signals_and_sources :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)

	jnet.mock_on(
		&mt,
		.Get,
		"https://hn.algolia.com/api/v1/search_by_date?query=Northstar%20Cloud%20interview%20Director%20Runtime&tags=(comment,story)&hitsPerPage=12",
		200,
		`{"hits":[{"objectID":"901","comment_text":"Northstar Cloud interview panel asks deeply about multi-region failover, deterministic workflow recovery, and pragmatic RFC leadership."}]}`,
	)
	jnet.mock_on(
		&mt,
		.Get,
		"https://jobs.ashbyhq.com/northstar-cloud/runtime-director",
		200,
		`<html><head><title>Director of Runtime | Northstar Cloud</title></head><body><h1>Director of Runtime</h1><p>Our engineering interview covers system architecture, sandbox cold-start budgets, and cross-team product velocity.</p></body></html>`,
	)

	role := model.Role{
		id                       = 10,
		company                  = "Northstar Cloud",
		title                    = "Director of Runtime",
		apply_url                = "https://jobs.ashbyhq.com/northstar-cloud/runtime-director",
		full_jd_mandate          = "Lead distributed workflow runtime and sandbox isolation across three squads.",
		full_jd_responsibilities = "Own capacity economics, multi-region failover, and RFC quality.",
		full_jd_requirements     = "Go, Rust, Kubernetes, PostgreSQL, observability, and Terraform.",
		stretch_note             = "Deep Rust runtime internals.",
	}
	resume := "Led multi-squad developer platform teams with Go, Kubernetes, and PostgreSQL."
	notes := [2]model.Role_Note{
		{id = 1, body = "Strong hands-on Terraform cluster automation experience.", ai_learn = true},
		{id = 2, body = "Private note mentioning quantum_photonics_canary secret.", ai_learn = false},
	}

	opts := Fetch_Options{
		transport    = jnet.mock_transport_as_transport(&mt),
		dns_resolver = prep_test_dns,
	}

	out := generate_study_prep(1, role, resume, notes[:], opts, context.allocator)
	defer destroy_prep_research_outcome(&out)

	testing.expect(t, !out.used_offline_fallback)
	testing.expect(t, out.online_signals_count >= 1)

	q_count := 0
	imp_count := 0
	saw_hn := false
	saw_careers := false
	for item in out.items {
		if item.kind == .Question {
			q_count += 1
			if item.source == "HN Discussion" { saw_hn = true }
			if item.source == "Company Careers" { saw_careers = true }
		} else {
			imp_count += 1
		}
		testing.expect(t, !strings.contains(item.prompt, "quantum_photonics_canary"))
		testing.expect(t, !strings.contains(item.hint, "quantum_photonics_canary"))
	}
	testing.expect(t, q_count >= 4)
	testing.expect(t, imp_count >= 2)
	testing.expect(t, saw_hn)
	testing.expect(t, saw_careers)
}

@(test)
test_generate_study_prep_offline_fallback_and_ssrf_block :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)

	role := model.Role{
		id                       = 11,
		company                  = "Harbor Mesh",
		title                    = "VP Infrastructure",
		apply_url                = "http://169.254.169.254/latest/meta-data",
		full_jd_mandate          = "Own cluster failover and observability across 20 engineers.",
		full_jd_responsibilities = "Guide Postgres partitioning and quarterly error-budget reviews.",
		full_jd_requirements     = "Kubernetes, Terraform, Kafka, Go, incident management.",
		stretch_note             = "First board-facing VP seat.",
	}
	resume := "Go and Kubernetes engineering leader."

	opts := Fetch_Options{
		transport    = jnet.mock_transport_as_transport(&mt),
		dns_resolver = prep_test_dns,
	}

	out := generate_study_prep(2, role, resume, nil, opts, context.allocator)
	defer destroy_prep_research_outcome(&out)

	testing.expect(t, out.used_offline_fallback)
	testing.expect_value(t, out.online_signals_count, 0)
	testing.expect_value(t, out.err_msg, "")

	q_count := 0
	imp_count := 0
	for item in out.items {
		if item.kind == .Question {
			q_count += 1
			testing.expect_value(t, item.source, "JD Analysis")
		} else {
			imp_count += 1
			testing.expect_value(t, item.source, "Skill-Gap Coach")
		}
	}
	testing.expect(t, q_count >= 4)
	testing.expect(t, imp_count >= 2)

	for call in mt.captured {
		testing.expect(t, !strings.contains(call.url, "169.254.169.254"))
	}
}

@(test)
test_analyze_skill_gaps_strict_ai_learn_privacy_canary :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	role := model.Role{
		company              = "Vela Systems",
		title                = "Director Developer Platform",
		full_jd_requirements = "Terraform, Kafka, Rust, GraphQL, Kubernetes, quantum_photonics_canary",
		stretch_note         = "Enterprise SOC2 compliance.",
	}
	resume := "Led Kubernetes and GraphQL platform teams."
	notes := [2]model.Role_Note{
		{id = 1, body = "Built production Terraform modules across 4 regions.", ai_learn = true},
		{id = 2, body = "Secret private experience with quantum_photonics_canary and Kafka.", ai_learn = false},
	}

	items := analyze_skill_gaps(role, resume, notes[:], context.allocator)
	defer {
		for i in 0 ..< len(items) { model.destroy_prep_item(&items[i]) }
		delete(items)
	}

	testing.expect(t, len(items) >= 2)
	saw_terraform_gap := false
	saw_kafka_or_rust_gap := false
	for item in items {
		testing.expect_value(t, item.kind, model.Prep_Kind.Improvement)
		testing.expect_value(t, item.source, "Skill-Gap Coach")
		low_p := strings.to_lower(item.prompt, context.temp_allocator)
		low_h := strings.to_lower(item.hint, context.temp_allocator)
		if strings.contains(low_p, "terraform") {
			saw_terraform_gap = true
		}
		if strings.contains(low_p, "kafka") || strings.contains(low_p, "rust") {
			saw_kafka_or_rust_gap = true
		}
		testing.expect(t, !strings.contains(low_p, "quantum_photonics_canary"))
		testing.expect(t, !strings.contains(low_h, "quantum_photonics_canary"))
	}
	testing.expect(t, !saw_terraform_gap)
	testing.expect(t, saw_kafka_or_rust_gap)
}

@(test)
test_skill_word_boundary_and_multi_hn_distinct_prompts :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	m_trust := skill_mask_for_text("Building customer trust and preventing regressions eventually")
	testing.expect_value(t, m_trust & (u32(1) << 1), u32(0))
	testing.expect_value(t, m_trust & (u32(1) << 16), u32(0))

	m_go_rust := skill_mask_for_text("Strong Go/Rust systems\nGo; CI/CD")
	testing.expect(t, (m_go_rust & (u32(1) << 0)) != 0)
	testing.expect(t, (m_go_rust & (u32(1) << 1)) != 0)
	testing.expect(t, (m_go_rust & (u32(1) << 20)) != 0)

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)

	jnet.mock_on(
		&mt,
		.Get,
		"https://hn.algolia.com/api/v1/search_by_date?query=Linden%20Studio%20interview%20Executive%20Assistant&tags=(comment,story)&hitsPerPage=12",
		200,
		`{"hits":[
			{"objectID":"1","comment_text":"Linden Studio interview focuses on calm founder calendar triage and board packet quality."},
			{"objectID":"2","comment_text":"Linden Studio values thoughtful written briefs and steady retreat planning."},
			{"objectID":"3","comment_text":"Linden Studio panel asks about navigating conflicting partner priorities without drama."}
		]}`,
	)

	role := model.Role{
		id      = 21,
		company = "Linden Studio",
		title   = "Executive Assistant",
	}
	opts := Fetch_Options{
		transport    = jnet.mock_transport_as_transport(&mt),
		dns_resolver = prep_test_dns,
	}
	out := generate_study_prep(1, role, "Calendar triage and board prep", nil, opts, context.allocator)
	defer destroy_prep_research_outcome(&out)

	hn_prompts := make(map[string]bool, 4, context.temp_allocator)
	hn_count := 0
	for it in out.items {
		if it.source == "HN Discussion" {
			hn_count += 1
			testing.expect(t, !strings.contains(strings.to_lower(it.prompt, context.temp_allocator), "engineering"))
			testing.expect(t, !hn_prompts[it.prompt])
			hn_prompts[it.prompt] = true
		}
	}
	testing.expect_value(t, hn_count, 3)
}
