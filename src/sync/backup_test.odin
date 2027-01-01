package wa_sync

import "core:encoding/endian"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import "../model"
import "../sec"
import "../sys"

@(private="file")
make_bak_cipher :: proc(seed: u8) -> sec.Cipher {
	raw: [sec.MASTER_KEY_BYTES]u8
	for i in 0 ..< len(raw) {
		raw[i] = seed + u8(i)
	}
	c: sec.Cipher
	_ = sec.cipher_init_from_key(&c, raw[:])
	return c
}

@(private="file")
make_canary_snapshot :: proc() -> model.Workspace_Snapshot {
	notes := make([]model.Role_Note, 1, context.temp_allocator)
	notes[0] = model.Role_Note{body = "CANARY_PRIVATE_NOTE_7742", ai_learn = false, created_at = "Today"}
	roles := make([]model.Role_Snapshot_Entry, 1, context.temp_allocator)
	roles[0] = model.Role_Snapshot_Entry{
		role = model.Role{
			company   = "Northstar Cloud",
			title     = "Director of Engineering",
			fit_score = 94,
			stage     = .Offer,
		},
		notes            = notes,
		cover_letter     = model.Cover_Letter{body = "CANARY_LETTER_5519 dear team", saved = true},
		has_cover_letter = true,
		offer            = model.Offer_Details{base_salary = 345678, notes = "CANARY_OFFER_NOTE_345678"},
		has_offer        = true,
	}
	resumes := make([]model.Resume_Record, 1, context.temp_allocator)
	resumes[0] = model.Resume_Record{label = "Primary", mode = .Paste, body_text = "CANARY_RESUME_9981 Go Kubernetes", is_primary = true}
	leads := make([]model.Discovery_Lead, 1, context.temp_allocator)
	leads[0] = model.Discovery_Lead{lead_key = "lead-1", channel = "hn", title = "CANARY_LEAD_8811", checked_at = "2027-01-01 08:00:00"}
	mem_entries := make([]model.Discovery_Memory_Entry, 1, context.temp_allocator)
	mem_entries[0] = model.Discovery_Memory_Entry{
		canonical_key = "northstar|vp eng",
		company       = "Northstar",
		title         = "VP Eng",
		status        = .Held_Reach,
		reason        = "CANARY_MEM_8822",
		recheck_after = "2027-01-15 08:00:00",
	}
	return model.Workspace_Snapshot{
		schema_version   = 7,
		exported_at      = "2026-12-29T10:30:00Z",
		profile          = model.Profile{slug = "devon", display_name = "Devon Park", first_name = "Devon"},
		resumes          = resumes,
		roles            = roles,
		discovery_leads  = leads,
		discovery_memory = mem_entries,
	}
}

@(test)
test_wabak_keychain_roundtrip_zero_plaintext_canary_and_perms :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	base := fmt.tprintf("/tmp/wa-bak-test-%d", time.now()._nsec)
	other := fmt.tprintf("/tmp/wa-bak-other-%d", time.now()._nsec)
	sym_dir := fmt.tprintf("%s/symdir", base)
	defer {
		_ = os.remove(sym_dir)
		_ = os.remove_all(base)
		_ = os.remove_all(other)
	}
	testing.expect(t, sys.ensure_private_dir(base))
	testing.expect(t, sys.ensure_private_dir(other))

	c1 := make_bak_cipher(0x41)
	defer sec.cipher_destroy(&c1)
	c_wrong := make_bak_cipher(0x99)
	defer sec.cipher_destroy(&c_wrong)

	snap := make_canary_snapshot()
	written_path, werr, wok := write_encrypted_backup_to_folder(base, "devon", "20261229-103000", snap, &c1, "", context.allocator)
	defer if len(written_path) > 0 { delete(written_path) }
	defer if len(werr) > 0 { delete(werr) }
	testing.expectf(t, wok, "write_encrypted_backup_to_folder failed: %s", werr)

	testing.expect(t, sys.path_has_private_perms(written_path, false))

	raw, rok := sys.read_regular_file_bounded(written_path, WABAK_MAX_BYTES, context.allocator)
	testing.expect(t, rok && len(raw) > WABAK_HEADER_BYTES)
	defer delete(raw)

	raw_str := string(raw)
	testing.expect(t, strings.has_prefix(raw_str, WABAK_MAGIC))
	testing.expect(t, !strings.contains(raw_str, "CANARY_RESUME_9981"))
	testing.expect(t, !strings.contains(raw_str, "CANARY_PRIVATE_NOTE_7742"))
	testing.expect(t, !strings.contains(raw_str, "CANARY_LETTER_5519"))
	testing.expect(t, !strings.contains(raw_str, "CANARY_LEAD_8811"))
	testing.expect(t, !strings.contains(raw_str, "CANARY_MEM_8822"))
	testing.expect(t, !strings.contains(raw_str, "345678"))

	mode, mok := backup_bundle_key_mode(raw)
	testing.expect(t, mok)
	testing.expect_value(t, mode, Backup_Key_Mode.Keychain_Master)

	restored, rerr, r_ok := restore_encrypted_backup_from_file(written_path, &c1, "", context.allocator)
	defer model.destroy_workspace_snapshot(&restored)
	defer if len(rerr) > 0 { delete(rerr) }
	testing.expectf(t, r_ok, "restore failed: %s", rerr)
	testing.expect_value(t, len(restored.roles), 1)
	testing.expect_value(t, restored.roles[0].offer.base_salary, i64(345678))
	testing.expect_value(t, restored.resumes[0].body_text, "CANARY_RESUME_9981 Go Kubernetes")
	testing.expect_value(t, len(restored.discovery_leads), 1)
	testing.expect_value(t, restored.discovery_leads[0].title, "CANARY_LEAD_8811")
	testing.expect_value(t, len(restored.discovery_memory), 1)
	testing.expect_value(t, restored.discovery_memory[0].reason, "CANARY_MEM_8822")

	bad_snap, bad_err, bad_ok := restore_encrypted_backup_from_file(written_path, &c_wrong, "", context.allocator)
	defer model.destroy_workspace_snapshot(&bad_snap)
	defer if len(bad_err) > 0 { delete(bad_err) }
	testing.expect(t, !bad_ok)

	entries, derr := os.read_all_directory_by_path(base, context.temp_allocator)
	testing.expect(t, derr == nil)
	for ent in entries {
		testing.expect(t, !strings.has_suffix(ent.name, ".tmp"))
	}

	if os.symlink(other, sym_dir) == nil {
		sp, serr, sok := write_encrypted_backup_to_folder(sym_dir, "devon", "20261229-103001", snap, &c1, "", context.allocator)
		defer if len(sp) > 0 { delete(sp) }
		defer if len(serr) > 0 { delete(serr) }
		testing.expect(t, !sok)
	}

	tp, terr, tok := write_encrypted_backup_to_folder("/tmp/../etc", "devon", "20261229-103002", snap, &c1, "", context.allocator)
	defer if len(tp) > 0 { delete(tp) }
	defer if len(terr) > 0 { delete(terr) }
	testing.expect(t, !tok)
}

@(test)
test_wabak_passphrase_argon2id_tamper_and_dos_rejection :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	snap := make_canary_snapshot()

	_, err_uninit := seal_backup_bundle(snap, nil, "", context.allocator)
	testing.expect(t, err_uninit != .None)

	bundle, serr := seal_backup_bundle(snap, nil, "correct-horse-battery-staple", context.allocator)
	testing.expect_value(t, serr, sec.Sec_Error.None)
	defer delete(bundle)

	mode, mok := backup_bundle_key_mode(bundle)
	testing.expect(t, mok)
	testing.expect_value(t, mode, Backup_Key_Mode.Passphrase_Argon2id)

	opened, oerr, omsg := open_backup_bundle(bundle, nil, "correct-horse-battery-staple", context.allocator)
	defer model.destroy_workspace_snapshot(&opened)
	defer if len(omsg) > 0 { delete(omsg) }
	testing.expect_value(t, oerr, sec.Sec_Error.None)
	testing.expect_value(t, opened.profile.display_name, "Devon Park")

	wrong_open, werr, wmsg := open_backup_bundle(bundle, nil, "wrong-passphrase", context.allocator)
	defer model.destroy_workspace_snapshot(&wrong_open)
	defer if len(wmsg) > 0 { delete(wmsg) }
	testing.expect_value(t, werr, sec.Sec_Error.Tampered)

	tampered_hdr := make([]u8, len(bundle), context.temp_allocator)
	copy(tampered_hdr, bundle)
	tampered_hdr[7] = 1
	th_snap, th_err, th_msg := open_backup_bundle(tampered_hdr, nil, "correct-horse-battery-staple", context.allocator)
	defer model.destroy_workspace_snapshot(&th_snap)
	defer if len(th_msg) > 0 { delete(th_msg) }
	testing.expect(t, th_err != .None)

	tampered_ct := make([]u8, len(bundle), context.temp_allocator)
	copy(tampered_ct, bundle)
	tampered_ct[WABAK_HEADER_BYTES] ~= 0x01
	tc_snap, tc_err, tc_msg := open_backup_bundle(tampered_ct, nil, "correct-horse-battery-staple", context.allocator)
	defer model.destroy_workspace_snapshot(&tc_snap)
	defer if len(tc_msg) > 0 { delete(tc_msg) }
	testing.expect_value(t, tc_err, sec.Sec_Error.Tampered)

	dos_bundle := make([]u8, len(bundle), context.temp_allocator)
	copy(dos_bundle, bundle)
	endian.put_u32(dos_bundle[8:12], .Little, u32(2 * 1024 * 1024))
	dos_snap, dos_err, dos_msg := open_backup_bundle(dos_bundle, nil, "correct-horse-battery-staple", context.allocator)
	defer model.destroy_workspace_snapshot(&dos_snap)
	defer if len(dos_msg) > 0 { delete(dos_msg) }
	testing.expect(t, dos_err != .None)

	c1 := make_bak_cipher(0x52)
	defer sec.cipher_destroy(&c1)
	k_bundle, kerr := seal_backup_bundle(snap, &c1, "", context.allocator)
	testing.expect_value(t, kerr, sec.Sec_Error.None)
	defer delete(k_bundle)

	tampered_m1 := make([]u8, len(k_bundle), context.temp_allocator)
	copy(tampered_m1, k_bundle)
	endian.put_u32(tampered_m1[8:12], .Little, u32(19 * 1024))
	tm1_snap, tm1_err, tm1_msg := open_backup_bundle(tampered_m1, &c1, "", context.allocator)
	defer model.destroy_workspace_snapshot(&tm1_snap)
	defer if len(tm1_msg) > 0 { delete(tm1_msg) }
	testing.expect(t, tm1_err != .None)
}
