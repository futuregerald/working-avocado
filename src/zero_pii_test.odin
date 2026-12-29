package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"

@(private="file")
is_email_local_char :: proc(c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
		c == '.' || c == '_' || c == '%' || c == '+' || c == '-'
}

@(private="file")
is_domain_char :: proc(c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '.' || c == '-'
}

@(private="file")
is_allowed_public_email_domain :: proc(domain_lower: string) -> bool {
	return domain_lower == "example.com" ||
		domain_lower == "example.org" ||
		domain_lower == "example.net" ||
		domain_lower == "localhost"
}

@(private="file")
contains_disallowed_email :: proc(content: string) -> (string, bool) {
	n := len(content)
	for i := 0; i < n; i += 1 {
		if content[i] != '@' {
			continue
		}
		l := i - 1
		for l >= 0 && is_email_local_char(content[l]) {
			l -= 1
		}
		local_start := l + 1
		if local_start >= i {
			continue
		}
		r := i + 1
		for r < n && is_domain_char(content[r]) {
			r += 1
		}
		domain := content[i + 1:r]
		if len(domain) < 3 || strings.index_byte(domain, '.') <= 0 || domain[len(domain) - 1] == '.' {
			continue
		}
		dot_idx := strings.last_index_byte(domain, '.')
		if dot_idx < 0 || len(domain) - dot_idx - 1 < 2 {
			continue
		}
		tld := domain[dot_idx + 1:]
		all_alpha := true
		for j in 0 ..< len(tld) {
			ch := tld[j]
			if !((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z')) {
				all_alpha = false
				break
			}
		}
		if !all_alpha {
			continue
		}
		domain_lower := strings.to_lower(domain, context.temp_allocator)
		if !is_allowed_public_email_domain(domain_lower) {
			return content[local_start:r], true
		}
	}
	return "", false
}

@(private="file")
contains_hardcoded_home_path :: proc(content: string) -> (string, bool) {
	lower := strings.to_lower(content, context.temp_allocator)
	prefixes := [4]string{"/users/", "/home/", `c:\users\`, "c:/users/"}
	for pref in prefixes {
		idx := 0
		for idx < len(lower) {
			rel := strings.index(lower[idx:], pref)
			if rel < 0 {
				break
			}
			pos := idx + rel
			seg_start := pos + len(pref)
			seg_end := seg_start
			for seg_end < len(content) {
				ch := content[seg_end]
				if ch == '/' || ch == '\\' || ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r' || ch == '"' || ch == '\'' || ch == ')' || ch == '`' {
					break
				}
				seg_end += 1
			}
			seg := content[seg_start:seg_end]
			seg_lower := strings.to_lower(seg, context.temp_allocator)
			if len(seg) > 0 && seg[0] != '<' && seg[0] != '$' && seg_lower != "shared" && seg_lower != "public" {
				return content[pos:seg_end], true
			}
			idx = seg_end if seg_end > pos else pos + 1
		}
	}
	return "", false
}

@(private="file")
contains_live_gsheet_url :: proc(content: string) -> bool {
	needle := "docs.google.com/spreadsheets/d/"
	idx := 0
	for idx < len(content) {
		rel := strings.index(content[idx:], needle)
		if rel < 0 {
			return false
		}
		start := idx + rel + len(needle)
		count := 0
		for start + count < len(content) {
			ch := content[start + count]
			ok := (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '_' || ch == '-'
			if !ok {
				break
			}
			count += 1
		}
		if count >= 20 {
			return true
		}
		idx = start + count
	}
	return false
}

@(private="file")
contains_aws_access_key :: proc(content: string) -> bool {
	pref := strings.concatenate([]string{"AK", "IA"}, context.temp_allocator)
	idx := 0
	for idx < len(content) {
		rel := strings.index(content[idx:], pref)
		if rel < 0 {
			return false
		}
		start := idx + rel + 4
		if start + 16 <= len(content) {
			all_ok := true
			for j in 0 ..< 16 {
				ch := content[start + j]
				if !((ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9')) {
					all_ok = false
					break
				}
			}
			if all_ok {
				return true
			}
		}
		idx = idx + rel + 4
	}
	return false
}

scan_text_for_pii_or_secrets :: proc(path: string, content: string, extra_denylist: []string) -> (violation: string, ok: bool) {
	if strings.contains(content, "-----BEGIN ") && strings.contains(content, "PRIVATE KEY-----") {
		return fmt.tprintf("%s: contains private key material", path), false
	}

	secret_prefixes := [14]string{
		strings.concatenate([]string{"sk-", "ant-"}, context.temp_allocator),
		strings.concatenate([]string{"sk-", "proj-"}, context.temp_allocator),
		strings.concatenate([]string{"sk-", "svcacct-"}, context.temp_allocator),
		strings.concatenate([]string{"AIza", "Sy"}, context.temp_allocator),
		strings.concatenate([]string{"gh", "p_"}, context.temp_allocator),
		strings.concatenate([]string{"gh", "o_"}, context.temp_allocator),
		strings.concatenate([]string{"gh", "u_"}, context.temp_allocator),
		strings.concatenate([]string{"gh", "s_"}, context.temp_allocator),
		strings.concatenate([]string{"gh", "r_"}, context.temp_allocator),
		strings.concatenate([]string{"github_", "pat_"}, context.temp_allocator),
		strings.concatenate([]string{"xox", "b-"}, context.temp_allocator),
		strings.concatenate([]string{"xox", "p-"}, context.temp_allocator),
		strings.concatenate([]string{"xap", "p-"}, context.temp_allocator),
		strings.concatenate([]string{"ops_", "eyJ"}, context.temp_allocator),
	}
	for sp in secret_prefixes {
		if strings.contains(content, sp) {
			return fmt.tprintf("%s: contains forbidden token prefix %s", path, sp), false
		}
	}
	if contains_aws_access_key(content) {
		return fmt.tprintf("%s: contains cloud access key", path), false
	}

	if bad_email, found := contains_disallowed_email(content); found {
		return fmt.tprintf("%s: contains non-example email %s", path, bad_email), false
	}

	if bad_path, found := contains_hardcoded_home_path(content); found {
		return fmt.tprintf("%s: contains hardcoded user home path %s", path, bad_path), false
	}

	if contains_live_gsheet_url(content) {
		return fmt.tprintf("%s: contains live spreadsheet document ID", path), false
	}

	if len(extra_denylist) > 0 {
		lower_content := strings.to_lower(content, context.temp_allocator)
		for raw_term in extra_denylist {
			term := strings.trim_space(raw_term)
			if len(term) == 0 || term[0] == '#' {
				continue
			}
			term_lower := strings.to_lower(term, context.temp_allocator)
			if strings.contains(lower_content, term_lower) {
				return fmt.tprintf("%s: matched local PII denylist term", path), false
			}
		}
	}

	return "", true
}

scan_ui_source_for_slop :: proc(path: string, content: string) -> (violation: string, ok: bool) {
	i := 0
	for i < len(content) {
		r, sz := utf8.decode_rune_in_string(content[i:])
		if sz <= 0 {
			sz = 1
		}
		if (r >= 0x1F300 && r <= 0x1FAFF) || (r >= 0x2600 && r <= 0x27BF) {
			return fmt.tprintf("%s: contains forbidden UI emoji rune U+%X", path, u32(r)), false
		}
		i += sz
	}

	forbidden_copy := [6]string{
		"macOS",
		"Finder",
		"Windows Explorer",
		"Spotlight",
		"Touch ID",
		"Windows Hello",
	}
	for phrase in forbidden_copy {
		if strings.contains(content, phrase) {
			return fmt.tprintf("%s: contains OS-specific UI copy %q", path, phrase), false
		}
	}
	return "", true
}

@(private="file")
load_local_denylist :: proc(allocator := context.temp_allocator) -> []string {
	data, err := os.read_entire_file_from_path(".private/pii-denylist.txt", allocator)
	if err != nil || len(data) == 0 {
		return nil
	}
	lines := strings.split_lines(string(data), allocator)
	out := make([dynamic]string, 0, len(lines), allocator)
	for ln in lines {
		t := strings.trim_space(ln)
		if len(t) > 0 && t[0] != '#' {
			append(&out, t)
		}
	}
	return out[:]
}

@(private="file")
is_skipped_dir :: proc(name: string) -> bool {
	return name == ".git" || name == ".private" || name == "build" || name == "bin" || name == "dist"
}

@(private="file")
is_text_file_ext :: proc(path: string) -> bool {
	exts := [?]string{
		".odin", ".md", ".sh", ".html", ".css", ".js", ".ts", ".json", ".txt",
		".yml", ".yaml", ".toml", ".env", ".pem", ".key", ".csv", ".sql",
		".py", ".rb", ".go", ".plist", ".cfg", ".ini",
	}
	for ext in exts {
		if strings.has_suffix(path, ext) {
			return true
		}
	}
	base := os.base(path)
	return base == "Makefile" || base == "LICENSE" || base == ".gitignore" || strings.has_prefix(base, ".env")
}

@(private="file")
collect_repo_files :: proc(dir: string, out: ^[dynamic]string, allocator := context.temp_allocator) {
	entries, err := os.read_all_directory_by_path(dir, allocator)
	if err != nil {
		return
	}
	for e in entries {
		if is_skipped_dir(e.name) {
			continue
		}
		full := e.name if dir == "." else strings.concatenate([]string{dir, "/", e.name}, allocator)
		if full == "docs/plans" {
			continue
		}
		if e.type == .Directory {
			collect_repo_files(full, out, allocator)
		} else if e.type == .Regular && is_text_file_ext(full) {
			append(out, full)
		}
	}
}

@(test)
test_zero_pii_scanner_rules :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	_, ok_clean := scan_text_for_pii_or_secrets("sample.odin", "devon.park@example.com ~/Documents/Resume.pdf", nil)
	testing.expect(t, ok_clean)

	_, ok_email := scan_text_for_pii_or_secrets("bad.odin", "contact person@company.io now", nil)
	testing.expect(t, !ok_email)

	bad_tok := strings.concatenate([]string{"key = \"sk-", "ant-1234567890\""}, context.temp_allocator)
	_, ok_tok := scan_text_for_pii_or_secrets("bad.odin", bad_tok, nil)
	testing.expect(t, !ok_tok)

	_, ok_home := scan_text_for_pii_or_secrets("bad.odin", "path := \"/Users/someone/docs/resume.pdf\"", nil)
	testing.expect(t, !ok_home)

	_, ok_home_ci := scan_text_for_pii_or_secrets("bad.odin", "path := \"c:/users/someone/docs/resume.pdf\"", nil)
	testing.expect(t, !ok_home_ci)

	_, ok_home_adj := scan_text_for_pii_or_secrets("bad.odin", "/Users/<user>/Users/alice/doc", nil)
	testing.expect(t, !ok_home_adj)

	bad_aws := strings.concatenate([]string{"AK", "IAIOSFODNN7EXAMPLE"}, context.temp_allocator)
	_, ok_aws := scan_text_for_pii_or_secrets("bad.odin", bad_aws, nil)
	testing.expect(t, !ok_aws)

	bad_gho := strings.concatenate([]string{"gh", "o_1234567890abcdef"}, context.temp_allocator)
	_, ok_gho := scan_text_for_pii_or_secrets("bad.odin", bad_gho, nil)
	testing.expect(t, !ok_gho)

	_, ok_sheet := scan_text_for_pii_or_secrets("bad.odin", "https://docs.google.com/spreadsheets/d/1AbCdEfGhIjKlMnOpQrStUvWxYz012345/edit", nil)
	testing.expect(t, !ok_sheet)

	deny := [1]string{"SecretCodename42"}
	_, ok_deny := scan_text_for_pii_or_secrets("bad.odin", "hello secretcodename42 world", deny[:])
	testing.expect(t, !ok_deny)
}

@(test)
test_zero_pii_tracked_files :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	denylist := load_local_denylist(context.temp_allocator)
	files := make([dynamic]string, 0, 64, context.temp_allocator)
	collect_repo_files(".", &files, context.temp_allocator)
	testing.expect(t, len(files) > 0)

	for path in files {
		data, err := os.read_entire_file_from_path(path, context.temp_allocator)
		if err != nil {
			continue
		}
		if path == "src/zero_pii_test.odin" {
			continue
		}
		violation, ok := scan_text_for_pii_or_secrets(path, string(data), denylist)
		testing.expectf(t, ok, "PII/secret violation: %s", violation)
	}
}

@(test)
test_zero_slop_and_os_neutral_ui_copy :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	_, ok_clean := scan_ui_source_for_slop("ui.odin", "Private on this device · System Keychain · Ctrl+K")
	testing.expect(t, ok_clean)

	_, ok_os := scan_ui_source_for_slop("ui.odin", "Reveal in Finder")
	testing.expect(t, !ok_os)

	_, ok_touch := scan_ui_source_for_slop("ui.odin", "Unlock with Touch ID")
	testing.expect(t, !ok_touch)

	emoji_bytes := [4]u8{0xF0, 0x9F, 0xA5, 0x91}
	_, ok_emoji := scan_ui_source_for_slop("ui.odin", string(emoji_bytes[:]))
	testing.expect(t, !ok_emoji)

	if !os.exists("src/ui") {
		return
	}
	ui_files := make([dynamic]string, 0, 16, context.temp_allocator)
	collect_repo_files("src/ui", &ui_files, context.temp_allocator)
	for path in ui_files {
		if !strings.has_suffix(path, ".odin") || strings.has_suffix(path, "_test.odin") {
			continue
		}
		data, err := os.read_entire_file_from_path(path, context.temp_allocator)
		if err != nil {
			continue
		}
		violation, ok := scan_ui_source_for_slop(path, string(data))
		testing.expectf(t, ok, "UI slop/OS violation: %s", violation)
	}
}
