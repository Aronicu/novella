package main

import "core:testing"

@(test)
test_tray_status_formatting :: proc(t: ^testing.T) {
	testing.expect(t, len(NOVELLA_VERSION) > 0)
	testing.expect_value(t, tray_version_label("release-2026-12b"), "Novella release-2026-12b")
	testing.expect_value(t, tray_tooltip_text(.Running, 3000, 0, "dev-2026-12-abc1234"), "Novella (dev-2026-12-abc1234) - Running (port 3000)")
	testing.expect_value(t, tray_tooltip_text(.Starting, 8080, 0, "dev-2026-12-abc1234"), "Novella (dev-2026-12-abc1234) - Starting (port 8080)...")
	testing.expect_value(t, tray_tooltip_text(.Retrying, 3000, 2, "dev-2026-12-abc1234"), "Novella (dev-2026-12-abc1234) - Restarting (2/3)...")
	testing.expect_value(t, tray_tooltip_text(.Stopped, 3000, 0, "dev-2026-12-abc1234"), "Novella (dev-2026-12-abc1234) - Stopped")

	testing.expect_value(t, tray_status_label(.Running, 3000, 0), "Server: Running (port 3000)")
	testing.expect_value(t, tray_status_label(.Stopped, 3000, 0), "Server: Stopped")
}

@(test)
test_parse_server_ipc_line :: proc(t: ^testing.T) {
	k1, m1, ok1 := parse_server_ipc_line("READY")
	testing.expect(t, ok1)
	testing.expect_value(t, k1, Server_Event_Kind.Ready)
	testing.expect_value(t, m1, "")

	k2, m2, ok2 := parse_server_ipc_line("ERR port in use")
	testing.expect(t, ok2)
	testing.expect_value(t, k2, Server_Event_Kind.Error_Line)
	testing.expect_value(t, m2, "port in use")

	k3, m3, ok3 := parse_server_ipc_line("SCAN_OK 5")
	testing.expect(t, ok3)
	testing.expect_value(t, k3, Server_Event_Kind.Scan_Ok)
	testing.expect_value(t, m3, "5")

	k4, m4, ok4 := parse_server_ipc_line("SCAN_ERR failed")
	testing.expect(t, ok4)
	testing.expect_value(t, k4, Server_Event_Kind.Scan_Err)
	testing.expect_value(t, m4, "failed")

	_, _, ok5 := parse_server_ipc_line("UNKNOWN")
	testing.expect(t, !ok5)
}
