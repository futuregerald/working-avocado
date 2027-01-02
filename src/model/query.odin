package model

import "core:slice"
import "core:strings"

@(private="file")
contains_ci :: proc(haystack: string, needle_lower: string) -> bool {
	if len(needle_lower) == 0 {
		return true
	}
	if len(haystack) < len(needle_lower) {
		return false
	}
	hl := strings.to_lower(haystack, context.temp_allocator)
	return strings.contains(hl, needle_lower)
}

@(private="file")
role_matches_filter :: proc(r: Role, f: Role_Filter, q_lower: string, ignore_stage_filter: bool) -> bool {
	if r.is_archived {
		return false
	}
	switch f.fit {
	case .All:
	case .Solid_Fit:
		if r.fit_tier != .Solid_Fit {
			return false
		}
	case .Stretch:
		if r.fit_tier != .Stretch {
			return false
		}
	}

	switch f.work_mode {
	case .Any:
	case .Remote:
		if r.work_mode != .Remote {
			return false
		}
	case .Hybrid:
		if r.work_mode != .Hybrid {
			return false
		}
	}

	switch f.recency {
	case .Any:
	case .Days_3:
		if r.age_days > 3 {
			return false
		}
	case .Days_7:
		if r.age_days > 7 {
			return false
		}
	}

	if !ignore_stage_filter {
		if st, has_st := f.stage.?; has_st {
			if r.stage != st {
				return false
			}
		}
	}

	if len(q_lower) > 0 {
		matched := contains_ci(r.company, q_lower) ||
			contains_ci(r.title, q_lower) ||
			contains_ci(r.location, q_lower) ||
			contains_ci(r.why_fits, q_lower) ||
			contains_ci(r.vibe_text, q_lower) ||
			contains_ci(r.full_jd_mandate, q_lower)
		if !matched {
			return false
		}
	}

	return true
}

filter_and_sort_roles :: proc(
	roles: []Role,
	f: Role_Filter,
	ignore_stage_filter := false,
	allocator := context.temp_allocator,
) -> []int {
	if len(roles) == 0 {
		return nil
	}
	trimmed_q := strings.trim_space(f.search)
	q_lower := strings.to_lower(trimmed_q, context.temp_allocator) if len(trimmed_q) > 0 else ""

	out := make([dynamic]int, 0, len(roles), allocator)
	for r, idx in roles {
		if role_matches_filter(r, f, q_lower, ignore_stage_filter) {
			append(&out, idx)
		}
	}
	if len(out) <= 1 {
		return out[:]
	}

	Sort_Ctx :: struct {
		roles: []Role,
		sort:  Sort_By,
	}
	ctx := Sort_Ctx{roles = roles, sort = f.sort}
	context.user_ptr = &ctx
	slice.sort_by(out[:], proc(ia, ib: int) -> bool {
		c := cast(^Sort_Ctx)context.user_ptr
		a := c.roles[ia]
		b := c.roles[ib]
		switch c.sort {
		case .Best_Match:
			if a.fit_score != b.fit_score {
				return a.fit_score > b.fit_score
			}
		case .Newest:
			if a.age_days != b.age_days {
				return a.age_days < b.age_days
			}
			if a.fit_score != b.fit_score {
				return a.fit_score > b.fit_score
			}
		case .Highest_Pay:
			if a.pay_max_k != b.pay_max_k {
				return a.pay_max_k > b.pay_max_k
			}
			if a.fit_score != b.fit_score {
				return a.fit_score > b.fit_score
			}
		case .Company_AZ:
			la := strings.to_lower(a.company, context.temp_allocator)
			lb := strings.to_lower(b.company, context.temp_allocator)
			if la != lb {
				return la < lb
			}
		case .Stage:
			sa := stage_order(a.stage)
			sb := stage_order(b.stage)
			if sa != sb {
				return sa < sb
			}
			if a.fit_score != b.fit_score {
				return a.fit_score > b.fit_score
			}
		}
		return a.id < b.id
	})
	context.user_ptr = nil

	return out[:]
}

compute_stage_counts :: proc(roles: []Role) -> Stage_Counts {
	counts := Stage_Counts{}
	for r in roles {
		if r.is_archived {
			continue
		}
		counts.total += 1
		switch r.stage {
		case .Up_Next:
			counts.up_next += 1
			if r.age_days <= 4 {
				counts.fresh_up_next += 1
			}
		case .Applied:
			counts.applied += 1
		case .Interviewing:
			counts.interviewing += 1
		case .Offer:
			counts.offer += 1
		}
	}
	return counts
}

@(private="file")
DEVON_QUOTES := [12]string{
	"One unhurried conversation beats fifty open tabs.",
	"Good roles take a minute to ripen. Start with the one that feels right.",
	"Closing 14 tabs counts as progress.",
	"You do not have to answer every recruiter ping before coffee.",
	"The right team values how you think before they ever ask for a slide deck.",
	"A calm follow-up beats a frantic midnight application.",
	"Three strong roles on the counter beat thirty noise listings.",
	"Read the mandate twice; skip the buzzwords once.",
	"Protect your afternoon - step away once your top pick is sent.",
	"Good negotiation starts with knowing your floor before the call.",
	"A polite pass clears space for the role you actually want.",
	"Steady beats frantic every single week of a search.",
}

@(private="file")
MAYA_QUOTES := [12]string{
	"Take it easy today - one thoughtful note beats twenty rushed clicks.",
	"Good roles take a minute to ripen. Start with the one that feels right.",
	"Closing 14 tabs counts as progress.",
	"You do not have to answer every recruiter ping before coffee.",
	"Great executive teams look for calm judgment, and your track record proves it.",
	"You do not have to chase every listing. Focus on the teams that respect your craft.",
	"One clear paragraph in a cover letter does more than a page of filler.",
	"Preparation feels lighter when you practice one question at a time.",
	"Keep your private notes honest; future you will thank you before final rounds.",
	"An unhurried offer review catches details a quick yes misses.",
	"A quiet morning desk is half the work of a good search.",
	"Quality conversations compound faster than high-volume clicks.",
}

@(private="file")
UNIVERSAL_QUOTES := [12]string{
	"One calm, well-prepared conversation beats fifty rushed applications.",
	"Good roles take a minute to ripen. Start with the one that feels right.",
	"Closing 14 tabs counts as progress.",
	"You do not have to answer every recruiter ping before coffee.",
	"Protect your focus today - review the handful of roles that genuinely fit.",
	"Read the real work behind the title before spending an hour tailoring.",
	"One honest question in an interview reveals more than ten rehearsed answers.",
	"A clear salary floor keeps every later call grounded.",
	"Passing on a mismatch is still forward motion.",
	"Draft when your head is clear, send when the note sounds like you.",
	"Keep your search on one calm desk instead of twelve scattered sheets.",
	"Good work takes a minute to land - move at a steady, deliberate pace.",
}

morning_quotes_for_profile :: proc(slug: string) -> []string {
	switch slug {
	case "devon": return DEVON_QUOTES[:]
	case "maya":  return MAYA_QUOTES[:]
	case:         return UNIVERSAL_QUOTES[:]
	}
}
