package hunt

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:sync"
import "core:unicode/utf8"
import jnet "jatelo:net"
import "../ai"
import "../model"

MAX_FETCH_BYTES          :: 2 * 1024 * 1024
MAX_REDIRECT_HOPS        :: 3
DEFAULT_FETCH_TIMEOUT_MS :: i32(15_000)

Fetch_Options :: struct {
	transport:         jnet.Transport,
	dns_resolver:      ai.DNS_Resolver_Proc,
	dns_resolver_user: rawptr,
	timeout_ms:        i32,
	max_bytes:         int,
	cancel_flag:       ^bool,
}

Fetch_Result :: struct {
	ok:           bool,
	status_code:  int,
	final_url:    string,
	content_type: string,
	body:         string,
	err_msg:      string,
}

destroy_fetch_result :: proc(r: ^Fetch_Result, alloc := context.allocator) {
	if r == nil {
		return
	}
	if len(r.final_url) > 0 { delete(r.final_url, alloc); r.final_url = "" }
	if len(r.content_type) > 0 { delete(r.content_type, alloc); r.content_type = "" }
	if len(r.body) > 0 { delete(r.body, alloc); r.body = "" }
	if len(r.err_msg) > 0 { delete(r.err_msg, alloc); r.err_msg = "" }
}

canonicalize_job_url :: proc(raw_url: string, allocator := context.temp_allocator) -> string {
	return model.canonicalize_job_url(raw_url, allocator)
}

sanitize_discovered_https_url :: proc(raw_url: string, allocator := context.allocator) -> string {
	trimmed := strings.trim_space(raw_url)
	if len(trimmed) == 0 {
		return ""
	}
	gerr, _, _, _ := ai.validate_web_fetch_url_static(trimmed)
	if gerr != .None {
		return ""
	}
	return canonicalize_job_url(trimmed, allocator)
}

validate_board_slug :: proc(slug: string) -> bool {
	trimmed := strings.trim_space(slug)
	if len(trimmed) == 0 || len(trimmed) > 80 {
		return false
	}
	if trimmed == "." || trimmed[0] == '.' || trimmed[len(trimmed) - 1] == '.' {
		return false
	}
	if strings.contains(trimmed, "..") || strings.index_byte(trimmed, '/') >= 0 {
		return false
	}
	for i in 0 ..< len(trimmed) {
		ch := trimmed[i]
		ok := (ch >= 'a' && ch <= 'z') ||
			(ch >= 'A' && ch <= 'Z') ||
			(ch >= '0' && ch <= '9') ||
			ch == '.' || ch == '_' || ch == '-'
		if !ok {
			return false
		}
	}
	return true
}

validate_subdomain_slug :: proc(slug: string) -> bool {
	trimmed := strings.trim_space(slug)
	if len(trimmed) == 0 || len(trimmed) > 63 {
		return false
	}
	for i in 0 ..< len(trimmed) {
		ch := trimmed[i]
		is_alnum := (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9')
		if i == 0 || i == len(trimmed) - 1 {
			if !is_alnum {
				return false
			}
		} else {
			if !is_alnum && ch != '-' {
				return false
			}
		}
	}
	return true
}

@(private="file")
is_bidi_or_spoof_rune :: proc(r: rune) -> bool {
	if (r >= 0x202A && r <= 0x202E) || (r >= 0x2066 && r <= 0x2069) {
		return true
	}
	if r == 0x200E || r == 0x200F || r == 0x061C || r == 0xFEFF {
		return true
	}
	return false
}

sanitize_untrusted_text :: proc(
	raw: string,
	max_len: int = 0,
	multiline: bool = false,
	allocator := context.allocator,
) -> string {
	if len(raw) == 0 {
		return ""
	}
	sb: strings.Builder
	cap_hint := min(len(raw), max_len) if max_len > 0 else len(raw)
	strings.builder_init_len_cap(&sb, 0, cap_hint + 8, context.temp_allocator)

	i := 0
	n := len(raw)
	last_space := false
	for i < n {
		b := raw[i]
		if b == 0x1B {
			if i + 1 < n && raw[i + 1] == '[' {
				i += 2
				for i < n {
					c := raw[i]
					i += 1
					if c >= 0x40 && c <= 0x7E {
						break
					}
				}
				continue
			}
			if i + 1 < n && raw[i + 1] == ']' {
				i += 2
				for i < n {
					if raw[i] == 0x07 {
						i += 1
						break
					}
					if raw[i] == 0x1B && i + 1 < n && raw[i + 1] == '\\' {
						i += 2
						break
					}
					i += 1
				}
				continue
			}
			i += 1
			continue
		}
		if b < 0x20 || b == 0x7F {
			if multiline && b == '\n' {
				strings.write_byte(&sb, '\n')
				last_space = false
			} else if b == '\t' || (!multiline && (b == '\n' || b == '\r')) {
				if !last_space && strings.builder_len(sb) > 0 {
					strings.write_byte(&sb, ' ')
					last_space = true
				}
			}
			i += 1
			continue
		}
		if b < 0x80 {
			if b == ' ' {
				if !last_space && strings.builder_len(sb) > 0 {
					strings.write_byte(&sb, ' ')
					last_space = true
				}
			} else {
				strings.write_byte(&sb, b)
				last_space = false
			}
			i += 1
			continue
		}
		r, sz := utf8.decode_rune_in_string(raw[i:])
		if sz <= 0 {
			i += 1
			continue
		}
		i += sz
		if is_bidi_or_spoof_rune(r) {
			continue
		}
		strings.write_rune(&sb, r)
		last_space = false
	}

	cleaned := strings.trim_space(strings.to_string(sb))
	if max_len > 0 {
		return truncate_utf8(cleaned, max_len, allocator)
	}
	return strings.clone(cleaned, allocator) if len(cleaned) > 0 else ""
}

url_encode_query_component :: proc(s: string, allocator := context.temp_allocator) -> string {
	hex_digits := "0123456789ABCDEF"
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(s) * 2 + 8, allocator)
	for i in 0 ..< len(s) {
		ch := s[i]
		unreserved := (ch >= 'A' && ch <= 'Z') ||
			(ch >= 'a' && ch <= 'z') ||
			(ch >= '0' && ch <= '9') ||
			ch == '-' || ch == '.' || ch == '_' || ch == '~'
		if unreserved {
			strings.write_byte(&sb, ch)
		} else {
			strings.write_byte(&sb, '%')
			strings.write_byte(&sb, hex_digits[(ch >> 4) & 0x0F])
			strings.write_byte(&sb, hex_digits[ch & 0x0F])
		}
	}
	return strings.to_string(sb)
}

@(private="file")
find_header_value :: proc(headers: []jnet.Header, name: string) -> (string, bool) {
	for h in headers {
		if strings.equal_fold(h.name, name) {
			return strings.trim_space(h.value), true
		}
	}
	return "", false
}

@(private="file")
normalize_dot_segments :: proc(path: string, allocator := context.temp_allocator) -> string {
	parts := strings.split(path, "/", context.temp_allocator)
	stack := make([dynamic]string, 0, len(parts), context.temp_allocator)
	for seg in parts {
		if len(seg) == 0 || seg == "." {
			continue
		}
		if seg == ".." {
			if len(stack) > 0 {
				pop(&stack)
			}
			continue
		}
		append(&stack, seg)
	}
	if len(stack) == 0 {
		return strings.clone("/", allocator)
	}
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, len(path) + 4, allocator)
	for seg in stack {
		strings.write_byte(&sb, '/')
		strings.write_string(&sb, seg)
	}
	return strings.to_string(sb)
}

resolve_redirect_url :: proc(base_url: string, location: string, allocator := context.temp_allocator) -> string {
	loc := strings.trim_space(location)
	if len(loc) == 0 {
		return ""
	}
	if scheme_sep := strings.index(loc, "://"); scheme_sep > 0 {
		has_delim_before := false
		for i in 0 ..< scheme_sep {
			ch := loc[i]
			if ch == '/' || ch == '?' || ch == '#' {
				has_delim_before = true
				break
			}
		}
		if !has_delim_before {
			return strings.clone(loc, allocator)
		}
	}
	parsed, perr, _ := jnet.parse_url(base_url)
	if perr != .None || len(parsed.host) == 0 {
		return ""
	}
	if strings.has_prefix(loc, "//") {
		return strings.concatenate([]string{parsed.scheme, ":", loc}, allocator)
	}

	origin := ""
	is_default_port := (parsed.is_https && parsed.port == 443) || (!parsed.is_https && parsed.port == 80)
	host_disp := fmt.tprintf("[%s]", parsed.host) if parsed.is_ipv6 else parsed.host
	if is_default_port {
		origin = fmt.tprintf("%s://%s", parsed.scheme, host_disp)
	} else {
		origin = fmt.tprintf("%s://%s:%d", parsed.scheme, host_disp, parsed.port)
	}

	if loc[0] == '/' {
		return strings.concatenate([]string{origin, loc}, allocator)
	}

	base_path := parsed.path_and_query
	if q := strings.index_byte(base_path, '?'); q >= 0 {
		base_path = base_path[:q]
	}
	if loc[0] == '?' {
		return strings.concatenate([]string{origin, base_path, loc}, allocator)
	}

	dir_path := "/"
	if slash := strings.last_index_byte(base_path, '/'); slash >= 0 {
		dir_path = base_path[:slash + 1]
	}

	loc_path := loc
	loc_query := ""
	if q := strings.index_byte(loc, '?'); q >= 0 {
		loc_path = loc[:q]
		loc_query = loc[q:]
	}
	joined := strings.concatenate([]string{dir_path, loc_path}, context.temp_allocator)
	norm_path := normalize_dot_segments(joined, context.temp_allocator)
	return strings.concatenate([]string{origin, norm_path, loc_query}, allocator)
}

@(private="file")
is_redirect_status :: proc(code: int) -> bool {
	return code == 301 || code == 302 || code == 303 || code == 307 || code == 308
}

safe_http_request :: proc(method: jnet.Method, raw_url: string, opts: Fetch_Options, allocator := context.allocator) -> Fetch_Result {
	eff_transport := opts.transport
	if eff_transport.send == nil {
		eff_transport = jnet.default_transport()
	}
	eff_timeout := opts.timeout_ms if opts.timeout_ms > 0 else DEFAULT_FETCH_TIMEOUT_MS
	eff_max_bytes := opts.max_bytes if (opts.max_bytes > 0 && opts.max_bytes <= MAX_FETCH_BYTES) else MAX_FETCH_BYTES

	cur_url := strings.clone(strings.trim_space(raw_url), context.temp_allocator)
	for hop := 0; hop <= MAX_REDIRECT_HOPS; hop += 1 {
		if opts.cancel_flag != nil && sync.atomic_load(opts.cancel_flag) {
			return Fetch_Result{ok = false, err_msg = strings.clone("Request cancelled", allocator)}
		}
		gerr, gmsg := ai.validate_web_fetch_url(cur_url, opts.dns_resolver, opts.dns_resolver_user)
		if gerr != .None {
			return Fetch_Result{
				ok      = false,
				err_msg = strings.clone(gmsg if len(gmsg) > 0 else "URL blocked by security policy", allocator),
			}
		}

		hdrs := [2]jnet.Header{
			{name = "Accept", value = "application/json, text/html, application/xml, text/xml;q=0.9, */*;q=0.5"},
			{name = "User-Agent", value = "WorkingAvocado/1.0"},
		}
		req := jnet.Request{
			method                   = method,
			url                      = cur_url,
			headers                  = hdrs[:],
			timeout_ms               = eff_timeout,
			max_response_bytes       = eff_max_bytes,
			follow_redirects         = false,
			insecure_skip_tls_verify = false,
		}
		resp := eff_transport.send(eff_transport.user, req, opts.cancel_flag, context.temp_allocator)
		defer jnet.response_destroy(&resp)

		if resp.error != .None {
			msg := resp.error_msg if len(resp.error_msg) > 0 else "Network request failed"
			return Fetch_Result{
				ok          = false,
				status_code = resp.status_code,
				final_url   = strings.clone(cur_url, allocator),
				err_msg     = strings.clone(msg, allocator),
			}
		}
		if len(resp.body) > eff_max_bytes {
			return Fetch_Result{
				ok          = false,
				status_code = resp.status_code,
				final_url   = strings.clone(cur_url, allocator),
				err_msg     = strings.clone("Response exceeded maximum allowed size", allocator),
			}
		}

		if is_redirect_status(resp.status_code) {
			loc, has_loc := find_header_value(resp.headers[:], "Location")
			if !has_loc || len(loc) == 0 {
				return Fetch_Result{
					ok          = false,
					status_code = resp.status_code,
					final_url   = strings.clone(cur_url, allocator),
					err_msg     = strings.clone("Redirect response missing Location header", allocator),
				}
			}
			if hop == MAX_REDIRECT_HOPS {
				return Fetch_Result{
					ok          = false,
					status_code = resp.status_code,
					final_url   = strings.clone(cur_url, allocator),
					err_msg     = strings.clone("Too many redirects", allocator),
				}
			}
			next_url := resolve_redirect_url(cur_url, loc, context.temp_allocator)
			if len(next_url) == 0 {
				return Fetch_Result{
					ok          = false,
					status_code = resp.status_code,
					final_url   = strings.clone(cur_url, allocator),
					err_msg     = strings.clone("Invalid redirect target", allocator),
				}
			}
			cur_url = next_url
			continue
		}

		ct, _ := find_header_value(resp.headers[:], "Content-Type")
		ok := resp.status_code >= 200 && resp.status_code < 300
		err_msg := ""
		if !ok {
			err_msg = fmt.aprintf("HTTP %d", resp.status_code, allocator = allocator)
		}
		return Fetch_Result{
			ok           = ok,
			status_code  = resp.status_code,
			final_url    = strings.clone(cur_url, allocator),
			content_type = strings.clone(ct, allocator) if len(ct) > 0 else "",
			body         = strings.clone(string(resp.body), allocator) if len(resp.body) > 0 else "",
			err_msg      = err_msg,
		}
	}
	return Fetch_Result{ok = false, err_msg = strings.clone("Too many redirects", allocator)}
}

safe_http_get :: proc(raw_url: string, opts: Fetch_Options, allocator := context.allocator) -> Fetch_Result {
	return safe_http_request(.Get, raw_url, opts, allocator)
}

safe_http_head :: proc(raw_url: string, opts: Fetch_Options, allocator := context.allocator) -> Fetch_Result {
	return safe_http_request(.Head, raw_url, opts, allocator)
}
