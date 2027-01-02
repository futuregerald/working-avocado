package wa_sync

import "core:strings"
import "core:testing"
import "../model"

@(private="file")
free_csv_imports :: proc(entries: []model.CSV_Role_Import) {
	for i in 0 ..< len(entries) {
		model.destroy_csv_role_import(&entries[i])
	}
	delete(entries)
}

@(test)
test_csv_formula_injection_neutralization :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	payloads := [?]string{
		"=cmd|' /C calc'!A0",
		"+2+3",
		"-10+20",
		"@SUM(A1)",
		"\t=1+1",
		"\r=1+1",
		"\n=1+1",
		"  =1+1",
		"\xEF\xBB\xBF=1+1",
		"\xEF\xBB\xBF\xEF\xBB\xBF=1+1",
		"\x0B=1+1",
		"\x0C=1+1",
	}
	for p in payloads {
		san := sanitize_csv_cell(p, context.temp_allocator)
		testing.expectf(t, strings.has_prefix(san, "'"), "expected formula payload %q to be prefixed with apostrophe, got %q", p, san)
	}

	safe := sanitize_csv_cell("Northstar Cloud", context.temp_allocator)
	testing.expect_value(t, safe, "Northstar Cloud")
}

@(test)
test_csv_rfc4180_export_and_import_roundtrip :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	roles := [1]model.Role{
		{
			id           = 10,
			company      = `Northstar, "Cloud" Inc.`,
			title        = "Director of Engineering\nRuntime Platform",
			comp_display = "$310k-$365k",
			pay_max_k    = 365,
			fit_score    = 94,
			fit_tier     = .Solid_Fit,
			stage        = .Interviewing,
			work_mode    = .Remote,
			location     = "100% Remote (US)",
			source       = "Ashby",
			apply_url    = "https://jobs.ashbyhq.com/northstar/1?utm_source=feed",
			age_label    = "2d ago",
			age_days     = 2,
			feedback     = .Like,
			why_fits     = "=HYPERLINK(\"http://evil\") strong match",
		},
	}
	notes_slice := [1]model.Role_Note{
		{role_id = 10, body = "Spoke with VP, \"great\" fit\nFollow up Friday", ai_learn = true},
	}
	notes_map := make(map[i64][]model.Role_Note, 2, context.temp_allocator)
	notes_map[10] = notes_slice[:]

	csv_str := export_roles_csv(roles[:], notes_map, context.allocator)
	defer delete(csv_str)

	testing.expect(t, strings.contains(csv_str, `"'=HYPERLINK`))

	crlf, _ := strings.replace_all(csv_str, "\n", "\r\n", context.temp_allocator)
	bom_csv := strings.concatenate([]string{"\xEF\xBB\xBF", crlf}, context.temp_allocator)
	entries, skipped, err_msg, ok := parse_csv_roles(bom_csv, context.allocator)
	defer free_csv_imports(entries)
	defer if len(err_msg) > 0 { delete(err_msg) }

	testing.expectf(t, ok, "parse_csv_roles failed: %s", err_msg)
	testing.expect_value(t, skipped, 0)
	testing.expect_value(t, len(entries), 1)
	testing.expect_value(t, entries[0].role.company, `Northstar, "Cloud" Inc.`)
	testing.expect_value(t, entries[0].role.title, "Director of Engineering\nRuntime Platform")
	testing.expect_value(t, entries[0].role.pay_max_k, 365)
	testing.expect_value(t, entries[0].role.fit_score, 94)
	testing.expect_value(t, entries[0].role.stage, model.Stage.Interviewing)
	testing.expect_value(t, entries[0].role.apply_url, "https://jobs.ashbyhq.com/northstar/1")
	testing.expect(t, strings.contains(entries[0].note_body, `Spoke with VP, "great" fit`))
}

@(test)
test_csv_future_job_search_row4_sheet_layout_and_url_guard :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	sheet_csv := `,Working Avocado Job Tracker Banner,,,,,,,,,,,,,
,Updated 2026-12-29,,,,,,,,,,,,,
,,,,,,,,,,,,,,
,Company,Role,Role Tier,Application Status,Work Arrangement,Compensation,Discovery Source,Job Posting URL,Date Added,Key Alignment / Fit Notes,Personal Notes
,Acme Cloud,VP of Platform,REACH,Not Applied,"100% Remote (US East)","$280k–$320k",Ashby,"[Apply](https://jobs.ashbyhq.com/acme/123?utm_source=x)",3d ago,"Strong distributed systems match","Private note stays off by default"
,BadURL Co,Director,Target,Rejected,Hybrid (NYC),"$290k",Lever,"javascript:alert(1)",5d ago,"Good","Closed out"
,BadUser Co,Director,Target,Applied,Remote,"$300k",Lever,"https://user@example.com/job",1d ago,"",""
,BadSlash Co,Director,Target,Applied,Remote,"$300k",Lever,"https://evil.example\bad",1d ago,"",""
`
	entries, skipped, err_msg, ok := parse_csv_roles(sheet_csv, context.allocator)
	defer free_csv_imports(entries)
	defer if len(err_msg) > 0 { delete(err_msg) }

	testing.expectf(t, ok, "sheet_csv parse failed: %s", err_msg)
	testing.expect_value(t, skipped, 0)
	testing.expect_value(t, len(entries), 4)

	e0 := entries[0]
	testing.expect_value(t, e0.role.company, "Acme Cloud")
	testing.expect_value(t, e0.role.title, "VP of Platform")
	testing.expect_value(t, e0.role.fit_tier, model.Fit_Tier.Stretch)
	testing.expect_value(t, e0.role.stage, model.Stage.Up_Next)
	testing.expect_value(t, e0.role.work_mode, model.Work_Mode.Remote)
	testing.expect_value(t, e0.role.location, "100% Remote (US East)")
	testing.expect_value(t, e0.role.pay_max_k, 320)
	testing.expect_value(t, e0.role.age_days, 3)
	testing.expect_value(t, e0.role.apply_url, "https://jobs.ashbyhq.com/acme/123")
	testing.expect_value(t, e0.note_body, "Private note stays off by default")

	e1 := entries[1]
	testing.expect_value(t, e1.role.is_archived, true)
	testing.expect_value(t, e1.role.apply_url, "")
	testing.expect_value(t, e1.role.work_mode, model.Work_Mode.Hybrid)

	testing.expect_value(t, entries[2].role.apply_url, "")
	testing.expect_value(t, entries[3].role.apply_url, "")

	age_csv := `Company,Title,Date Added
A Co,Role A,yesterday
B Co,Role B,30m ago
C Co,Role C,5h ago
D Co,Role D,2mo ago
E Co,Role E,2w ago
F Co,Role F,2026-12-27
`
	age_entries, _, age_err, age_ok := parse_csv_roles(age_csv, context.allocator)
	defer free_csv_imports(age_entries)
	defer if len(age_err) > 0 { delete(age_err) }
	testing.expectf(t, age_ok, "age_csv parse failed: %s", age_err)
	testing.expect_value(t, len(age_entries), 6)
	testing.expect_value(t, age_entries[0].role.age_days, 1)
	testing.expect_value(t, age_entries[1].role.age_days, 0)
	testing.expect_value(t, age_entries[2].role.age_days, 0)
	testing.expect_value(t, age_entries[3].role.age_days, 60)
	testing.expect_value(t, age_entries[4].role.age_days, 14)
	testing.expect(t, age_entries[5].role.age_days < 365)
}

@(test)
test_workspace_json_roundtrip_and_security_rejections :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	notes := [1]model.Role_Note{{id = 1, body = "Note with \"quotes\"\nand newline", ai_learn = true, created_at = "Today"}}
	vault := [1]model.Offer_Vault_Item{{id = 2, kind = .File, title = "Offer.pdf", category = "Offer", file_path = "~/Documents/Offer.pdf", content = "Base 300k", ai_learn = true, created_at = "Today"}}
	preps := [1]model.Prep_Item{{id = 3, kind = .Question, prompt = "Scale story?", hint = "Use metrics", user_notes = "Drafted", source = "HN Discussion", done = true, sort_order = 1}}
	roles := [1]model.Role_Snapshot_Entry{
		{
			role = model.Role{
				id           = 5,
				company      = "Northstar",
				title        = "Director Runtime",
				comp_display = "$310k-$365k",
				pay_max_k    = 365,
				work_mode    = .Remote,
				fit_score    = 94,
				fit_tier     = .Solid_Fit,
				stage        = .Offer,
				apply_url    = "https://jobs.ashbyhq.com/northstar/1",
				is_stale     = true,
				stale_reason = "HTTP 404",
				is_archived  = true,
			},
			notes            = notes[:],
			cover_letter     = model.Cover_Letter{body = "Dear Northstar", saved = true},
			has_cover_letter = true,
			offer            = model.Offer_Details{base_salary = 310000, annual_bonus = 30000, sign_on = 25000, equity = "0.2%", notes = "Flexible start"},
			has_offer        = true,
			vault_items      = vault[:],
			prep_items       = preps[:],
		},
	}
	resumes := [1]model.Resume_Record{{label = "Primary", mode = .Paste, file_path = "~/Docs/res.pdf", body_text = "Go Kubernetes", is_primary = true}}
	sources := [1]model.Job_Source{{kind = .Ashby, slug_or_url = "northstar", label = "Northstar", enabled = true}}
	snap := model.Workspace_Snapshot{
		schema_version = 3,
		exported_at    = "2026-12-29T10:30:00Z",
		profile        = model.Profile{slug = "devon", display_name = "Devon Park", first_name = "Devon", monogram = "DP", subtitle = "Eng Director"},
		resumes        = resumes[:],
		job_sources    = sources[:],
		taste          = model.Profile_Taste{target_titles = "Director", preferred_work_mode = .Remote, min_comp_k = 260, learned_boosts = "platform:4"},
		has_taste      = true,
		roles          = roles[:],
	}

	encoded, eok := encode_workspace_json(snap, context.allocator)
	testing.expect(t, eok && len(encoded) > 0)
	defer delete(encoded)

	decoded, derr, dok := decode_workspace_json(encoded, context.allocator)
	defer model.destroy_workspace_snapshot(&decoded)
	defer if len(derr) > 0 { delete(derr) }

	testing.expectf(t, dok, "decode_workspace_json failed: %s", derr)
	testing.expect_value(t, decoded.schema_version, 3)
	testing.expect_value(t, decoded.profile.display_name, "Devon Park")
	testing.expect_value(t, len(decoded.resumes), 1)
	testing.expect_value(t, decoded.resumes[0].body_text, "Go Kubernetes")
	testing.expect_value(t, len(decoded.job_sources), 1)
	testing.expect(t, decoded.has_taste)
	testing.expect_value(t, decoded.taste.min_comp_k, 260)
	testing.expect_value(t, len(decoded.roles), 1)
	testing.expect_value(t, decoded.roles[0].role.stale_reason, "HTTP 404")
	testing.expect_value(t, decoded.roles[0].role.is_archived, true)
	testing.expect_value(t, len(decoded.roles[0].notes), 1)
	testing.expect_value(t, decoded.roles[0].notes[0].ai_learn, true)
	testing.expect(t, decoded.roles[0].has_cover_letter)
	testing.expect(t, decoded.roles[0].has_offer)
	testing.expect_value(t, decoded.roles[0].offer.base_salary, i64(310000))
	testing.expect_value(t, len(decoded.roles[0].vault_items), 1)
	testing.expect_value(t, len(decoded.roles[0].prep_items), 1)
	testing.expect_value(t, decoded.roles[0].prep_items[0].source, "HN Discussion")
	testing.expect_value(t, decoded.roles[0].prep_items[0].done, true)

	bad_ver, bver_err, bver_ok := decode_workspace_json(`{"format":"wa_export_v99","schema_version":3}`, context.allocator)
	defer model.destroy_workspace_snapshot(&bad_ver)
	defer if len(bver_err) > 0 { delete(bver_err) }
	testing.expect(t, !bver_ok)

	bad_trav, btr_err, btr_ok := decode_workspace_json(`{"format":"wa_export_v1","schema_version":3,"resumes":[{"label":"Bad","mode":"file","file_path":"../../etc/passwd","body_text":"","is_primary":true}]}`, context.allocator)
	defer model.destroy_workspace_snapshot(&bad_trav)
	defer if len(btr_err) > 0 { delete(btr_err) }
	testing.expect(t, !btr_ok)

	bad_unc, bunc_err, bunc_ok := decode_workspace_json(`{"format":"wa_export_v1","schema_version":3,"resumes":[{"label":"UNC","mode":"file","file_path":"\\\\attacker\\share\\cv.pdf","body_text":"","is_primary":true}]}`, context.allocator)
	defer model.destroy_workspace_snapshot(&bad_unc)
	defer if len(bunc_err) > 0 { delete(bunc_err) }
	testing.expect(t, !bunc_ok)

	bad_src, bsrc_err, bsrc_ok := decode_workspace_json(`{"format":"wa_export_v1","schema_version":3,"job_sources":[{"kind":"careers_url","slug_or_url":"javascript:alert(1)","label":"Bad","enabled":true,"auto_discovered":false}]}`, context.allocator)
	defer model.destroy_workspace_snapshot(&bad_src)
	defer if len(bsrc_err) > 0 { delete(bsrc_err) }
	testing.expect(t, !bsrc_ok)

	sb_many: strings.Builder
	strings.builder_init_len_cap(&sb_many, 0, 2048, context.temp_allocator)
	strings.write_string(&sb_many, `{"format":"wa_export_v1","schema_version":3,"resumes":[`)
	for i in 0 ..< MAX_JSON_IMPORT_RESUMES + 1 {
		if i > 0 { strings.write_byte(&sb_many, ',') }
		strings.write_string(&sb_many, `{"label":"R","mode":"paste","file_path":"","body_text":"","is_primary":false}`)
	}
	strings.write_string(&sb_many, `]}`)
	bad_cap, bcap_err, bcap_ok := decode_workspace_json(strings.to_string(sb_many), context.allocator)
	defer model.destroy_workspace_snapshot(&bad_cap)
	defer if len(bcap_err) > 0 { delete(bcap_err) }
	testing.expect(t, !bcap_ok)

	bad_json, bjs_err, bjs_ok := decode_workspace_json(`{"format":"wa_export_v1", truncated`, context.allocator)
	defer model.destroy_workspace_snapshot(&bad_json)
	defer if len(bjs_err) > 0 { delete(bjs_err) }
	testing.expect(t, !bjs_ok)
}

@(test)
test_json_cover_letter_file_path_roundtrip_and_traversal_reject :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	bl := [1]model.Blocklist_Rule{{scope = .Domain, pattern = "*.staffing.com", note = "No agencies", enabled = true}}
	roles := [1]model.Role_Snapshot_Entry{
		{
			role = model.Role{company = "Northstar", title = "Director"},
			cover_letter = model.Cover_Letter{
				body      = "Dear Northstar team",
				file_path = "~/Documents/CoverLetter_Northstar.pdf",
				saved     = true,
			},
			has_cover_letter = true,
		},
	}
	snap := model.Workspace_Snapshot{
		schema_version  = 5,
		exported_at     = "2026-12-30T10:00:00Z",
		profile         = model.Profile{slug = "devon", display_name = "Devon Park", agent_instructions = "Remote preferred, product-led teams"},
		blocklist_rules = bl[:],
		roles           = roles[:],
	}

	encoded, eok := encode_workspace_json(snap, context.allocator)
	testing.expect(t, eok && len(encoded) > 0)
	defer delete(encoded)

	decoded, derr, dok := decode_workspace_json(encoded, context.allocator)
	defer model.destroy_workspace_snapshot(&decoded)
	defer if len(derr) > 0 { delete(derr) }
	testing.expectf(t, dok, "decode failed: %s", derr)
	testing.expect_value(t, decoded.profile.agent_instructions, "Remote preferred, product-led teams")
	testing.expect_value(t, len(decoded.blocklist_rules), 1)
	testing.expect_value(t, decoded.blocklist_rules[0].pattern, "*.staffing.com")
	testing.expect_value(t, decoded.roles[0].cover_letter.file_path, "~/Documents/CoverLetter_Northstar.pdf")

	bad_cl, bcl_err, bcl_ok := decode_workspace_json(`{"format":"wa_export_v1","schema_version":5,"roles":[{"company":"X","title":"Y","cover_letter":{"body":"hi","file_path":"../../etc/passwd","saved":true}}]}`, context.allocator)
	defer model.destroy_workspace_snapshot(&bad_cl)
	defer if len(bcl_err) > 0 { delete(bcl_err) }
	testing.expect(t, !bcl_ok)
}

@(test)
test_json_v6_profile_fields_roundtrip_and_path_traversal_reject :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	snap := model.Workspace_Snapshot{
		schema_version = 0,
		exported_at    = "2026-12-31T10:00:00Z",
		profile = model.Profile{
			slug                   = "devon",
			display_name           = "Devon Park",
			target_role            = "Director of Engineering",
			target_location        = "Remote (US)",
			target_min_comp        = "$260k+",
			base_cover_letter_path = "~/Documents/BaseLetter.pdf",
		},
	}

	encoded, eok := encode_workspace_json(snap, context.allocator)
	testing.expect(t, eok && len(encoded) > 0)
	defer delete(encoded)

	decoded, derr, dok := decode_workspace_json(encoded, context.allocator)
	defer model.destroy_workspace_snapshot(&decoded)
	defer if len(derr) > 0 { delete(derr) }
	testing.expectf(t, dok, "decode failed: %s", derr)
	testing.expect_value(t, decoded.schema_version, 7)
	testing.expect_value(t, decoded.profile.target_role, "Director of Engineering")
	testing.expect_value(t, decoded.profile.target_location, "Remote (US)")
	testing.expect_value(t, decoded.profile.target_min_comp, "$260k+")
	testing.expect_value(t, decoded.profile.base_cover_letter_path, "~/Documents/BaseLetter.pdf")

	bad_base, bb_err, bb_ok := decode_workspace_json(`{"format":"wa_export_v1","schema_version":6,"profile":{"slug":"a","base_cover_letter_path":"../../etc/shadow"}}`, context.allocator)
	defer model.destroy_workspace_snapshot(&bad_base)
	defer if len(bb_err) > 0 { delete(bb_err) }
	testing.expect(t, !bb_ok)

	long_role := strings.repeat("x", 300, context.temp_allocator)
	bad_len_json := strings.concatenate([]string{`{"format":"wa_export_v1","schema_version":6,"profile":{"slug":"a","target_role":"`, long_role, `"}}`}, context.temp_allocator)
	bad_len, bl_err, bl_ok := decode_workspace_json(bad_len_json, context.allocator)
	defer model.destroy_workspace_snapshot(&bad_len)
	defer if len(bl_err) > 0 { delete(bl_err) }
	testing.expect(t, !bl_ok)
}

@(test)
test_json_v7_discovery_memory_and_7ats_validation :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	srcs := [4]model.Job_Source{
		{kind = .SmartRecruiters, slug_or_url = "northstar-co", label = "Northstar SR", enabled = true},
		{kind = .Workable, slug_or_url = "cedar-labs", label = "Cedar Workable", enabled = true},
		{kind = .Recruitee, slug_or_url = "harbor-team", label = "Harbor Recruitee", enabled = true},
		{kind = .Pinpoint, slug_or_url = "meadow-hq", label = "Meadow Pinpoint", enabled = true},
	}
	leads := [1]model.Discovery_Lead{
		{
			lead_key            = "hn-2027-01",
			channel             = "hn",
			source              = "HN Who is Hiring",
			title               = "Jan 2027 Thread",
			url                 = "https://news.ycombinator.com/item?id=5555",
			summary             = "Reviewed remote listings",
			companies_mentioned = "Northstar, Cedar",
			checked_at          = "2027-01-01 12:00:00",
		},
	}
	mem_entries := [2]model.Discovery_Memory_Entry{
		{
			canonical_key = "https://meadow-hq.pinpointhq.com/postings/44",
			company       = "Meadow",
			title         = "Director Platform",
			url           = "https://meadow-hq.pinpointhq.com/postings/44",
			status        = .Held_Reach,
			reason        = "Review next week",
			recheck_after = "2027-01-15 12:00:00",
			evaluated_at  = "2027-01-01 12:00:00",
			created_at    = "2027-01-01 10:00:00",
		},
		{
			canonical_key = "cedar|vp eng",
			company       = "Cedar",
			title         = "VP Eng",
			url           = "",
			status        = .Closed,
			reason        = "HTTP 404",
			recheck_after = "",
			evaluated_at  = "2027-01-01 12:00:00",
			created_at    = "2027-01-01 09:00:00",
		},
	}

	snap := model.Workspace_Snapshot{
		schema_version   = 7,
		exported_at      = "2027-01-01T12:00:00Z",
		profile          = model.Profile{slug = "devon", display_name = "Devon Park"},
		job_sources      = srcs[:],
		discovery_leads  = leads[:],
		discovery_memory = mem_entries[:],
	}

	encoded, eok := encode_workspace_json(snap, context.allocator)
	testing.expect(t, eok && len(encoded) > 0)
	defer delete(encoded)

	decoded, derr, dok := decode_workspace_json(encoded, context.allocator)
	defer model.destroy_workspace_snapshot(&decoded)
	defer if len(derr) > 0 { delete(derr) }
	testing.expectf(t, dok, "v7 decode failed: %s", derr)
	testing.expect_value(t, len(decoded.job_sources), 4)
	testing.expect_value(t, decoded.job_sources[0].kind, model.Job_Source_Kind.SmartRecruiters)
	testing.expect_value(t, decoded.job_sources[1].kind, model.Job_Source_Kind.Workable)
	testing.expect_value(t, decoded.job_sources[2].kind, model.Job_Source_Kind.Recruitee)
	testing.expect_value(t, decoded.job_sources[3].kind, model.Job_Source_Kind.Pinpoint)
	testing.expect_value(t, len(decoded.discovery_leads), 1)
	testing.expect_value(t, decoded.discovery_leads[0].lead_key, "hn-2027-01")
	testing.expect_value(t, len(decoded.discovery_memory), 2)
	testing.expect_value(t, decoded.discovery_memory[0].status, model.Discovery_Memory_Status.Held_Reach)
	testing.expect_value(t, decoded.discovery_memory[1].status, model.Discovery_Memory_Status.Closed)

	bad_rec, br_err, br_ok := decode_workspace_json(`{"format":"wa_export_v1","schema_version":7,"job_sources":[{"kind":"recruitee","slug_or_url":"evil.attacker","label":"Bad","enabled":true,"auto_discovered":false}]}`, context.allocator)
	defer model.destroy_workspace_snapshot(&bad_rec)
	defer if len(br_err) > 0 { delete(br_err) }
	testing.expect(t, !br_ok)

	bad_pin, bp_err, bp_ok := decode_workspace_json(`{"format":"wa_export_v1","schema_version":7,"job_sources":[{"kind":"pinpoint","slug_or_url":"bad_underscore","label":"Bad","enabled":true,"auto_discovered":false}]}`, context.allocator)
	defer model.destroy_workspace_snapshot(&bad_pin)
	defer if len(bp_err) > 0 { delete(bp_err) }
	testing.expect(t, !bp_ok)

	bad_mem_st, bms_err, bms_ok := decode_workspace_json(`{"format":"wa_export_v1","schema_version":7,"discovery_memory":[{"company":"A","title":"B","status":"unknown_status"}]}`, context.allocator)
	defer model.destroy_workspace_snapshot(&bad_mem_st)
	defer if len(bms_err) > 0 { delete(bms_err) }
	testing.expect(t, !bms_ok)

	bad_mem_url, bmu_err, bmu_ok := decode_workspace_json(`{"format":"wa_export_v1","schema_version":7,"discovery_memory":[{"company":"A","title":"B","url":"javascript:alert(1)","status":"rejected"}]}`, context.allocator)
	defer model.destroy_workspace_snapshot(&bad_mem_url)
	defer if len(bmu_err) > 0 { delete(bmu_err) }
	testing.expect(t, !bmu_ok)

	bad_ats, ba_err, ba_ok := decode_workspace_json(`{"format":"wa_export_v1","schema_version":7,"job_sources":[{"kind":"ashby","slug_or_url":"acme?evil=1","label":"Bad","enabled":true,"auto_discovered":false}]}`, context.allocator)
	defer model.destroy_workspace_snapshot(&bad_ats)
	defer if len(ba_err) > 0 { delete(ba_err) }
	testing.expect(t, !ba_ok)

	bad_esc, be_err, be_ok := decode_workspace_json(`{"format":"wa_export_v1","schema_version":7,"discovery_memory":[{"company":"A","title":"B","reason":"ansi \u001b[31m","status":"rejected"}]}`, context.allocator)
	defer model.destroy_workspace_snapshot(&bad_esc)
	defer if len(be_err) > 0 { delete(be_err) }
	testing.expect(t, !be_ok)
}
