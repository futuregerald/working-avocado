package model

import "core:strings"
import "core:testing"

@(test)
test_filter_and_sort_roles :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	roles := [4]Role{
		{id = 1, company = "Northstar Cloud", title = "Director, Runtime", work_mode = .Remote, fit_score = 94, fit_tier = .Solid_Fit, age_days = 2, pay_max_k = 365, stage = .Up_Next},
		{id = 2, company = "Briar Compute", title = "SEM Core", work_mode = .Hybrid, fit_score = 88, fit_tier = .Solid_Fit, age_days = 5, pay_max_k = 305, stage = .Applied},
		{id = 3, company = "Solstice Data", title = "Director, Analytics", work_mode = .Remote, fit_score = 78, fit_tier = .Stretch, age_days = 6, pay_max_k = 310, stage = .Up_Next},
		{id = 4, company = "Vela Systems", title = "Director, Dev Platform", work_mode = .Remote, fit_score = 93, fit_tier = .Solid_Fit, age_days = 3, pay_max_k = 325, stage = .Offer},
	}

	all_best := filter_and_sort_roles(roles[:], Role_Filter{sort = .Best_Match})
	testing.expect_value(t, len(all_best), 4)
	testing.expect_value(t, roles[all_best[0]].id, i64(1))
	testing.expect_value(t, roles[all_best[1]].id, i64(4))
	testing.expect_value(t, roles[all_best[2]].id, i64(2))
	testing.expect_value(t, roles[all_best[3]].id, i64(3))

	stretch := filter_and_sort_roles(roles[:], Role_Filter{fit = .Stretch})
	testing.expect_value(t, len(stretch), 1)
	testing.expect_value(t, roles[stretch[0]].id, i64(3))

	hybrid := filter_and_sort_roles(roles[:], Role_Filter{work_mode = .Hybrid})
	testing.expect_value(t, len(hybrid), 1)
	testing.expect_value(t, roles[hybrid[0]].id, i64(2))

	recent_3 := filter_and_sort_roles(roles[:], Role_Filter{recency = .Days_3, sort = .Newest})
	testing.expect_value(t, len(recent_3), 2)
	testing.expect_value(t, roles[recent_3[0]].id, i64(1))
	testing.expect_value(t, roles[recent_3[1]].id, i64(4))

	recent_7 := filter_and_sort_roles(roles[:], Role_Filter{recency = .Days_7})
	testing.expect_value(t, len(recent_7), 4)

	only_offer := filter_and_sort_roles(roles[:], Role_Filter{stage = Stage.Offer})
	testing.expect_value(t, len(only_offer), 1)
	testing.expect_value(t, roles[only_offer[0]].id, i64(4))

	board_ignore := filter_and_sort_roles(roles[:], Role_Filter{stage = Stage.Offer}, ignore_stage_filter = true)
	testing.expect_value(t, len(board_ignore), 4)

	by_pay := filter_and_sort_roles(roles[:], Role_Filter{sort = .Highest_Pay})
	testing.expect_value(t, roles[by_pay[0]].id, i64(1))
	testing.expect_value(t, roles[by_pay[1]].id, i64(4))
	testing.expect_value(t, roles[by_pay[2]].id, i64(3))

	by_az := filter_and_sort_roles(roles[:], Role_Filter{sort = .Company_AZ})
	testing.expect_value(t, roles[by_az[0]].company, "Briar Compute")
	testing.expect_value(t, roles[by_az[1]].company, "Northstar Cloud")
	testing.expect_value(t, roles[by_az[2]].company, "Solstice Data")
	testing.expect_value(t, roles[by_az[3]].company, "Vela Systems")

	by_stage := filter_and_sort_roles(roles[:], Role_Filter{sort = .Stage})
	testing.expect_value(t, roles[by_stage[0]].stage, Stage.Up_Next)
	testing.expect_value(t, roles[by_stage[2]].stage, Stage.Applied)
	testing.expect_value(t, roles[by_stage[3]].stage, Stage.Offer)

	q_match := filter_and_sort_roles(roles[:], Role_Filter{search = "VELA"})
	testing.expect_value(t, len(q_match), 1)
	testing.expect_value(t, roles[q_match[0]].id, i64(4))
}

@(test)
test_stage_counts_and_offer_math :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	roles := [5]Role{
		{id = 1, stage = .Up_Next, age_days = 1},
		{id = 2, stage = .Up_Next, age_days = 6},
		{id = 3, stage = .Applied, age_days = 2},
		{id = 4, stage = .Interviewing, age_days = 2},
		{id = 5, stage = .Offer, age_days = 3},
	}
	c := compute_stage_counts(roles[:])
	testing.expect_value(t, c.total, 5)
	testing.expect_value(t, c.up_next, 2)
	testing.expect_value(t, c.fresh_up_next, 1)
	testing.expect_value(t, c.applied, 1)
	testing.expect_value(t, c.interviewing, 1)
	testing.expect_value(t, c.offer, 1)

	off := Offer_Details{base_salary = 295000, annual_bonus = 30000, sign_on = 25000}
	testing.expect_value(t, offer_total_annual_cash(off), i64(325000))
	testing.expect_value(t, offer_first_year_cash(off), i64(350000))
	testing.expect_value(t, format_usd(325000), "$325,000")
	testing.expect_value(t, format_usd(0), "$0")
	testing.expect_value(t, format_usd(-50), "$0")

	m1 := make_monogram("Devon Park")
	defer delete(m1)
	testing.expect_value(t, m1, "DP")

	m2 := make_monogram("Sam")
	defer delete(m2)
	testing.expect_value(t, m2, "SA")

	m3 := make_monogram("   ")
	defer delete(m3)
	testing.expect_value(t, m3, "WA")
}

@(test)
test_demo_seed_fixtures_privacy_and_validity :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	profiles := demo_seed_profiles()
	testing.expect_value(t, len(profiles), 2)
	testing.expect_value(t, len(profiles[0].roles), 6)
	testing.expect_value(t, len(profiles[1].roles), 3)

	for p in profiles {
		testing.expect(t, strings.has_suffix(p.email, "@example.com"))
		quotes := morning_quotes_for_profile(p.slug)
		testing.expect(t, len(quotes) >= 3)
		for r in p.roles {
			testing.expect(t, strings.has_prefix(r.apply_url, "https://"))
			for n in r.notes {
				testing.expect(t, !n.ai_learn)
			}
			for v in r.vault {
				testing.expect(t, !v.ai_learn)
			}
		}
	}
}

@(test)
test_wildcard_blocklist_matching :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	testing.expect(t, wildcard_match_ci("*.staffing.com", "jobs.STAFFING.com"))
	testing.expect(t, !wildcard_match_ci("*.staffing.com", "staffing.com"))
	testing.expect(t, wildcard_match_ci("*Recruiting*", "Apex Recruiting Group"))
	testing.expect(t, wildcard_match_ci("Acme*", "acme cloud"))
	testing.expect(t, wildcard_match_ci("BadCo", "  BadCo  "))
	testing.expect(t, wildcard_match_ci("Bad*", "  BadCo LLC "))
	testing.expect(t, wildcard_match_ci("*Intern*", "Software Engineering Intern"))
	testing.expect(t, wildcard_match_ci("A?me", "Acme"))
	testing.expect(t, !wildcard_match_ci("A?me", "Accme"))
	testing.expect(t, !wildcard_match_ci("", "anything"))

	host := extract_url_host_lower("https://Jobs.Staffing.COM:443/openings/123?utm_source=x")
	testing.expect_value(t, host, "jobs.staffing.com")

	rules := [5]Blocklist_Rule{
		{id = 1, scope = .Domain, pattern = "*.staffing.com", enabled = true},
		{id = 2, scope = .Company, pattern = "*Recruiting*", enabled = true},
		{id = 3, scope = .Title, pattern = "*Intern*", enabled = true},
		{id = 4, scope = .Any, pattern = "BlockedCo*", enabled = true},
		{id = 5, scope = .Company, pattern = "AllowedCo", enabled = false},
	}

	b1, m1 := role_matches_blocklist("NormalCo", "Director", "https://jobs.staffing.com/1", rules[:])
	testing.expect(t, b1)
	testing.expect_value(t, m1, "*.staffing.com")

	b2, m2 := role_matches_blocklist("Elite Recruiting LLC", "VP Eng", "https://example.com/1", rules[:])
	testing.expect(t, b2)
	testing.expect_value(t, m2, "*Recruiting*")

	b3, m3 := role_matches_blocklist("GoodCo", "Engineering Intern", "https://good.example.com/1", rules[:])
	testing.expect(t, b3)
	testing.expect_value(t, m3, "*Intern*")

	b4, m4 := role_matches_blocklist("BlockedCo Labs", "Staff Eng", "https://example.com/2", rules[:])
	testing.expect(t, b4)
	testing.expect_value(t, m4, "BlockedCo*")

	b5, _ := role_matches_blocklist("AllowedCo", "Director of Engineering", "https://allowed.example.com/1", rules[:])
	testing.expect(t, !b5)
}

@(test)
test_app_version_display :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	testing.expect(t, len(APP_VERSION) > 0)
	testing.expect(t, len(APP_BUILD_SHA) > 0)
	disp := app_version_display(context.temp_allocator)
	testing.expect(t, strings.has_prefix(disp, "v"))
	testing.expect(t, strings.contains(disp, APP_VERSION))
	cli := app_version_cli_line(context.temp_allocator)
	testing.expect(t, strings.has_prefix(cli, "Working Avocado v"))
	testing.expect(t, strings.contains(cli, APP_VERSION))
}

@(test)
test_equity_and_target_floor_parsing_and_twelve_quotes :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	eq1, ok1 := parse_annualized_equity_usd("$400k")
	testing.expect(t, ok1)
	testing.expect_value(t, eq1, i64(100_000))

	eq2, ok2 := parse_annualized_equity_usd("$400,000")
	testing.expect(t, ok2)
	testing.expect_value(t, eq2, i64(100_000))

	eq3, ok3 := parse_annualized_equity_usd("400000")
	testing.expect(t, ok3)
	testing.expect_value(t, eq3, i64(100_000))

	eq4, ok4 := parse_annualized_equity_usd("0.18% (~$110k/yr est.)")
	testing.expect(t, ok4)
	testing.expect_value(t, eq4, i64(110_000))

	eq5, ok5 := parse_annualized_equity_usd("$1.2M over 4 yr")
	testing.expect(t, ok5)
	testing.expect_value(t, eq5, i64(300_000))

	eq6, ok6 := parse_annualized_equity_usd("0.18% equity (4 yr vest)")
	testing.expect(t, !ok6)
	testing.expect_value(t, eq6, i64(0))

	eq7, ok7 := parse_annualized_equity_usd("Cash-focused")
	testing.expect(t, !ok7)
	testing.expect_value(t, eq7, i64(0))

	eq8, ok8 := parse_annualized_equity_usd("$999999999999999999M")
	testing.expect(t, !ok8)
	testing.expect_value(t, eq8, i64(0))

	eq9, ok9 := parse_annualized_equity_usd("999999999999999999999999999999")
	testing.expect(t, !ok9)
	testing.expect_value(t, eq9, i64(0))

	eq10, ok10 := parse_annualized_equity_usd("$1.12345678912345k")
	testing.expect(t, ok10)
	testing.expect_value(t, eq10, i64(280))

	testing.expect(t, equity_string_is_annual("0.18% (~$110k/yr est.)"))
	testing.expect(t, !equity_string_is_annual("$400k over 4 yr"))

	f1, fok1 := parse_target_floor_usd("$260k+")
	testing.expect(t, fok1)
	testing.expect_value(t, f1, i64(260_000))

	f2, fok2 := parse_target_floor_usd("$140,000")
	testing.expect(t, fok2)
	testing.expect_value(t, f2, i64(140_000))

	f3, fok3 := parse_target_floor_usd("280k")
	testing.expect(t, fok3)
	testing.expect_value(t, f3, i64(280_000))

	_, fok4 := parse_target_floor_usd("Flexible")
	testing.expect(t, !fok4)

	testing.expect_value(t, len(morning_quotes_for_profile("devon")), 12)
	testing.expect_value(t, len(morning_quotes_for_profile("maya")), 12)
	testing.expect_value(t, len(morning_quotes_for_profile("other")), 12)
	for q in morning_quotes_for_profile("devon") {
		testing.expect(t, len(strings.trim_space(q)) > 0)
	}
}
