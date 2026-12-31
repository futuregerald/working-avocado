package wa_ui

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import jatelo "jatelo:."
import cav "jatelo:cavendish"
import "jatelo:db"
import "jatelo:ui"
import "../ai"
import "../model"
import "../sec"
import store "../store"
import "../sys"

@(private="file")
@(thread_local)
tl_jit_state: ^App_State

@(private="file")
jit_test_view :: proc() -> ui.Node {
	return workbench_view(tl_jit_state)
}

@(private="file")
Counting_Secret_Store :: struct {
	mu:        sync.Mutex,
	mock:      sec.Mock_Secret_Store,
	get_calls: int,
	set_calls: int,
	del_calls: int,
}

@(private="file")
counting_secret_store_init :: proc(cs: ^Counting_Secret_Store, allocator := context.allocator) {
	cs^ = {}
	sec.mock_secret_store_init(&cs.mock, allocator)
}

@(private="file")
counting_secret_store_destroy :: proc(cs: ^Counting_Secret_Store) {
	sec.mock_secret_store_destroy(&cs.mock)
}

@(private="file")
counting_get :: proc(user: rawptr, service, account: string, allocator: mem.Allocator) -> (string, sec.Sec_Error) {
	cs := cast(^Counting_Secret_Store)user
	sync.mutex_lock(&cs.mu)
	cs.get_calls += 1
	sync.mutex_unlock(&cs.mu)
	inner := sec.mock_secret_store_as_store(&cs.mock)
	return inner.get(inner.user, service, account, allocator)
}

@(private="file")
counting_set :: proc(user: rawptr, service, account, secret: string) -> sec.Sec_Error {
	cs := cast(^Counting_Secret_Store)user
	sync.mutex_lock(&cs.mu)
	cs.set_calls += 1
	sync.mutex_unlock(&cs.mu)
	inner := sec.mock_secret_store_as_store(&cs.mock)
	return inner.set(inner.user, service, account, secret)
}

@(private="file")
counting_del :: proc(user: rawptr, service, account: string) -> sec.Sec_Error {
	cs := cast(^Counting_Secret_Store)user
	sync.mutex_lock(&cs.mu)
	cs.del_calls += 1
	sync.mutex_unlock(&cs.mu)
	inner := sec.mock_secret_store_as_store(&cs.mock)
	return inner.del(inner.user, service, account)
}

@(private="file")
counting_backend_name :: proc(user: rawptr) -> string {
	_ = user
	return "System Keychain"
}

@(private="file")
counting_secret_store_as_store :: proc(cs: ^Counting_Secret_Store) -> sec.Secret_Store {
	return sec.Secret_Store{
		user         = cs,
		get          = counting_get,
		set          = counting_set,
		del          = counting_del,
		backend_name = counting_backend_name,
	}
}

@(test)
test_jit_encryption_zero_keychain_calls_on_unencrypted_startup :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s, err := store.open_store(":memory:", nil, context.allocator, nil)
	testing.expect(t, db.error_ok(err))
	defer store.close_store(s)

	pid, perr := store.create_profile(s, "Jordan Lee", "Staff Engineer")
	testing.expect(t, db.error_ok(perr))
	rid, rerr := store.create_role(s, pid, model.Role{company = "Acme Labs", title = "Staff Engineer", stage = .Up_Next})
	testing.expect(t, db.error_ok(rerr))
	_, nerr := store.create_note(s, pid, rid, "Plaintext note before any secret stored", false)
	testing.expect(t, db.error_ok(nerr))

	mock_plat: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock_plat)
	defer sys.mock_platform_destroy(&mock_plat)

	cs: Counting_Secret_Store
	counting_secret_store_init(&cs)
	defer counting_secret_store_destroy(&cs)

	st: App_State
	app_state_init(&st, s, sys.mock_platform_ops(&mock_plat), false, context.allocator, counting_secret_store_as_store(&cs))
	defer app_state_destroy(&st)

	testing.expect_value(t, cs.get_calls, 0)
	testing.expect_value(t, cs.set_calls, 0)
	testing.expect(t, !store.is_encrypted(s))
	has_enc, herr := store.has_encrypted_rows(s)
	testing.expect(t, db.error_ok(herr) && !has_enc)

	set_owned_str(&st.settings.provider_mode, "direct", st.allocator)
	set_owned_str(&st.settings.ai_engine, "Anthropic", st.allocator)
	set_owned_str(&st.settings.vault_mode, "1password", st.allocator)
	app_state_refresh_saved_key_status(&st)
	testing.expect_value(t, cs.get_calls, 0)
	testing.expect_value(t, cs.set_calls, 0)
	testing.expect(t, !st.settings_has_saved_key)
}

@(test)
test_jit_encryption_offer_vault_and_denied_keychain :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s_fail, err_f := store.open_store(":memory:", nil, context.allocator, nil)
	testing.expect(t, db.error_ok(err_f))
	defer store.close_store(s_fail)
	pid_f, _ := store.create_profile(s_fail, "Jordan Lee", "Staff Engineer")
	rid_f, _ := store.create_role(s_fail, pid_f, model.Role{company = "Vanguard", title = "Director", stage = .Offer})

	mock_plat: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock_plat)
	defer sys.mock_platform_destroy(&mock_plat)

	cs_fail: Counting_Secret_Store
	counting_secret_store_init(&cs_fail)
	defer counting_secret_store_destroy(&cs_fail)
	cs_fail.mock.fail_get = .Access_Denied

	st_fail: App_State
	app_state_init(&st_fail, s_fail, sys.mock_platform_ops(&mock_plat), false, context.allocator, counting_secret_store_as_store(&cs_fail))
	defer app_state_destroy(&st_fail)
	testing.expect_value(t, cs_fail.get_calls, 0)

	_, vok_f, vmsg_f := app_state_add_offer_vault_item(&st_fail, pid_f, rid_f, model.Offer_Vault_Item{
		kind     = .Text,
		title    = "Offer Memo",
		category = "Offer note",
		content  = "SECRET_OFFER_COMP_999",
		ai_learn = false,
	})
	testing.expect(t, !vok_f)
	testing.expect(t, len(vmsg_f) > 0)
	testing.expect(t, !store.is_encrypted(s_fail))
	items_f, lerr_f := store.list_vault_items(s_fail, pid_f, rid_f, context.temp_allocator)
	testing.expect(t, db.error_ok(lerr_f))
	testing.expect_value(t, len(items_f), 0)

	s_ok, err_o := store.open_store(":memory:", nil, context.allocator, nil)
	testing.expect(t, db.error_ok(err_o))
	defer store.close_store(s_ok)
	pid_o, _ := store.create_profile(s_ok, "Jordan Lee", "Staff Engineer")
	rid_o, _ := store.create_role(s_ok, pid_o, model.Role{company = "Northstar", title = "Director", stage = .Offer})
	_, _ = store.create_note(s_ok, pid_o, rid_o, "Existing plaintext note to migrate", false)

	cs_ok: Counting_Secret_Store
	counting_secret_store_init(&cs_ok)
	defer counting_secret_store_destroy(&cs_ok)

	st_ok: App_State
	app_state_init(&st_ok, s_ok, sys.mock_platform_ops(&mock_plat), false, context.allocator, counting_secret_store_as_store(&cs_ok))
	defer app_state_destroy(&st_ok)
	testing.expect_value(t, cs_ok.get_calls, 0)
	testing.expect_value(t, cs_ok.set_calls, 0)

	vid1, vok1, _ := app_state_add_offer_vault_item(&st_ok, pid_o, rid_o, model.Offer_Vault_Item{
		kind     = .Text,
		title    = "Equity Summary",
		category = "Equity",
		content  = "400k RSU over 4 years",
		ai_learn = false,
	})
	testing.expect(t, vok1 && vid1 > 0)
	testing.expect(t, store.is_encrypted(s_ok))
	has_enc, herr := store.has_encrypted_rows(s_ok)
	testing.expect(t, db.error_ok(herr) && has_enc)
	testing.expect(t, cs_ok.set_calls >= 1)

	s_tool, err_t := store.open_store(":memory:", nil, context.allocator, nil)
	testing.expect(t, db.error_ok(err_t))
	defer store.close_store(s_tool)
	pid_t, _ := store.create_profile(s_tool, "Jordan Lee", "Staff Engineer")
	rid_t, _ := store.create_role(s_tool, pid_t, model.Role{company = "Beacon", title = "VP Engineering", stage = .Offer})

	cs_tool: Counting_Secret_Store
	counting_secret_store_init(&cs_tool)
	defer counting_secret_store_destroy(&cs_tool)

	st_tool: App_State
	app_state_init(&st_tool, s_tool, sys.mock_platform_ops(&mock_plat), false, context.allocator, counting_secret_store_as_store(&cs_tool))
	defer app_state_destroy(&st_tool)
	testing.expect(t, !store.is_encrypted(s_tool))

	res, pill := execute_app_tool_sync(&st_tool, ai.Tool_Call{
		id             = "vault-jit-1",
		name           = "add_offer_vault_text",
		arguments_json = fmt.tprintf(`{{"role_id":%d,"title":"Bonus Terms","content":"20 pct annual target"}}`, rid_t),
	}, context.allocator)
	defer ai.destroy_tool_result(&res)
	defer if len(pill) > 0 { delete(pill) }
	testing.expect(t, !res.is_error)
	testing.expect(t, store.is_encrypted(s_tool))
	has_enc_t, herr_t := store.has_encrypted_rows(s_tool)
	testing.expect(t, db.error_ok(herr_t) && has_enc_t)
	testing.expect(t, cs_tool.set_calls >= 1)
}

@(test)
test_jit_encryption_backup_export_and_restore :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	tmp_dir := fmt.tprintf("/tmp/wa-jit-bak-%d", time.now()._nsec)
	defer _ = os.remove_all(tmp_dir)
	testing.expect(t, sys.ensure_private_dir(tmp_dir))

	s1, e1 := store.open_store(":memory:", nil, context.allocator, nil)
	testing.expect(t, db.error_ok(e1))
	defer store.close_store(s1)
	pid1, _ := store.create_profile(s1, "Jordan Lee", "Director")
	rid1, _ := store.create_role(s1, pid1, model.Role{company = "Solaris", title = "Engineering Director", stage = .Up_Next})
	_, _ = store.create_note(s1, pid1, rid1, "BACKUP_JIT_CANARY_NOTE_42", false)

	mock_plat: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock_plat)
	defer sys.mock_platform_destroy(&mock_plat)

	cs: Counting_Secret_Store
	counting_secret_store_init(&cs)
	defer counting_secret_store_destroy(&cs)

	st1: App_State
	app_state_init(&st1, s1, sys.mock_platform_ops(&mock_plat), false, context.allocator, counting_secret_store_as_store(&cs))
	defer app_state_destroy(&st1)
	testing.expect_value(t, cs.get_calls, 0)
	testing.expect_value(t, cs.set_calls, 0)
	testing.expect(t, !store.is_encrypted(s1))

	set_owned_str(&st1.settings.backup_dir, tmp_dir, st1.allocator)
	set_owned_str(&st1.settings_backup_dir_draft, tmp_dir, st1.allocator)
	testing.expect(t, app_state_backup_now(&st1))
	testing.expect(t, store.is_encrypted(s1))
	testing.expect(t, cs.set_calls >= 1)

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

	s2, e2 := store.open_store(":memory:", nil, context.allocator, nil)
	testing.expect(t, db.error_ok(e2))
	defer store.close_store(s2)
	_, _ = store.create_profile(s2, "Restored Workspace", "Director")

	gets_before_restore := cs.get_calls
	st2: App_State
	app_state_init(&st2, s2, sys.mock_platform_ops(&mock_plat), false, context.allocator, counting_secret_store_as_store(&cs))
	defer app_state_destroy(&st2)
	testing.expect_value(t, cs.get_calls, gets_before_restore)
	testing.expect(t, !store.is_encrypted(s2))

	testing.expect(t, app_state_restore_backup_from_path(&st2, bak_path))
	testing.expect(t, store.is_encrypted(s2))
	testing.expect(t, cs.get_calls > gets_before_restore)
	testing.expect_value(t, len(st2.roles), 1)
	testing.expect_value(t, st2.roles[0].company, "Solaris")
}

@(test)
test_jit_encryption_settings_button_and_disk_reopen :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	tmp_dir := fmt.tprintf("/tmp/wa-jit-disk-%d", time.now()._nsec)
	defer _ = os.remove_all(tmp_dir)
	testing.expect(t, sys.ensure_private_dir(tmp_dir))
	db_path := fmt.tprintf("%s/working-avocado.db", tmp_dir)

	s1, e1 := store.open_store(db_path, nil, context.allocator, nil)
	testing.expect(t, db.error_ok(e1))
	pid1, _ := store.create_profile(s1, "Jordan Lee", "Staff Engineer")
	rid1, _ := store.create_role(s1, pid1, model.Role{company = "Meridian", title = "Principal Engineer", stage = .Offer})
	_, _ = store.create_note(s1, pid1, rid1, "DISK_REOPEN_SECRET_NOTE_77", false)

	mock_plat: sys.Mock_Platform_Ops
	sys.mock_platform_init(&mock_plat)
	defer sys.mock_platform_destroy(&mock_plat)

	cs: Counting_Secret_Store
	counting_secret_store_init(&cs)
	defer counting_secret_store_destroy(&cs)

	st: App_State
	app_state_init(&st, s1, sys.mock_platform_ops(&mock_plat), false, context.allocator, counting_secret_store_as_store(&cs))
	testing.expect_value(t, cs.get_calls, 0)
	testing.expect(t, !store.is_encrypted(s1))

	tl_jit_state = &st
	defer tl_jit_state = nil

	ta: jatelo.Test_App
	testing.expect(t, jatelo.test_app_init(&ta, jatelo.App{
		title  = "Working Avocado",
		tokens = cav.tokens_light(),
		view   = jit_test_view,
	}, viewport = {1440, 900}))
	defer jatelo.test_app_destroy(&ta)

	st.settings_modal_open = true
	for _ in 0 ..< 6 { jatelo.test_app_advance_ms(&ta, 16) }
	jatelo.test_app_expect_text(t, &ta, "On-demand (locks when you save a secret)")
	testing.expect(t, jatelo.test_app_click(&ta, "settings-enable-encryption-btn"))
	for _ in 0 ..< 6 { jatelo.test_app_advance_ms(&ta, 16) }

	testing.expect(t, store.is_encrypted(s1))
	has_enc1, herr1 := store.has_encrypted_rows(s1)
	testing.expect(t, db.error_ok(herr1) && has_enc1)
	jatelo.test_app_expect_text(t, &ta, "Encrypted (System Keychain)")
	testing.expect(t, !jatelo.test_app_has_text(&ta, "Enable Local Encryption"))

	_, vok, _ := app_state_add_offer_vault_item(&st, pid1, rid1, model.Offer_Vault_Item{
		kind     = .Text,
		title    = "Signed Offer Letter",
		category = "Offer",
		content  = "DISK_VAULT_SECRET_88",
		ai_learn = false,
	})
	testing.expect(t, vok)

	app_state_destroy(&st)
	store.close_store(s1)

	s2, e2 := store.open_store(db_path, nil, context.allocator, nil)
	testing.expect(t, db.error_ok(e2))
	defer store.close_store(s2)

	has_enc2, herr2 := store.has_encrypted_rows(s2)
	testing.expect(t, db.error_ok(herr2) && has_enc2)

	cs.mock.fail_get = .Access_Denied
	c_denied: sec.Cipher
	defer sec.cipher_destroy(&c_denied)
	testing.expect_value(t, sec.cipher_init_or_create(&c_denied, counting_secret_store_as_store(&cs)), sec.Sec_Error.Access_Denied)

	cs.mock.fail_get = .None
	c_ok: sec.Cipher
	defer sec.cipher_destroy(&c_ok)
	testing.expect_value(t, sec.cipher_init_or_create(&c_ok, counting_secret_store_as_store(&cs)), sec.Sec_Error.None)
	store.attach_cipher(s2, &c_ok)

	notes, nerr := store.list_notes(s2, pid1, rid1, context.allocator)
	testing.expect(t, db.error_ok(nerr))
	defer {
		for i in 0 ..< len(notes) {
			model.destroy_role_note(&notes[i])
		}
		delete(notes)
	}
	testing.expect_value(t, len(notes), 1)
	testing.expect_value(t, notes[0].body, "DISK_REOPEN_SECRET_NOTE_77")

	vaults, verr := store.list_vault_items(s2, pid1, rid1, context.allocator)
	testing.expect(t, db.error_ok(verr))
	defer {
		for i in 0 ..< len(vaults) {
			model.destroy_offer_vault_item(&vaults[i])
		}
		delete(vaults)
	}
	testing.expect_value(t, len(vaults), 1)
	testing.expect_value(t, vaults[0].content, "DISK_VAULT_SECRET_88")
}
