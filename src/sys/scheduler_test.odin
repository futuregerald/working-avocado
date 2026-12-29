package sys

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "../model"

@(test)
test_os_scheduler_renderers_escaping_and_injection_rejection :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	sched := model.Hunt_Schedule{
		id             = 3,
		name           = "Morning <Hunt> & Check",
		cadence        = .Weekdays,
		run_hour       = 8,
		run_minute     = 15,
		weekday        = 1,
		interval_hours = 24,
		enabled        = true,
	}

	plist, pok := render_launchd_plist_xml("/opt/working-avocado/bin/working-avocado", "/opt/working-avocado/data/wa.db", "main-desk", sched, context.allocator)
	testing.expect(t, pok)
	defer delete(plist)
	testing.expect(t, strings.contains(plist, "<string>--run-scheduled</string>"))
	testing.expect(t, strings.contains(plist, "<string>--db=/opt/working-avocado/data/wa.db</string>"))
	testing.expect(t, strings.contains(plist, "<string>--profile=main-desk</string>"))
	testing.expect(t, strings.contains(plist, "<key>Weekday</key>\n      <integer>1</integer>"))
	testing.expect(t, strings.contains(plist, "<key>Weekday</key>\n      <integer>5</integer>"))

	svc, tmr, sok := render_systemd_user_units("/opt/working-avocado/bin/working-avocado", "/opt/working-avocado/100%data/wa.db", "main-desk", sched, context.allocator)
	testing.expect(t, sok)
	defer delete(svc)
	defer delete(tmr)
	testing.expect(t, strings.contains(svc, `ExecStart="/opt/working-avocado/bin/working-avocado" --run-scheduled "--db=/opt/working-avocado/100%%data/wa.db" "--profile=main-desk"`))
	testing.expect(t, strings.contains(tmr, "OnCalendar=Mon..Fri *-*-* 08:15:00"))
	testing.expect(t, strings.contains(tmr, "Persistent=true"))

	wxml, wok := render_windows_task_xml(`C:\Tools\working-avocado.exe`, `C:\Tools\wa-data\wa.db`, "main-desk", sched, context.allocator)
	testing.expect(t, wok)
	defer delete(wxml)
	testing.expect(t, strings.contains(wxml, "Morning &lt;Hunt&gt; &amp; Check"))
	testing.expect(t, strings.contains(wxml, `<Command>C:\Tools\working-avocado.exe</Command>`))
	testing.expect(t, strings.contains(wxml, `--run-scheduled --db=&quot;C:\Tools\wa-data\wa.db&quot; --profile=main-desk`))

	_, bad1 := render_launchd_plist_xml("/opt/wa; rm -rf /", "/tmp/wa.db", "main", sched, context.temp_allocator)
	testing.expect(t, !bad1)
	_, bad2 := render_launchd_plist_xml("/opt/wa", "/tmp/../evil.db", "main", sched, context.temp_allocator)
	testing.expect(t, !bad2)
	_, _, bad3 := render_systemd_user_units("/opt/wa", "/tmp/wa.db\nExecStart=/bin/sh", "main", sched, context.temp_allocator)
	testing.expect(t, !bad3)
	_, bad4 := render_windows_task_xml(`C:\Tools\wa.exe`, `C:\Tools\wa.db`, "bad/slug", sched, context.temp_allocator)
	testing.expect(t, !bad4)
}

@(test)
test_os_scheduler_export_atomic_files :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	dir := fmt.tprintf("/tmp/wa-sched-export-%d", os.get_pid())
	defer _ = os.remove_all(dir)

	sched := model.Hunt_Schedule{
		id             = 2,
		name           = "Interval Hunt",
		cadence        = .Interval_Hours,
		interval_hours = 6,
		enabled        = true,
	}

	paths_l, ok_l := export_os_schedule_artifacts(dir, "/opt/working-avocado/wa", "/tmp/wa.db", "desk", sched, .Launchd, context.allocator)
	testing.expect(t, ok_l)
	defer destroy_exported_paths(paths_l)
	testing.expect_value(t, len(paths_l), 1)
	testing.expect(t, os.exists(paths_l[0]))

	paths_s, ok_s := export_os_schedule_artifacts(dir, "/opt/working-avocado/wa", "/tmp/wa.db", "desk", sched, .Systemd_User, context.allocator)
	testing.expect(t, ok_s)
	defer destroy_exported_paths(paths_s)
	testing.expect_value(t, len(paths_s), 2)
	testing.expect(t, os.exists(paths_s[0]))
	testing.expect(t, os.exists(paths_s[1]))

	paths_w, ok_w := export_os_schedule_artifacts(dir, `C:\Tools\wa.exe`, `C:\Tools\wa.db`, "desk", sched, .Windows_Task, context.allocator)
	testing.expect(t, ok_w)
	defer destroy_exported_paths(paths_w)
	testing.expect_value(t, len(paths_w), 1)
	testing.expect(t, os.exists(paths_w[0]))
}
