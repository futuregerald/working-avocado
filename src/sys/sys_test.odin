package sys

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import "jatelo:platform"

@(test)
test_validate_external_url :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	testing.expect(t, validate_external_url("https://jobs.ashbyhq.com/northstar-cloud/runtime"))
	testing.expect(t, validate_external_url("http://localhost:8080/apply"))
	testing.expect(t, validate_external_url("  HTTPS://Example.com/careers  "))

	testing.expect(t, !validate_external_url(""))
	testing.expect(t, !validate_external_url("file:///etc/passwd"))
	testing.expect(t, !validate_external_url("javascript:alert(1)"))
	testing.expect(t, !validate_external_url("data:text/html,<script>alert(1)</script>"))
	testing.expect(t, !validate_external_url("https://example.com/a\nb"))
	testing.expect(t, !validate_external_url("https://example.com/a\rb"))
	testing.expect(t, !validate_external_url("https://example.com/a\x00b"))
	testing.expect(t, !validate_external_url("https://"))
	testing.expect(t, !validate_external_url("https:///no-host"))
	testing.expect(t, !validate_external_url(`https://\example.com`))
	testing.expect(t, !validate_external_url("https://:80/x"))
	testing.expect(t, !validate_external_url("https://trusted.example.com@example.org/jobs"))

	long_url := strings.concatenate([]string{"https://example.com/", strings.repeat("a", 4100, context.temp_allocator)}, context.temp_allocator)
	testing.expect(t, !validate_external_url(long_url))
}

@(test)
test_reveal_path_validation_and_bundle_detection :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	testing.expect(t, is_macos_bundle_path("/Applications/Demo.app"))
	testing.expect(t, is_macos_bundle_path("/tmp/Installer.PKG/"))
	testing.expect(t, !is_macos_bundle_path("/tmp/resumes"))

	testing.expect(t, validate_windows_local_path(`C:\Docs\Resume.pdf`))
	testing.expect(t, !validate_windows_local_path(`\\remote\share\Resume.pdf`))
	testing.expect(t, !validate_windows_local_path(`C:\Docs\bad,file.pdf`))
	testing.expect(t, !validate_windows_local_path(`C:\Docs\bad"file.pdf`))
	testing.expect(t, !validate_windows_local_path(`C:\Docs\..\secret.pdf`))

	when ODIN_OS != .Windows {
		base := fmt.tprintf("/tmp/wa-reveal-test-%d", time.now()._nsec)
		file_path := fmt.tprintf("%s/resume.pdf", base)
		link_path := fmt.tprintf("%s/sym.pdf", base)
		defer {
			_ = os.remove(link_path)
			_ = os.remove(file_path)
			_ = os.remove(base)
		}

		testing.expect(t, ensure_private_dir(base))
		testing.expect(t, os.write_entire_file(file_path, transmute([]u8)string("pdf")) == nil)
		testing.expect(t, os.symlink(file_path, link_path) == nil)

		tgt, is_dir, ok := platform.validate_reveal_target_posix(file_path)
		testing.expect(t, ok && !is_dir && tgt == file_path)

		_, _, ok_sym := platform.validate_reveal_target_posix(link_path)
		testing.expect(t, !ok_sym)

		_, _, ok_dash := platform.validate_reveal_target_posix("-a /Applications/Calculator.app")
		testing.expect(t, !ok_dash)

		_, _, ok_ctrl := platform.validate_reveal_target_posix("/tmp/bad\npath")
		testing.expect(t, !ok_ctrl)

		_, _, ok_dotdot := platform.validate_reveal_target_posix("/tmp/../etc/passwd")
		testing.expect(t, !ok_dotdot)
	}
}

@(test)
test_ensure_private_dir_and_file_perms :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	base := fmt.tprintf("/tmp/wa-sys-test-%d", time.now()._nsec)
	file_path := fmt.tprintf("%s/private.db", base)
	defer {
		_ = os.remove(file_path)
		_ = os.remove(base)
	}

	testing.expect(t, ensure_private_dir(base))
	testing.expect(t, prepare_private_db_path(file_path))

	when ODIN_OS != .Windows {
		testing.expect(t, path_has_private_perms(base, true))
		testing.expect(t, path_has_private_perms(file_path, false))

		wal_link := fmt.tprintf("%s-wal", file_path)
		defer _ = os.remove(wal_link)
		testing.expect(t, os.symlink(file_path, wal_link) == nil)
		testing.expect(t, !prepare_private_db_path(file_path))
		testing.expect(t, !ensure_private_file(file_path))
	}
}

@(test)
test_mock_platform_ops_and_file_pick_slot_generation :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	mock: Mock_Platform_Ops
	mock_platform_init(&mock)
	defer mock_platform_destroy(&mock)

	ops := mock_platform_ops(&mock)
	testing.expect(t, ops.open_url(ops.user, "https://jobs.ashbyhq.com/co/role"))
	testing.expect(t, !ops.open_url(ops.user, "file:///tmp/bad"))
	testing.expect_value(t, len(mock.opened_urls), 1)
	testing.expect_value(t, mock.opened_urls[0], "https://jobs.ashbyhq.com/co/role")

	testing.expect(t, ops.reveal_in_file_manager(ops.user, "~/Documents/Resume.pdf"))
	testing.expect_value(t, len(mock.revealed_paths), 1)
	testing.expect_value(t, mock.revealed_paths[0], "~/Documents/Resume.pdf")

	slot: File_Pick_Slot
	mock_platform_set_next_pick(&mock, "/tmp/picked_resume.pdf")
	testing.expect(t, pick_file_for_slot(ops, &slot, .Resume, 7, 42, "Choose Resume", "~"))
	testing.expect_value(t, mock.pick_count, 1)

	res, has := file_pick_poll(&slot)
	testing.expect(t, has && res.ok)
	testing.expect_value(t, res.target_kind, File_Pick_Target_Kind.Resume)
	testing.expect_value(t, res.target_profile_id, i64(7))
	testing.expect_value(t, res.target_role_id, i64(42))
	testing.expect_value(t, res.path, "/tmp/picked_resume.pdf")

	gen1 := file_pick_arm(&slot, .Offer_Vault, 1, 10)
	gen2 := file_pick_arm(&slot, .Resume, 2, 20)
	file_pick_deliver_gen(&slot, gen1, "/tmp/profile_a_secret.pdf", true)
	_, has_stale := file_pick_poll(&slot)
	testing.expect(t, !has_stale)

	oversized := strings.repeat("x", 5000, context.temp_allocator)
	file_pick_deliver_gen(&slot, gen2, oversized, true)
	res_over, has_over := file_pick_poll(&slot)
	testing.expect(t, has_over && !res_over.ok)

	mock_platform_set_next_pick(&mock, "/tmp/avocado-backups")
	testing.expect(t, pick_folder_for_slot(ops, &slot, .Backup_Folder, 9, "Choose Backup Folder", "~"))
	res_dir, has_dir := file_pick_poll(&slot)
	testing.expect(t, has_dir && res_dir.ok)
	testing.expect_value(t, res_dir.target_kind, File_Pick_Target_Kind.Backup_Folder)
	testing.expect_value(t, res_dir.path, "/tmp/avocado-backups")

	mock_platform_set_next_pick(&mock, "/tmp/roles.csv")
	testing.expect(t, save_file_for_slot(ops, &slot, .Export_CSV, 9, "Export Roles CSV", "~/roles.csv"))
	res_save, has_save := file_pick_poll(&slot)
	testing.expect(t, has_save && res_save.ok)
	testing.expect_value(t, res_save.target_kind, File_Pick_Target_Kind.Export_CSV)
	testing.expect_value(t, res_save.path, "/tmp/roles.csv")
}

@(test)
test_backup_folder_validation_and_atomic_private_write :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	base := fmt.tprintf("/tmp/wa-backup-sys-%d", time.now()._nsec)
	other := fmt.tprintf("/tmp/wa-backup-other-%d", time.now()._nsec)
	link_dir := fmt.tprintf("%s/symdir", base)
	reg_file := fmt.tprintf("%s/plain.txt", base)
	sym_file := fmt.tprintf("%s/symfile.txt", base)
	defer {
		_ = os.remove(sym_file)
		_ = os.remove(link_dir)
		_ = os.remove(reg_file)
		_ = os.remove(fmt.tprintf("%s/bundle.wabak", base))
		_ = os.remove(base)
		_ = os.remove(other)
	}

	testing.expect(t, ensure_private_dir(base))
	testing.expect(t, ensure_private_dir(other))
	testing.expect(t, os.write_entire_file(reg_file, transmute([]u8)string("hello world")) == nil)

	resolved, ok := validate_backup_folder(base)
	testing.expect(t, ok && len(resolved) > 0)

	expanded_tilde := expand_home_path("~", context.temp_allocator)
	testing.expect(t, len(expanded_tilde) > 0 && expanded_tilde != "~")

	_, ok_empty := validate_backup_folder("")
	testing.expect(t, !ok_empty)
	_, ok_rel := validate_backup_folder("relative/backups")
	testing.expect(t, !ok_rel)
	_, ok_dotdot := validate_backup_folder("/tmp/../etc")
	testing.expect(t, !ok_dotdot)
	_, ok_nul := validate_backup_folder("/tmp/dir\x00bad")
	testing.expect(t, !ok_nul)
	_, ok_missing := validate_backup_folder(fmt.tprintf("%s/does-not-exist", base))
	testing.expect(t, !ok_missing)
	_, ok_file := validate_backup_folder(reg_file)
	testing.expect(t, !ok_file)

	when ODIN_OS != .Windows {
		testing.expect(t, os.symlink(other, link_dir) == nil)
		_, ok_symdir := validate_backup_folder(link_dir)
		testing.expect(t, !ok_symdir)

		testing.expect(t, os.symlink(reg_file, sym_file) == nil)
		_, ok_symread := read_regular_file_bounded(sym_file, 1024)
		testing.expect(t, !ok_symread)
	}

	payload := transmute([]u8)string("WABAK1-encrypted-test-payload")
	final_path, wok := write_private_file_atomic(base, "bundle.wabak", payload)
	testing.expect(t, wok && len(final_path) > 0)
	defer delete(final_path)

	when ODIN_OS != .Windows {
		testing.expect(t, path_has_private_perms(final_path, false))
	}

	read_back, rok := read_regular_file_bounded(final_path, 1024)
	testing.expect(t, rok)
	defer delete(read_back)
	testing.expect_value(t, string(read_back), "WABAK1-encrypted-test-payload")

	_, rok_small := read_regular_file_bounded(final_path, 4)
	testing.expect(t, !rok_small)

	_, bad1 := write_private_file_atomic(base, "../escape.wabak", payload)
	testing.expect(t, !bad1)
	_, bad2 := write_private_file_atomic(base, "sub/file.wabak", payload)
	testing.expect(t, !bad2)
	_, bad3 := write_private_file_atomic(base, "bad\x00.wabak", payload)
	testing.expect(t, !bad3)

	entries, derr := os.read_all_directory_by_path(base, context.temp_allocator)
	testing.expect(t, derr == nil)
	for ent in entries {
		testing.expect(t, !strings.has_suffix(ent.name, ".tmp"))
	}
}

@(test)
test_embedded_app_icon_png_decode_and_headless_noop :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	pixels, w, h, ok := decode_embedded_app_icon_rgba(context.allocator)
	testing.expect(t, ok)
	defer if len(pixels) > 0 { delete(pixels) }
	testing.expect_value(t, w, i32(128))
	testing.expect_value(t, h, i32(128))
	testing.expect_value(t, len(pixels), 128 * 128 * 4)

	alpha_at :: proc(buf: []u8, width: i32, x: i32, y: i32) -> u8 {
		return buf[int((y * width + x) * 4 + 3)]
	}
	testing.expect_value(t, alpha_at(pixels, w, 0, 0), u8(0))
	testing.expect_value(t, alpha_at(pixels, w, w - 1, 0), u8(0))
	testing.expect_value(t, alpha_at(pixels, w, 0, h - 1), u8(0))
	testing.expect_value(t, alpha_at(pixels, w, w - 1, h - 1), u8(0))
	testing.expect_value(t, alpha_at(pixels, w, w / 2, h / 2), u8(255))

	testing.expect(t, apply_app_window_icon(platform.Window_Handle{}))

	testing.expect_value(t, portable_basename(`C:\Work\Docs\CoverLetter.pdf`), "CoverLetter.pdf")
	testing.expect_value(t, portable_basename("/tmp/dir/Resume.pdf"), "Resume.pdf")
	testing.expect_value(t, portable_basename("plain.pdf"), "plain.pdf")
}

@(test)
test_shortcut_labels_and_local_timezone_info :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	mod_k := shortcut_mod_k()
	mod_shift_v := shortcut_mod_shift_v()
	testing.expect(t, len(mod_k) > 0)
	testing.expect(t, len(mod_shift_v) > 0)
	testing.expect(t, !strings.contains(mod_k, "macOS"))
	testing.expect(t, !strings.contains(mod_shift_v, "macOS"))
	when ODIN_OS == .Darwin {
		testing.expect_value(t, mod_k, "Cmd+K")
		testing.expect_value(t, mod_shift_v, "Cmd+Shift+V")
	} else {
		testing.expect_value(t, mod_k, "Ctrl+K")
		testing.expect_value(t, mod_shift_v, "Ctrl+Shift+V")
	}

	offset_min, tz_lbl := local_timezone_info(context.allocator)
	defer delete(tz_lbl)
	testing.expect(t, offset_min >= -720 && offset_min <= 840)
	testing.expect(t, len(tz_lbl) > 0)
}
