package hunt

import "core:strings"
import "core:testing"
import "../model"

@(test)
test_scoring_industry_agnostic_solid_fit_and_stretch :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	eng_resume := "Engineering Director leading distributed platform teams, Kubernetes schedulers, cloud reliability, and developer tooling at scale."
	eng_taste := model.Profile_Taste{
		target_titles        = "Engineering Director, VP Platform",
		target_keywords      = "distributed, platform, reliability, kubernetes",
		avoid_keywords       = "crypto, gambling",
		preferred_industries = "devtools, cloud",
		avoided_industries   = "gambling",
		preferred_work_mode  = .Remote,
		min_comp_k           = 260,
	}

	eng_solid := model.Role{
		company                  = "Northstar Cloud",
		title                    = "Engineering Director, Platform",
		work_mode                = .Remote,
		pay_max_k                = 310,
		full_jd_mandate          = "Lead distributed platform and Kubernetes reliability teams building cloud devtools.",
		full_jd_requirements     = "Experience leading distributed platform reliability engineering.",
		vibe_source              = "Public engineering blog",
		vibe_text                = "Written RFC culture with transparent architecture docs.",
	}
	res_eng := score_role(eng_solid, eng_resume, "Engineering Director", eng_taste)
	defer destroy_role_score_result(&res_eng)
	testing.expect(t, res_eng.fit_score >= 80)
	testing.expect_value(t, res_eng.fit_tier, model.Fit_Tier.Solid_Fit)
	testing.expect(t, len(res_eng.fit_summary) > 0)

	ops_resume := "Clinical Operations Lead overseeing patient scheduling workflows, regulatory compliance audits, ambulatory clinic staffing, and EHR rollouts."
	ops_taste := model.Profile_Taste{
		target_titles        = "Clinical Operations Lead, Director Clinical Operations",
		target_keywords      = "clinical, regulatory, scheduling, ambulatory",
		preferred_industries = "healthcare, clinics",
		preferred_work_mode  = .Remote,
		min_comp_k           = 150,
	}
	ops_solid := model.Role{
		company              = "Harbor Health",
		title                = "Director Clinical Operations",
		work_mode            = .Remote,
		pay_max_k            = 185,
		full_jd_mandate      = "Lead ambulatory clinical operations, scheduling workflows, and regulatory audits across healthcare clinics.",
		vibe_source          = "Glassdoor and team handbook",
		vibe_text            = "Calm remote clinical operations team.",
	}
	res_ops := score_role(ops_solid, ops_resume, "Clinical Operations Lead", ops_taste)
	defer destroy_role_score_result(&res_ops)
	testing.expect(t, res_ops.fit_score >= 80)
	testing.expect_value(t, res_ops.fit_tier, model.Fit_Tier.Solid_Fit)

	unverified := eng_solid
	unverified.vibe_source = ""
	unverified.vibe_text = ""
	res_unv := score_role(unverified, eng_resume, "Engineering Director", eng_taste)
	defer destroy_role_score_result(&res_unv)
	testing.expect(t, res_unv.fit_score <= 84)
	testing.expect(t, strings.contains(res_unv.company_vibe_signals, UNVERIFIED_VIBE_TEXT))

	unverified_rescore := unverified
	unverified_rescore.vibe_text = res_unv.company_vibe_signals
	res_unv2 := score_role(unverified_rescore, eng_resume, "Engineering Director", eng_taste)
	defer destroy_role_score_result(&res_unv2)
	testing.expect(t, res_unv2.fit_score <= 84)

	stretch_role := model.Role{
		company         = "CasinoNet",
		title           = "Onsite Crypto Manager",
		work_mode       = .Onsite,
		pay_max_k       = 190,
		full_jd_mandate = "Manage onsite gambling and crypto trading floor.",
		vibe_source     = "News",
		vibe_text       = "High turnover.",
	}
	res_st := score_role(stretch_role, eng_resume, "Engineering Director", eng_taste)
	defer destroy_role_score_result(&res_st)
	testing.expect_value(t, res_st.fit_tier, model.Fit_Tier.Stretch)
	testing.expect(t, len(res_st.stretch_reason) > 0)

	stuffed := eng_solid
	stuffed.full_jd_mandate = strings.repeat("platform distributed kubernetes reliability ", 100, context.temp_allocator)
	res_stuffed := score_role(stuffed, eng_resume, "Engineering Director", eng_taste)
	defer destroy_role_score_result(&res_stuffed)
	testing.expect(t, res_stuffed.fit_score <= res_eng.fit_score + 2)
}

@(test)
test_taste_feedback_resume_hash_and_opt_in_learning :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	resume_v1 := "Staff Frontend Engineer specializing in React design systems and accessibility."
	resume_v2 := "Principal Rust Compiler Engineer specializing in LLVM backends and WebAssembly runtimes."

	h1 := compute_resume_hash(resume_v1)
	h2 := compute_resume_hash(resume_v2)
	testing.expect(t, len(h1) == 64)
	testing.expect(t, h1 != h2)
	testing.expect_value(t, compute_resume_hash("   "), "")

	base := model.Profile_Taste{
		target_titles       = "Principal Engineer",
		preferred_work_mode = .Remote,
		min_comp_k          = 220,
		resume_hash         = h1,
	}
	fb := [2]model.Feedback_Signal{
		{
			role_id = 1,
			company = "WasmForge",
			title   = "Principal WebAssembly Runtime Engineer",
			why_fits = "Compiler telemetry and sandbox performance",
			kind    = .Like,
			reason  = "Love compiler work",
		},
		{
			role_id = 2,
			company = "AdTrack",
			title   = "Adtech Bidding Lead",
			why_fits = "Programmatic adtech auctions",
			kind    = .Pass,
			reason  = "Avoid adtech",
		},
	}
	opted := [1]string{"Excited about deterministic sandbox compilers"}

	taste_v2, changed := rebuild_taste_profile(base, resume_v2, "Principal Rust Engineer", fb[:], opted[:])
	defer model.destroy_profile_taste(&taste_v2)
	testing.expect(t, changed)
	testing.expect_value(t, taste_v2.resume_hash, h2)
	testing.expect(t, strings.contains(taste_v2.learned_boosts, "compiler") || strings.contains(taste_v2.learned_boosts, "sandbox"))
	testing.expect(t, strings.contains(taste_v2.learned_penalties, "adtech"))

	_, changed_again := rebuild_taste_profile(taste_v2, resume_v2, "Principal Rust Engineer", fb[:], opted[:], context.temp_allocator)
	testing.expect(t, !changed_again)

	wasm_role := model.Role{
		company         = "ByteRuntime",
		title           = "Principal WebAssembly Compiler Engineer",
		work_mode       = .Remote,
		pay_max_k       = 270,
		full_jd_mandate = "Build Rust LLVM WebAssembly sandbox compilers.",
		vibe_source     = "Blog",
		vibe_text       = "Strong engineering culture.",
	}
	ad_role := model.Role{
		company         = "AdBid",
		title           = "Principal Adtech Bidding Engineer",
		work_mode       = .Remote,
		pay_max_k       = 270,
		full_jd_mandate = "Build programmatic adtech bidding auctions.",
		vibe_source     = "Blog",
		vibe_text       = "Fast paced.",
	}

	r_wasm_base := score_role(wasm_role, resume_v1, "Frontend", base)
	defer destroy_role_score_result(&r_wasm_base)
	r_wasm_v2 := score_role(wasm_role, resume_v2, "Principal Rust Engineer", taste_v2)
	defer destroy_role_score_result(&r_wasm_v2)
	r_ad_v2 := score_role(ad_role, resume_v2, "Principal Rust Engineer", taste_v2)
	defer destroy_role_score_result(&r_ad_v2)

	testing.expect(t, r_wasm_v2.fit_score > r_wasm_base.fit_score)
	testing.expect(t, r_wasm_v2.fit_score > r_ad_v2.fit_score)

	summary := format_taste_summary_for_ai(taste_v2)
	testing.expect(t, strings.contains(summary, "Principal Engineer"))
	testing.expect(t, !strings.contains(summary, "PRIVATE_CANARY"))
}
