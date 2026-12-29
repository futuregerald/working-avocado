package sys

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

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

		tgt, is_dir, ok := validate_reveal_target_posix(file_path)
		testing.expect(t, ok && !is_dir && tgt == file_path)

		_, _, ok_sym := validate_reveal_target_posix(link_path)
		testing.expect(t, !ok_sym)

		_, _, ok_dash := validate_reveal_target_posix("-a /Applications/Calculator.app")
		testing.expect(t, !ok_dash)

		_, _, ok_ctrl := validate_reveal_target_posix("/tmp/bad\npath")
		testing.expect(t, !ok_ctrl)

		_, _, ok_dotdot := validate_reveal_target_posix("/tmp/../etc/passwd")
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
}
