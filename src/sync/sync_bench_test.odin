package wa_sync

import "core:fmt"
import "core:testing"
import "core:time"
import "../model"
import "../sec"

@(test)
test_bench_csv_500_roles_roundtrip :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	roles := make([]model.Role, 500, context.temp_allocator)
	notes_map := make(map[i64][]model.Role_Note, 1, context.temp_allocator)
	for i in 0 ..< 500 {
		roles[i] = model.Role{
			id           = i64(i + 1),
			company      = "Northstar Cloud",
			title        = "Director of Engineering, Runtime Platform",
			comp_display = "$300k-$350k",
			pay_max_k    = 350,
			fit_score    = 90,
			fit_tier     = .Solid_Fit,
			stage        = .Up_Next,
			work_mode    = .Remote,
			location     = "100% Remote (US)",
			source       = "Ashby",
			apply_url    = "https://jobs.ashbyhq.com/northstar/role",
			age_label    = "2d ago",
			age_days     = 2,
			why_fits     = "Strong multi-team platform match.",
		}
	}

	start := time.now()
	csv_str := export_roles_csv(roles, notes_map, context.temp_allocator)
	entries, _, err_msg, ok := parse_csv_roles(csv_str, context.temp_allocator)
	elapsed_ms := time.duration_milliseconds(time.since(start))

	fmt.printf("csv_500_roles_roundtrip: %.3f ms (rows=%d, budget 15.0 ms)\n", elapsed_ms, len(entries))
	testing.expectf(t, ok, "csv benchmark failed: %s", err_msg)
	testing.expect_value(t, len(entries), 500)
	when ODIN_OPTIMIZATION_MODE >= .Speed {
		testing.expectf(t, elapsed_ms < 15.0, "500-role CSV roundtrip exceeded 15.0 ms budget: %.3f ms", elapsed_ms)
	}
}

@(test)
test_bench_wabak_500_roles_roundtrip :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	raw_key: [sec.MASTER_KEY_BYTES]u8
	for i in 0 ..< len(raw_key) { raw_key[i] = u8(0x20 + i) }
	c: sec.Cipher
	_ = sec.cipher_init_from_key(&c, raw_key[:])
	defer sec.cipher_destroy(&c)

	entries := make([]model.Role_Snapshot_Entry, 500, context.temp_allocator)
	for i in 0 ..< 500 {
		entries[i] = model.Role_Snapshot_Entry{
			role = model.Role{
				company      = "Harbor Mesh",
				title        = "Director Infrastructure",
				comp_display = "$290k-$335k",
				pay_max_k    = 335,
				fit_score    = 91,
				fit_tier     = .Solid_Fit,
				stage        = .Up_Next,
				work_mode    = .Remote,
				location     = "100% Remote (US)",
				source       = "Ashby",
				apply_url    = "https://jobs.ashbyhq.com/harbor-mesh/role",
				why_fits     = "Deep overlap with Go, Kubernetes, and Postgres.",
			},
		}
	}
	snap := model.Workspace_Snapshot{
		schema_version = 3,
		exported_at    = "2026-12-29T10:30:00Z",
		profile        = model.Profile{slug = "devon", display_name = "Devon Park", first_name = "Devon"},
		roles          = entries,
	}

	start := time.now()
	sealed, serr := seal_backup_bundle(snap, &c, "", context.temp_allocator)
	testing.expect_value(t, serr, sec.Sec_Error.None)
	opened, oerr, omsg := open_backup_bundle(sealed, &c, "", context.temp_allocator)
	elapsed_ms := time.duration_milliseconds(time.since(start))

	fmt.printf("wabak_500_roles_roundtrip: %.3f ms (bytes=%d, roles=%d, budget 20.0 ms)\n", elapsed_ms, len(sealed), len(opened.roles))
	testing.expectf(t, oerr == .None, "wabak open failed: %s", omsg)
	testing.expect_value(t, len(opened.roles), 500)
	when ODIN_OPTIMIZATION_MODE >= .Speed {
		testing.expectf(t, elapsed_ms < 20.0, "500-role WABAK roundtrip exceeded 20.0 ms budget: %.3f ms", elapsed_ms)
	}
}
