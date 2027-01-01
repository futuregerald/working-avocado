package wa_ui

import "core:fmt"
import "core:mem"
import "core:net"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import jatelo "jatelo:."
import cav "jatelo:cavendish"
import "jatelo:db"
import jnet "jatelo:net"
import "jatelo:ui"
import "../hunt"
import "../model"
import "../sec"
import store "../store"
import wa_sync "../sync"
import "../sys"

@(private="file")
@(thread_local)
tl_p4_state: ^App_State

@(private="file")
p4_test_view :: proc() -> ui.Node {
	return workbench_view(tl_p4_state)
}

@(private="file")
p4_pub_dns :: proc(user: rawptr, host: string, allocator: mem.Allocator) -> ([]net.Address, bool) {
	_ = user
	_ = host
	out := make([]net.Address, 1, allocator)
	out[0] = net.IP4_Address{93, 184, 216, 34}
	return out, true
}

@(private="file")
p4_step_frames :: proc(ta: ^jatelo.Test_App, n: int) {
	for _ in 0 ..< n {
		jatelo.test_app_advance_ms(ta, 16)
	}
}

@(private="file")
p4_step_until_hunt_idle :: proc(ta: ^jatelo.Test_App, st: ^App_State, max_iters := 120) {
	for _ in 0 ..< max_iters {
		jatelo.test_app_advance_ms(ta, 16)
		if hunt.runner_status(&st.hunt_runner) == .Idle {
			p4_step_frames(ta, 3)
			return
		}
		time.sleep(5 * time.Millisecond)
	}
}

@(private="file")
make_p4_cipher :: proc(seed: u8) -> sec.Cipher {
	raw: [sec.MASTER_KEY_BYTES]u8
	for i in 0 ..< len(raw) {
		raw[i] = seed + u8(i)
	}
	c: sec.Cipher
	_ = sec.cipher_init_from_key(&c, raw[:])
	return c
}

@(test)
test_phase4_prep_research_practiced_custom_and_privacy_e2e :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer store.close_store(s)
	testing.expect(t, db.error_ok(store.seed_demo_profiles(s)))

	mock_plat: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock_plat)
	defer sys.mock_platform_destroy(&mock_plat)

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)

	jnet.mock_on(
		&mt,
		.Get,
		"https://hn.algolia.com/api/v1/search_by_date?query=Northstar%20Cloud%20interview%20Director%20Engineering&tags=(comment,story)&hitsPerPage=12",
		200,
		`{"hits":[{"objectID":"701","comment_text":"Northstar Cloud panel probes multi-region durability, sandbox cold-start budgets, and calm RFC leadership."}]}`,
	)

	st: App_State
	app_state_init(
		&st,
		s,
		sys.mock_platform_ops(&mock_plat),
		false,
		context.allocator,
		{},
		jnet.mock_transport_as_transport(&mt),
	)
	defer app_state_destroy(&st)
	st.ai_session.dns_resolver = p4_pub_dns

	prof, pok := active_profile(&st)
	role, rok := selected_role(&st)
	testing.expect(t, pok && rok)

	_, nerr := store.create_note(s, prof.id, role.id, "PRIVATE_PREP_CANARY_4401 Kafka deep dive", false)
	testing.expect(t, db.error_ok(nerr))
	app_state_reload_selected_role_details(&st)

	st.view = .Workbench
	st.detail_tab = .Prep
	initial_prep_cnt := len(st.prep_items)

	tl_p4_state = &st
	defer tl_p4_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = cav.tokens_light(),
		view   = p4_test_view,
	}, viewport = {1440, 900}))
	defer jatelo.test_app_destroy(&ta)

	p4_step_frames(&ta, 4)
	testing.expect(t, jatelo.test_app_click_key(&ta, "prep-research-btn"))
	p4_step_until_hunt_idle(&ta, &st)

	testing.expect(t, len(st.prep_items) > initial_prep_cnt)
	saw_hn := false
	first_q_id: i64 = 0
	for it in st.prep_items {
		if it.kind == .Question && first_q_id == 0 {
			first_q_id = it.id
		}
		if it.source == "HN Discussion" {
			saw_hn = true
		}
		testing.expect(t, !strings.contains(it.prompt, "PRIVATE_PREP_CANARY_4401"))
		testing.expect(t, !strings.contains(it.hint, "PRIVATE_PREP_CANARY_4401"))
	}
	testing.expect(t, saw_hn)
	testing.expect(t, first_q_id > 0)

	st.open_prep_idx = 0
	p4_step_frames(&ta, 16)
	chk_key := fmt.tprintf("prep-q-chk-%d", first_q_id)
	testing.expect(t, jatelo.test_app_click_key(&ta, chk_key))
	p4_step_frames(&ta, 3)

	testing.expect(t, jatelo.test_app_click_key(&ta, "prep-custom-toggle-btn"))
	p4_step_frames(&ta, 3)
	set_owned_str(&st.custom_prep_prompt_draft, "How do you mentor Staff engineers?", st.allocator)
	set_owned_str(&st.custom_prep_hint_draft, "Focus on high-leverage RFC sponsorship.", st.allocator)
	p4_step_frames(&ta, 2)
	testing.expect(t, jatelo.test_app_click_key(&ta, "prep-custom-save-btn"))
	p4_step_frames(&ta, 3)

	reloaded, rl_err := store.list_prep_items(s, prof.id, role.id, context.allocator)
	testing.expect(t, db.error_ok(rl_err))
	defer {
		for i in 0 ..< len(reloaded) { model.destroy_prep_item(&reloaded[i]) }
		delete(reloaded)
	}
	found_practiced := false
	found_custom := false
	for it in reloaded {
		if it.id == first_q_id && it.done {
			found_practiced = true
		}
		if it.prompt == "How do you mentor Staff engineers?" && it.source == "Custom" {
			found_custom = true
		}
	}
	testing.expect(t, found_practiced)
	testing.expect(t, found_custom)
}

@(test)
test_phase4_trends_stale_link_audit_and_archive_preserves_notes_e2e :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := store.open_store(":memory:")
	testing.expect(t, db.error_ok(err))
	defer store.close_store(s)
	testing.expect(t, db.error_ok(store.seed_demo_profiles(s)))

	mock_plat: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock_plat)
	defer sys.mock_platform_destroy(&mock_plat)

	mt: jnet.Mock_Transport
	jnet.mock_transport_init(&mt)
	defer jnet.mock_transport_destroy(&mt)

	st: App_State
	app_state_init(
		&st,
		s,
		sys.mock_platform_ops(&mock_plat),
		false,
		context.allocator,
		{},
		jnet.mock_transport_as_transport(&mt),
	)
	defer app_state_destroy(&st)
	st.ai_session.dns_resolver = p4_pub_dns

	prof, pok := active_profile(&st)
	testing.expect(t, pok && len(st.roles) >= 2)
	initial_roles := len(st.roles)
	stale_role_id := st.roles[0].id
	stale_url := st.roles[0].apply_url

	_, nerr := store.create_note(s, prof.id, stale_role_id, "Keep this note forever after archive", false)
	testing.expect(t, db.error_ok(nerr))

	jnet.mock_on(&mt, .Head, stale_url, 404, "")
	if stale_ats := hunt.parse_ats_posting_url(stale_url, context.temp_allocator); stale_ats.matched {
		#partial switch stale_ats.kind {
		case .Ashby:
			jnet.mock_on(&mt, .Get, fmt.tprintf("https://api.ashbyhq.com/posting-api/job-board/%s", stale_ats.slug), 200, `{"jobs":[]}`)
		case .Greenhouse:
			jnet.mock_on(&mt, .Get, fmt.tprintf("https://boards-api.greenhouse.io/v1/boards/%s/jobs/%s", stale_ats.slug, stale_ats.posting_id), 404, `{}`)
		case .Lever:
			jnet.mock_on(&mt, .Get, fmt.tprintf("https://api.lever.co/v0/postings/%s/%s?mode=json", stale_ats.slug, stale_ats.posting_id), 404, `{}`)
		}
	}
	for i in 1 ..< len(st.roles) {
		r_url := st.roles[i].apply_url
		if ats := hunt.parse_ats_posting_url(r_url, context.temp_allocator); ats.matched {
			#partial switch ats.kind {
			case .Ashby:
				jnet.mock_on(&mt, .Get, fmt.tprintf("https://api.ashbyhq.com/posting-api/job-board/%s", ats.slug), 200, fmt.tprintf(`{"jobs":[{"title":"Open Role","jobUrl":"%s"}]}`, r_url))
			case .Greenhouse:
				jnet.mock_on(&mt, .Get, fmt.tprintf("https://boards-api.greenhouse.io/v1/boards/%s/jobs/%s", ats.slug, ats.posting_id), 200, `{"title":"Open Role"}`)
			case .Lever:
				jnet.mock_on(&mt, .Get, fmt.tprintf("https://api.lever.co/v0/postings/%s/%s?mode=json", ats.slug, ats.posting_id), 200, `{"text":"Open Role"}`)
			}
		} else {
			jnet.mock_on(&mt, .Head, r_url, 200, "")
			jnet.mock_on(&mt, .Get, r_url, 200, `<html><body><h1>Open Role</h1><p>Actively hiring engineers.</p></body></html>`)
		}
	}

	tl_p4_state = &st
	defer tl_p4_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = cav.tokens_light(),
		view   = p4_test_view,
	}, viewport = {1440, 900}))
	defer jatelo.test_app_destroy(&ta)

	p4_step_frames(&ta, 4)
	testing.expect(t, jatelo.test_app_click_key(&ta, "rail-nav-trends"))
	p4_step_frames(&ta, 4)
	testing.expect_value(t, st.view, Workspace_View.Trends)

	testing.expect(t, jatelo.test_app_click_key(&ta, "trends-audit-btn"))
	p4_step_until_hunt_idle(&ta, &st)

	stale_flagged := 0
	for r in st.roles {
		if r.is_stale {
			stale_flagged += 1
		}
	}
	testing.expect_value(t, stale_flagged, 1)

	p4_step_frames(&ta, 3)
	testing.expect(t, jatelo.test_app_click_key(&ta, "trends-archive-stale-btn"))
	p4_step_frames(&ta, 4)

	testing.expect_value(t, len(st.roles), initial_roles - 1)

	notes, gnerr := store.list_notes(s, prof.id, stale_role_id, context.allocator)
	testing.expect(t, db.error_ok(gnerr))
	defer {
		for i in 0 ..< len(notes) { model.destroy_role_note(&notes[i]) }
		delete(notes)
	}
	found_note := false
	for n in notes {
		if n.body == "Keep this note forever after archive" {
			found_note = true
		}
	}
	testing.expect(t, found_note)
}

@(test)
test_phase4_csv_json_and_encrypted_backup_restore_e2e :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	tmp_dir := fmt.tprintf("/tmp/wa-ui-p4-sync-%d", time.now()._nsec)
	defer _ = os.remove_all(tmp_dir)
	testing.expect(t, sys.ensure_private_dir(tmp_dir))

	c1 := make_p4_cipher(0x61)
	defer sec.cipher_destroy(&c1)

	s1, e1 := store.open_store(":memory:", nil, context.allocator, &c1)
	testing.expect(t, db.error_ok(e1))
	defer store.close_store(s1)
	testing.expect(t, db.error_ok(store.seed_demo_profiles(s1)))

	mock_plat: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock_plat)
	defer sys.mock_platform_destroy(&mock_plat)

	st: App_State
	app_state_init(&st, s1, sys.mock_platform_ops(&mock_plat), false, context.allocator)
	defer app_state_destroy(&st)

	prof1, _ := active_profile(&st)
	role1, _ := selected_role(&st)
	_, _ = store.create_note(s1, prof1.id, role1.id, "=HYPERLINK(\"http://example.com\") E2E_CANARY_NOTE_9001", true)
	app_state_reload_selected_role_details(&st)

	csv_path := fmt.tprintf("%s/export.csv", tmp_dir)
	json_path := fmt.tprintf("%s/export.json", tmp_dir)

	sys.mock_platform_set_next_pick(&mock_plat, csv_path)
	testing.expect(t, sys.save_file_for_slot(st.plat, &st.file_pick, .Export_CSV, prof1.id, "Export CSV", csv_path))
	process_pending_file_pick(&st)

	raw_csv, rcsv_ok := sys.read_regular_file_bounded(csv_path, wa_sync.MAX_CSV_IMPORT_BYTES, context.temp_allocator)
	testing.expect(t, rcsv_ok)
	testing.expect(t, strings.contains(string(raw_csv), `"'=HYPERLINK`))

	sys.mock_platform_set_next_pick(&mock_plat, json_path)
	testing.expect(t, sys.save_file_for_slot(st.plat, &st.file_pick, .Export_JSON, prof1.id, "Export JSON", json_path))
	process_pending_file_pick(&st)

	sys.mock_platform_set_next_pick(&mock_plat, tmp_dir)
	testing.expect(t, sys.pick_folder_for_slot(st.plat, &st.file_pick, .Backup_Folder, prof1.id, "Backup Folder", tmp_dir))
	process_pending_file_pick(&st)
	testing.expect(t, len(st.settings.backup_dir) > 0)

	testing.expect(t, app_state_backup_now(&st))
	testing.expect(t, len(st.settings.last_backup_at) > 0)

	entries, derr := os.read_all_directory_by_path(tmp_dir, context.temp_allocator)
	testing.expect(t, derr == nil)
	bak_path := ""
	for ent in entries {
		if strings.has_suffix(ent.name, ".wabak") {
			bak_path = fmt.tprintf("%s/%s", tmp_dir, ent.name)
			break
		}
	}
	testing.expect(t, len(bak_path) > 0)
	testing.expect(t, sys.path_has_private_perms(bak_path, false))

	raw_bak, rbak_ok := sys.read_regular_file_bounded(bak_path, wa_sync.WABAK_MAX_BYTES, context.temp_allocator)
	testing.expect(t, rbak_ok)
	testing.expect(t, !strings.contains(string(raw_bak), "E2E_CANARY_NOTE_9001"))

	s2, e2 := store.open_store(":memory:", nil, context.allocator, &c1)
	testing.expect(t, db.error_ok(e2))
	defer store.close_store(s2)
	pid_csv, _ := store.create_profile(s2, "CSV Target", "Director")
	pid_json, _ := store.create_profile(s2, "JSON Target", "Director")
	pid_bak, _ := store.create_profile(s2, "Backup Target", "Director")

	st2: App_State
	app_state_init(&st2, s2, sys.mock_platform_ops(&mock_plat), false, context.allocator)
	defer app_state_destroy(&st2)

	app_state_select_profile(&st2, pid_csv)
	testing.expect(t, app_state_import_csv_from_path(&st2, csv_path))
	testing.expect_value(t, len(st2.roles), len(st.roles))
	for r in st2.roles {
		rnotes, _ := store.list_notes(s2, pid_csv, r.id, context.temp_allocator)
		for n in rnotes {
			testing.expect_value(t, n.ai_learn, false)
		}
	}

	app_state_select_profile(&st2, pid_json)
	testing.expect(t, app_state_import_json_from_path(&st2, json_path))
	testing.expect_value(t, len(st2.roles), len(st.roles))

	app_state_select_profile(&st2, pid_bak)
	testing.expect(t, app_state_restore_backup_from_path(&st2, bak_path))
	testing.expect_value(t, len(st2.roles), len(st.roles))

	set_owned_str(&st.settings_backup_passphrase_draft, "shared-passphrase-2026", st.allocator)
	close_settings_modal(&st)
	testing.expect_value(t, st.settings_backup_passphrase_draft, "")
}
