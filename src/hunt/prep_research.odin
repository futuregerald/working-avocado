package hunt

import "core:fmt"
import "core:mem"
import "core:strings"
import jnet "jatelo:net"
import "../ai"
import "../model"

MAX_CAREERS_SNIPPET_BYTES :: 8 * 1024
MAX_PREP_FETCH_BYTES      :: 512 * 1024

Prep_Research_Outcome :: struct {
	profile_id:            i64,
	role_id:               i64,
	items:                 []model.Prep_Item,
	online_signals_count:  int,
	used_offline_fallback: bool,
	err_msg:               string,
}

destroy_prep_research_outcome :: proc(o: ^Prep_Research_Outcome, alloc := context.allocator) {
	if o == nil {
		return
	}
	for i in 0 ..< len(o.items) {
		model.destroy_prep_item(&o.items[i], alloc)
	}
	delete(o.items, alloc)
	if len(o.err_msg) > 0 {
		delete(o.err_msg, alloc)
	}
	o^ = {}
}

@(private="package")
Skill_Catalog_Entry :: struct {
	label:         string,
	patterns:      [6]string,
	pattern_count: int,
	tip:           string,
}

@(private="file")
SKILL_CATALOG := [?]Skill_Catalog_Entry{
	{label = "Go", patterns = {"golang", " go ", "go,", "go.", "(go", "go/"}, pattern_count = 6, tip = "Highlight concrete Go service throughput, concurrency patterns, or production debugging stories."},
	{label = "Rust", patterns = {"rust", "", "", "", "", ""}, pattern_count = 1, tip = "Be candid about depth in Rust and bridge via systems-level memory, latency, or runtime trade-offs you have owned."},
	{label = "TypeScript", patterns = {"typescript", "", "", "", "", ""}, pattern_count = 1, tip = "Bring one example of scaling TypeScript architecture, type safety, or developer ergonomics across squads."},
	{label = "Python", patterns = {"python", "", "", "", "", ""}, pattern_count = 1, tip = "Reference production Python services, automation, or tooling you have shipped or guided."},
	{label = "React", patterns = {"react", "", "", "", "", ""}, pattern_count = 1, tip = "Note how you partnered with frontend squads on state architecture, performance budgets, and UI quality."},
	{label = "GraphQL", patterns = {"graphql", "", "", "", "", ""}, pattern_count = 1, tip = "Prepare a brief narrative on schema governance, query performance, or platform adoption."},
	{label = "Kubernetes", patterns = {"kubernetes", "k8s", "", "", "", ""}, pattern_count = 2, tip = "Walk through cluster reliability, rollout safety, or multi-tenant isolation decisions you led."},
	{label = "PostgreSQL", patterns = {"postgres", "postgresql", "", "", "", ""}, pattern_count = 2, tip = "Highlight schema migrations, query plan tuning, or partitioning strategies without downtime."},
	{label = "Terraform", patterns = {"terraform", "", "", "", "", ""}, pattern_count = 1, tip = "Prepare an example of infrastructure-as-code review standards, drift control, or multi-region provisioning."},
	{label = "Kafka", patterns = {"kafka", "", "", "", "", ""}, pattern_count = 1, tip = "Frame your event-streaming or async queue reliability experience (backpressure, replay, ordering) to bridge any Kafka gap."},
	{label = "Observability", patterns = {"observability", "opentelemetry", "datadog", "telemetry", "", ""}, pattern_count = 4, tip = "Anchor on SLOs, tracing blind spots you closed, and measurable drops in mean time to recovery."},
	{label = "Distributed Systems", patterns = {"distributed systems", "multi-region", "failover", "partitioning", "", ""}, pattern_count = 4, tip = "Bring a clear architecture story covering failover drills, durability guarantees, and capacity economics."},
	{label = "Cloud Security", patterns = {"soc2", "compliance", "cloud security", "security", "", ""}, pattern_count = 4, tip = "Outline how you embedded security reviews, least-privilege controls, or compliance readiness without stalling delivery."},
	{label = "AI Workflows", patterns = {"ai enablement", "llm", "machine learning", "ai-assisted", "", ""}, pattern_count = 4, tip = "Explain how you evaluate signal-to-noise, guardrails, and human ownership when introducing AI workflows."},
	{label = "Analytical SQL", patterns = {"columnar", "analytical query", "sql tuning", "data warehouse", "", ""}, pattern_count = 4, tip = "Bridge relational optimization experience to analytical query bottlenecks, cost predictability, and data modeling."},
	{label = "Board & Executive Comms", patterns = {"board review", "board update", "board packet", "executive", "", ""}, pattern_count = 4, tip = "Draft two crisp examples of translating technical or operational trade-offs into concise executive updates."},
	{label = "Offsites & Retreats", patterns = {"offsite", "retreat", "event", "", "", ""}, pattern_count = 3, tip = "Quantify largest attendee headcount, budget discipline, and contingency planning in your opening stories."},
	{label = "Travel Logistics", patterns = {"international travel", "travel itinerary", "travel logistics", "", "", ""}, pattern_count = 3, tip = "Walk through how you handle multi-timezone itinerary shifts and backup holds calmly under time pressure."},
	{label = "Executive Calendar Triage", patterns = {"calendar", "multi-timezone", "scheduling", "", "", ""}, pattern_count = 3, tip = "Share your concrete prioritization rubric when urgent requests collide with deep-work blocks."},
	{label = "Vendor & Budget Ops", patterns = {"vendor", "budget", "", "", "", ""}, pattern_count = 2, tip = "Highlight contract negotiation wins, renewal tracking, and transparent spend reporting."},
	{label = "Developer Platform & CI/CD", patterns = {"ci/cd", "build cache", "developer platform", "internal developer", "", ""}, pattern_count = 4, tip = "Quantify build-time reductions, flaky-test elimination, and adoption metrics across product squads."},
	{label = "Incident & On-Call Health", patterns = {"incident", "on-call", "error budget", "error-budget", "postmortem", ""}, pattern_count = 5, tip = "Detail explicit error-budget policies, blameless postmortems, and toil-reduction cadence."},
}

@(private="package")
skill_catalog :: proc() -> []Skill_Catalog_Entry {
	return SKILL_CATALOG[:]
}

@(private="package")
text_matches_skill :: proc(haystack_padded_lower: string, entry: Skill_Catalog_Entry) -> bool {
	for i in 0 ..< entry.pattern_count {
		if strings.contains(haystack_padded_lower, entry.patterns[i]) {
			return true
		}
	}
	return false
}

@(private="file")
is_title_stopword :: proc(w: string) -> bool {
	switch w {
	case "of", "the", "and", "to", "for", "in", "at", "on", "a", "an", "&", "-", "with":
		return true
	}
	return false
}

@(private="file")
build_hn_prep_query :: proc(company: string, role_title: string, allocator := context.temp_allocator) -> string {
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(company) + len(role_title) + 24, allocator)
	comp := strings.trim_space(company)
	if len(comp) > 0 {
		strings.write_string(&sb, comp)
		strings.write_byte(&sb, ' ')
	}
	strings.write_string(&sb, "interview")

	words := strings.fields(strings.trim_space(role_title), context.temp_allocator)
	added := 0
	for w in words {
		clean := strings.trim(w, ",.;:()[]{}/|")
		if len(clean) < 2 {
			continue
		}
		low := strings.to_lower(clean, context.temp_allocator)
		if is_title_stopword(low) {
			continue
		}
		strings.write_byte(&sb, ' ')
		strings.write_string(&sb, clean)
		added += 1
		if added >= 2 {
			break
		}
	}
	return strings.to_string(sb)
}

@(private="file")
parse_hn_interview_snippets :: proc(body: string, allocator := context.temp_allocator) -> []string {
	sc := jnet.json_scanner_init(body)
	if !jnet.json_expect_byte(&sc, '{') {
		return nil
	}
	out := make([dynamic]string, 0, 6, allocator)
	first_root := true
	for key, ok := jnet.json_object_next(&sc, &first_root, context.temp_allocator); ok; key, ok = jnet.json_object_next(&sc, &first_root, context.temp_allocator) {
		if key != "hits" {
			_ = jnet.json_skip_value(&sc)
			continue
		}
		if !jnet.json_expect_byte(&sc, '[') {
			break
		}
		first_arr := true
		for jnet.json_array_next(&sc, &first_arr) {
			if !jnet.json_expect_byte(&sc, '{') {
				_ = jnet.json_skip_value(&sc)
				continue
			}
			comment_txt := ""
			story_title := ""
			first_hit := true
			for hk, hok := jnet.json_object_next(&sc, &first_hit, context.temp_allocator); hok; hk, hok = jnet.json_object_next(&sc, &first_hit, context.temp_allocator) {
				if hk == "comment_text" {
					ch, pok := jnet.json_peek_byte(&sc)
					if pok && ch == '"' {
						comment_txt, _ = jnet.json_read_string(&sc, context.temp_allocator)
					} else {
						_ = jnet.json_skip_value(&sc)
					}
				} else if hk == "title" || hk == "story_title" {
					ch, pok := jnet.json_peek_byte(&sc)
					if pok && ch == '"' {
						tval, _ := jnet.json_read_string(&sc, context.temp_allocator)
						if len(story_title) == 0 {
							story_title = tval
						}
					} else {
						_ = jnet.json_skip_value(&sc)
					}
				} else {
					_ = jnet.json_skip_value(&sc)
				}
			}
			raw := comment_txt if len(comment_txt) > 0 else story_title
			if len(raw) == 0 {
				continue
			}
			plain, _, _ := html_to_structured_text(raw, context.temp_allocator)
			clipped := truncate_utf8(plain, 320, allocator)
			if len(clipped) >= 24 {
				append(&out, clipped)
				if len(out) >= 4 {
					break
				}
			} else if len(clipped) > 0 {
				delete(clipped, allocator)
			}
		}
	}
	return out[:]
}

research_company_interview_signals :: proc(
	company: string,
	role_title: string,
	apply_url: string,
	opts: Fetch_Options,
	allocator := context.allocator,
) -> (snippets: []string, source_labels: []string, ok: bool) {
	eff_opts := opts
	if eff_opts.max_bytes <= 0 || eff_opts.max_bytes > MAX_PREP_FETCH_BYTES {
		eff_opts.max_bytes = MAX_PREP_FETCH_BYTES
	}
	if eff_opts.timeout_ms <= 0 {
		eff_opts.timeout_ms = 8_000
	}

	snips := make([dynamic]string, 0, 6, allocator)
	labels := make([dynamic]string, 0, 6, allocator)

	query := build_hn_prep_query(company, role_title, context.temp_allocator)
	encoded := url_encode_query_component(query, context.temp_allocator)
	hn_url := fmt.tprintf("https://hn.algolia.com/api/v1/search_by_date?query=%s&tags=(comment,story)&hitsPerPage=12", encoded)
	hn_res := safe_http_get(hn_url, eff_opts, context.temp_allocator)
	if hn_res.ok && len(hn_res.body) > 0 {
		parsed := parse_hn_interview_snippets(hn_res.body, context.temp_allocator)
		for p in parsed {
			append(&snips, strings.clone(p, allocator))
			append(&labels, strings.clone("HN Discussion", allocator))
			if len(snips) >= 3 {
				break
			}
		}
	}

	trimmed_url := strings.trim_space(apply_url)
	if len(trimmed_url) > 0 {
		gerr, _ := ai.validate_web_fetch_url(trimmed_url, eff_opts.dns_resolver, eff_opts.dns_resolver_user)
		if gerr == .None {
			page_res := safe_http_get(trimmed_url, eff_opts, context.temp_allocator)
			if page_res.ok && len(page_res.body) > 0 {
				plain, _, _ := html_to_structured_text(page_res.body, context.temp_allocator)
				capped := truncate_utf8(plain, MAX_CAREERS_SNIPPET_BYTES, context.temp_allocator)
				snippet := truncate_utf8(capped, 360, allocator)
				if len(snippet) >= 32 {
					append(&snips, snippet)
					append(&labels, strings.clone("Company Careers", allocator))
				} else if len(snippet) > 0 {
					delete(snippet, allocator)
				}
			}
		}
	}

	if len(snips) == 0 {
		delete(snips)
		delete(labels)
		return nil, nil, false
	}
	return snips[:], labels[:], true
}

analyze_skill_gaps :: proc(
	role: model.Role,
	resume_text: string,
	notes: []model.Role_Note,
	allocator := context.allocator,
) -> []model.Prep_Item {
	ev_sb: strings.Builder
	strings.builder_init_len_cap(&ev_sb, 0, len(resume_text) + 256, context.temp_allocator)
	strings.write_byte(&ev_sb, ' ')
	strings.write_string(&ev_sb, strings.to_lower(resume_text, context.temp_allocator))
	for n in notes {
		if !n.ai_learn {
			continue
		}
		if len(strings.trim_space(n.body)) == 0 {
			continue
		}
		strings.write_byte(&ev_sb, ' ')
		strings.write_string(&ev_sb, strings.to_lower(n.body, context.temp_allocator))
	}
	strings.write_byte(&ev_sb, ' ')
	evidence_lower := strings.to_string(ev_sb)

	jd_sb: strings.Builder
	strings.builder_init_len_cap(&jd_sb, 0, 512, context.temp_allocator)
	strings.write_byte(&jd_sb, ' ')
	strings.write_string(&jd_sb, strings.to_lower(role.title, context.temp_allocator))
	strings.write_byte(&jd_sb, ' ')
	strings.write_string(&jd_sb, strings.to_lower(role.full_jd_requirements, context.temp_allocator))
	strings.write_byte(&jd_sb, ' ')
	strings.write_string(&jd_sb, strings.to_lower(role.full_jd_responsibilities, context.temp_allocator))
	strings.write_byte(&jd_sb, ' ')
	strings.write_string(&jd_sb, strings.to_lower(role.full_jd_mandate, context.temp_allocator))
	strings.write_byte(&jd_sb, ' ')
	strings.write_string(&jd_sb, strings.to_lower(role.stretch_note, context.temp_allocator))
	strings.write_byte(&jd_sb, ' ')
	jd_lower := strings.to_string(jd_sb)

	out := make([dynamic]model.Prep_Item, 0, 5, allocator)
	sort_idx := 100

	if len(strings.trim_space(role.stretch_note)) > 0 {
		append(&out, model.Prep_Item{
			profile_id = role.profile_id,
			role_id    = role.id,
			kind       = .Improvement,
			prompt     = fmt.aprintf("Address stretch area proactively: %s", strings.trim_space(role.stretch_note), allocator = allocator),
			hint       = strings.clone("Acknowledge the stretch area directly and pair it with an adjacent high-impact result from your background.", allocator),
			source     = strings.clone("Skill-Gap Coach", allocator),
			sort_order = sort_idx,
		})
		sort_idx += 1
	}

	catalog := skill_catalog()
	for entry in catalog {
		if len(out) >= 5 {
			break
		}
		if !text_matches_skill(jd_lower, entry) {
			continue
		}
		if text_matches_skill(evidence_lower, entry) {
			continue
		}
		append(&out, model.Prep_Item{
			profile_id = role.profile_id,
			role_id    = role.id,
			kind       = .Improvement,
			prompt     = fmt.aprintf("Close %s gap before interviews with %s", entry.label, role.company if len(role.company) > 0 else "the team", allocator = allocator),
			hint       = strings.clone(entry.tip, allocator),
			source     = strings.clone("Skill-Gap Coach", allocator),
			sort_order = sort_idx,
		})
		sort_idx += 1
	}

	if len(out) < 3 {
		append(&out, model.Prep_Item{
			profile_id = role.profile_id,
			role_id    = role.id,
			kind       = .Improvement,
			prompt     = fmt.aprintf("Quantify 2-3 outcomes aligned to %s's core mandate on page 1 of your resume", role.company if len(role.company) > 0 else "this role", allocator = allocator),
			hint       = strings.clone("Lead each story with baseline metrics, constraints navigated, and durable before/after results.", allocator),
			source     = strings.clone("Skill-Gap Coach", allocator),
			sort_order = sort_idx,
		})
		sort_idx += 1
	}
	if len(out) < 3 {
		append(&out, model.Prep_Item{
			profile_id = role.profile_id,
			role_id    = role.id,
			kind       = .Improvement,
			prompt     = strings.clone("Prepare 3 sharp, candid questions about team priorities and 90-day success metrics", allocator),
			hint       = strings.clone("Ask what would make the first 90 days an unmistakable win and where the team feels the sharpest friction today.", allocator),
			source     = strings.clone("Skill-Gap Coach", allocator),
			sort_order = sort_idx,
		})
	}

	return out[:]
}

generate_study_prep :: proc(
	profile_id: i64,
	role: model.Role,
	resume_text: string,
	notes: []model.Role_Note,
	opts: Fetch_Options,
	allocator := context.allocator,
) -> Prep_Research_Outcome {
	company := strings.trim_space(role.company)
	if len(company) == 0 {
		company = "the company"
	}
	title := strings.trim_space(role.title)
	if len(title) == 0 {
		title = "this role"
	}

	snips, labels, online_ok := research_company_interview_signals(company, title, role.apply_url, opts, context.temp_allocator)
	items := make([dynamic]model.Prep_Item, 0, 10, allocator)
	q_ord := 0

	for i in 0 ..< len(snips) {
		if q_ord >= 3 {
			break
		}
		src_lbl := labels[i] if i < len(labels) else "HN Discussion"
		excerpt := truncate_utf8(snips[i], 140, context.temp_allocator)
		prompt := ""
		hint := ""
		if src_lbl == "HN Discussion" {
			prompt = fmt.aprintf("How would you handle the core engineering and culture themes candidates note about %s?", company, allocator = allocator)
			hint = fmt.aprintf("Public discussion signal: \"%s\" - ground your answer in concrete decisions and measurable outcomes.", excerpt, allocator = allocator)
		} else {
			prompt = fmt.aprintf("Walk through how your past work maps directly to %s's stated priorities for %s.", company, title, allocator = allocator)
			hint = fmt.aprintf("From careers page: \"%s\" - connect two concrete projects directly to this mandate.", excerpt, allocator = allocator)
		}
		append(&items, model.Prep_Item{
			profile_id = profile_id,
			role_id    = role.id,
			kind       = .Question,
			prompt     = prompt,
			hint       = hint,
			source     = strings.clone(src_lbl, allocator),
			sort_order = q_ord,
		})
		q_ord += 1
	}

	jd_lower := strings.to_lower(
		fmt.tprintf(" %s %s %s %s ", role.title, role.full_jd_mandate, role.full_jd_responsibilities, role.full_jd_requirements),
		context.temp_allocator,
	)

	catalog := skill_catalog()
	matched_skills := make([dynamic]Skill_Catalog_Entry, 0, 4, context.temp_allocator)
	for entry in catalog {
		if text_matches_skill(jd_lower, entry) {
			append(&matched_skills, entry)
			if len(matched_skills) >= 3 {
				break
			}
		}
	}

	for sk in matched_skills {
		if q_ord >= 5 {
			break
		}
		append(&items, model.Prep_Item{
			profile_id = profile_id,
			role_id    = role.id,
			kind       = .Question,
			prompt     = fmt.aprintf("Describe a high-stakes %s trade-off you led and how you would apply that judgment at %s.", sk.label, company, allocator = allocator),
			hint       = strings.clone(sk.tip, allocator),
			source     = strings.clone("JD Analysis", allocator),
			sort_order = q_ord,
		})
		q_ord += 1
	}

	base_prompts := [4][2]string{
		{
			fmt.tprintf("What would your first 60-90 days look like stepping into %s at %s?", title, company),
			"Outline how you listen first, validate constraints with stakeholders, and pick one early visible win.",
		},
		{
			fmt.tprintf("Tell us about a difficult cross-functional conflict or scope cut you navigated in a role like %s.", title),
			"Focus on decision clarity, written alignment, and how you protected team trust while keeping execution moving.",
		},
		{
			fmt.tprintf("Walk through a failure or missed goal where you changed the system afterwards."),
			"Skip defensiveness: state root cause, the durable process or architecture fix, and the follow-on metric.",
		},
		{
			fmt.tprintf("How do you prioritize quality and long-term durability when short-term deadlines tighten?"),
			"Anchor on explicit trade-off framing, clear owners, and avoiding silent operational debt.",
		},
	}
	for bp in base_prompts {
		if q_ord >= 5 {
			break
		}
		append(&items, model.Prep_Item{
			profile_id = profile_id,
			role_id    = role.id,
			kind       = .Question,
			prompt     = strings.clone(bp[0], allocator),
			hint       = strings.clone(bp[1], allocator),
			source     = strings.clone("JD Analysis", allocator),
			sort_order = q_ord,
		})
		q_ord += 1
	}

	gaps := analyze_skill_gaps(role, resume_text, notes, allocator)
	for g in gaps {
		g_item := g
		g_item.profile_id = profile_id
		g_item.role_id = role.id
		append(&items, g_item)
	}
	delete(gaps, allocator)

	return Prep_Research_Outcome{
		profile_id            = profile_id,
		role_id               = role.id,
		items                 = items[:],
		online_signals_count  = len(snips),
		used_offline_fallback = !online_ok,
	}
}
