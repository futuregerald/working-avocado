package ai

import "core:mem"
import "core:net"
import "core:strings"
import jnet "jatelo:net"

DNS_Resolver_Proc :: #type proc(user: rawptr, host: string, allocator: mem.Allocator) -> ([]net.Address, bool)

Guard_Error :: enum u8 {
	None,
	Invalid_URL,
	Scheme_Blocked,
	Loopback_Not_Allowed,
	Private_IP_Blocked,
	DNS_Failed,
}

@(private="file")
check_ip4 :: proc(ip4: net.IP4_Address, allow_loopback: bool) -> (blocked: bool, is_loopback: bool) {
	a := ip4[0]
	b := ip4[1]
	c := ip4[2]

	if a == 0 {
		return true, false
	}
	if a == 127 {
		return !allow_loopback, true
	}
	if a == 10 {
		return true, false
	}
	if a == 172 && b >= 16 && b <= 31 {
		return true, false
	}
	if a == 192 && b == 168 {
		return true, false
	}
	if a == 100 && b >= 64 && b <= 127 {
		return true, false
	}
	if a == 169 && b == 254 {
		return true, false
	}
	if a == 192 && b == 0 && (c == 0 || c == 2) {
		return true, false
	}
	if a == 198 && (b == 18 || b == 19) {
		return true, false
	}
	if a == 198 && b == 51 && c == 100 {
		return true, false
	}
	if a == 203 && b == 0 && c == 113 {
		return true, false
	}
	if a >= 224 {
		return true, false
	}
	return false, false
}

is_blocked_ip :: proc(addr: net.Address, allow_loopback: bool) -> (blocked: bool, is_loopback: bool) {
	switch a in addr {
	case net.IP4_Address:
		return check_ip4(a, allow_loopback)
	case net.IP6_Address:
		bytes := transmute([16]u8)a
		all_zero := true
		for v in bytes {
			if v != 0 {
				all_zero = false
				break
			}
		}
		if all_zero {
			return true, false
		}
		is_v6_loop := true
		for i in 0 ..< 15 {
			if bytes[i] != 0 {
				is_v6_loop = false
				break
			}
		}
		if is_v6_loop && bytes[15] == 1 {
			return !allow_loopback, true
		}

		is_v4_mapped := true
		for i in 0 ..< 10 {
			if bytes[i] != 0 {
				is_v4_mapped = false
				break
			}
		}
		if is_v4_mapped && bytes[10] == 0xff && bytes[11] == 0xff {
			blocked_v4, _ := check_ip4(net.IP4_Address{bytes[12], bytes[13], bytes[14], bytes[15]}, false)
			return blocked_v4, false
		}

		is_v4_compat := true
		for i in 0 ..< 12 {
			if bytes[i] != 0 {
				is_v4_compat = false
				break
			}
		}
		if is_v4_compat {
			return true, false
		}

		is_nat64_wk := bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xff && bytes[3] == 0x9b
		if is_nat64_wk {
			if bytes[4] == 0x00 && bytes[5] == 0x01 {
				return true, false
			}
			zeros_mid := true
			for i in 4 ..< 12 {
				if bytes[i] != 0 {
					zeros_mid = false
					break
				}
			}
			if zeros_mid {
				blocked_v4, _ := check_ip4(net.IP4_Address{bytes[12], bytes[13], bytes[14], bytes[15]}, false)
				return blocked_v4, false
			}
			return true, false
		}

		if (bytes[0] & 0xfe) == 0xfc {
			return true, false
		}
		if bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80 {
			return true, false
		}
		if bytes[0] == 0xff {
			return true, false
		}
		if bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x0d && bytes[3] == 0xb8 {
			return true, false
		}
		if bytes[0] == 0x20 && bytes[1] == 0x02 {
			return true, false
		}
		cat := net.classify_address(addr)
		if cat != .Global_Unicast {
			return true, cat == .Loopback
		}
		return false, false
	}
	return true, false
}

@(private="file")
is_all_digits :: proc(s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	for i in 0 ..< len(s) {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}

@(private="file")
is_hex_digits :: proc(s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	for i in 0 ..< len(s) {
		ch := s[i]
		ok := (ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f') || (ch >= 'A' && ch <= 'F')
		if !ok {
			return false
		}
	}
	return true
}

@(private="file")
looks_like_non_canonical_ipv4 :: proc(host: string) -> bool {
	if len(host) == 0 {
		return false
	}
	parts := strings.split(host, ".", context.temp_allocator)
	if len(parts) == 0 || len(parts) > 4 {
		return false
	}
	all_numeric := true
	has_non_canon := len(parts) != 4
	for part in parts {
		if len(part) == 0 {
			return true
		}
		if strings.has_prefix(part, "0x") || strings.has_prefix(part, "0X") {
			if is_hex_digits(part[2:]) {
				has_non_canon = true
				continue
			}
			all_numeric = false
			break
		}
		if !is_all_digits(part) {
			all_numeric = false
			break
		}
		if len(part) > 1 && part[0] == '0' {
			has_non_canon = true
		}
	}
	return all_numeric && has_non_canon
}

validate_model_id :: proc(model: string) -> bool {
	if len(model) == 0 || len(model) > 128 {
		return false
	}
	if strings.contains(model, "..") || strings.contains(model, "//") {
		return false
	}
	if model[0] == '/' || model[len(model) - 1] == '/' {
		return false
	}
	for i in 0 ..< len(model) {
		ch := model[i]
		ok := (ch >= 'a' && ch <= 'z') ||
			(ch >= 'A' && ch <= 'Z') ||
			(ch >= '0' && ch <= '9') ||
			ch == '.' || ch == '_' || ch == ':' || ch == '-' || ch == '/'
		if !ok {
			return false
		}
	}
	return true
}

validate_thinking_level :: proc(level: string) -> bool {
	t := strings.to_lower(strings.trim_space(level), context.temp_allocator)
	switch t {
	case "", "default", "off", "low", "medium", "high", "xhigh":
		return true
	}
	return false
}

validate_endpoint_url :: proc(
	raw_url: string,
	allow_local_loopback: bool = false,
	resolver: DNS_Resolver_Proc = nil,
	resolver_user: rawptr = nil,
) -> (Guard_Error, string) {
	trimmed := strings.trim_space(raw_url)
	if len(trimmed) == 0 || len(trimmed) > 2048 {
		return .Invalid_URL, "Endpoint URL is empty or too long"
	}
	for i in 0 ..< len(trimmed) {
		ch := trimmed[i]
		if ch <= 0x20 || ch == 0x7f {
			return .Invalid_URL, "Endpoint URL contains invalid whitespace or control characters"
		}
	}
	if strings.contains_any(trimmed, "?#@") {
		return .Invalid_URL, "Custom base URL cannot contain query parameters, fragments, or userinfo"
	}

	parsed, perr, _ := jnet.parse_url(trimmed)
	if perr != .None || len(parsed.host) == 0 {
		return .Invalid_URL, "Invalid endpoint URL"
	}

	scheme := strings.to_lower(parsed.scheme, context.temp_allocator)
	if scheme != "https" && scheme != "http" {
		return .Scheme_Blocked, "Only HTTPS endpoints are permitted"
	}

	host := strings.to_lower(parsed.host, context.temp_allocator)
	if strings.has_suffix(host, ".") {
		return .Invalid_URL, "Trailing dot hostnames are not permitted"
	}
	if looks_like_non_canonical_ipv4(host) {
		return .Private_IP_Blocked, "Non-canonical IPv4 hostnames are not permitted"
	}

	unwrapped_host := host
	if strings.has_prefix(host, "[") && strings.has_suffix(host, "]") && len(host) > 2 {
		unwrapped_host = host[1:len(host) - 1]
	}

	is_http := scheme == "http"
	if addr := net.parse_address(unwrapped_host); addr != nil {
		blocked, is_loop := is_blocked_ip(addr, allow_local_loopback)
		if is_http && !is_loop {
			return .Scheme_Blocked, "Plain HTTP is only allowed for local loopback endpoints"
		}
		if blocked {
			if is_loop {
				return .Loopback_Not_Allowed, "Local loopback access is disabled in Private & Local settings"
			}
			return .Private_IP_Blocked, "Private, link-local, or reserved IP addresses are blocked"
		}
		return .None, ""
	}

	if is_http {
		if !allow_local_loopback {
			return .Scheme_Blocked, "Plain HTTP is only allowed for local loopback endpoints when enabled"
		}
		if host != "localhost" {
			return .Scheme_Blocked, "Plain HTTP is restricted strictly to localhost or loopback IPs"
		}
	}

	addrs: []net.Address
	resolved_ok: bool
	if resolver != nil {
		addrs, resolved_ok = resolver(resolver_user, host, context.temp_allocator)
	} else {
		addrs, resolved_ok = os_resolve_host_ips(host, context.temp_allocator)
	}
	if !resolved_ok || len(addrs) == 0 {
		return .DNS_Failed, "Failed to resolve endpoint hostname"
	}

	for a in addrs {
		blocked, is_loop := is_blocked_ip(a, allow_local_loopback)
		if is_http && !is_loop {
			return .Scheme_Blocked, "Plain HTTP hostname resolved to a non-loopback address"
		}
		if blocked {
			if is_loop {
				return .Loopback_Not_Allowed, "Endpoint resolved to loopback while local loopback is disabled"
			}
			return .Private_IP_Blocked, "Endpoint hostname resolved to a blocked private or reserved IP"
		}
	}
	return .None, ""
}

validate_web_fetch_url_static :: proc(raw_url: string) -> (Guard_Error, string, string, bool) {
	trimmed := strings.trim_space(raw_url)
	if len(trimmed) == 0 || len(trimmed) > 4096 {
		return .Invalid_URL, "URL is empty or exceeds maximum length", "", false
	}
	for i in 0 ..< len(trimmed) {
		ch := trimmed[i]
		if ch <= 0x20 || ch == 0x7f {
			return .Invalid_URL, "URL contains invalid whitespace or control characters", "", false
		}
	}

	scheme_sep := strings.index(trimmed, "://")
	if scheme_sep <= 0 {
		return .Scheme_Blocked, "Only HTTPS URLs are permitted", "", false
	}
	rest := trimmed[scheme_sep + 3:]
	auth_end := len(rest)
	for i in 0 ..< len(rest) {
		ch := rest[i]
		if ch == '/' || ch == '?' || ch == '#' {
			auth_end = i
			break
		}
	}
	authority := rest[:auth_end]
	if len(authority) == 0 {
		return .Invalid_URL, "Invalid URL authority or forbidden userinfo", "", false
	}
	for i in 0 ..< len(authority) {
		ch := authority[i]
		if ch == '@' || ch == '\\' || ch <= 0x20 || ch >= 0x7f {
			return .Invalid_URL, "Invalid URL authority or forbidden userinfo", "", false
		}
	}

	parsed, perr, _ := jnet.parse_url(trimmed)
	if perr != .None || len(parsed.host) == 0 {
		if perr == .Scheme_Blocked {
			return .Scheme_Blocked, "Only HTTPS URLs are permitted", "", false
		}
		return .Invalid_URL, "Invalid web fetch URL", "", false
	}

	scheme := strings.to_lower(parsed.scheme, context.temp_allocator)
	if scheme != "https" {
		return .Scheme_Blocked, "Only HTTPS URLs are permitted for web discovery", "", false
	}

	host := strings.to_lower(parsed.host, context.temp_allocator)
	if strings.has_suffix(host, ".") {
		return .Invalid_URL, "Trailing dot hostnames are not permitted", "", false
	}
	if host == "localhost" ||
		strings.has_suffix(host, ".localhost") ||
		strings.has_suffix(host, ".local") ||
		strings.has_suffix(host, ".internal") {
		return .Private_IP_Blocked, "Local or internal hostnames are blocked", "", false
	}
	if looks_like_non_canonical_ipv4(host) {
		return .Private_IP_Blocked, "Non-canonical IPv4 hostnames are not permitted", "", false
	}

	unwrapped_host := host
	if strings.has_prefix(host, "[") && strings.has_suffix(host, "]") && len(host) > 2 {
		unwrapped_host = host[1:len(host) - 1]
	}

	if addr := net.parse_address(unwrapped_host); addr != nil {
		blocked, is_loop := is_blocked_ip(addr, false)
		if blocked {
			if is_loop {
				return .Loopback_Not_Allowed, "Loopback addresses are blocked for web discovery", "", false
			}
			return .Private_IP_Blocked, "Private, link-local, or reserved IP addresses are blocked", "", false
		}
		return .None, "", host, true
	}

	return .None, "", host, false
}

validate_web_fetch_url :: proc(
	raw_url: string,
	resolver: DNS_Resolver_Proc = nil,
	resolver_user: rawptr = nil,
) -> (Guard_Error, string) {
	gerr, gmsg, host, is_literal_ip := validate_web_fetch_url_static(raw_url)
	if gerr != .None {
		return gerr, gmsg
	}
	if is_literal_ip {
		return .None, ""
	}

	addrs: []net.Address
	resolved_ok: bool
	if resolver != nil {
		addrs, resolved_ok = resolver(resolver_user, host, context.temp_allocator)
	} else {
		addrs, resolved_ok = os_resolve_host_ips(host, context.temp_allocator)
	}
	if !resolved_ok || len(addrs) == 0 {
		return .DNS_Failed, "Failed to resolve web hostname"
	}

	for a in addrs {
		blocked, is_loop := is_blocked_ip(a, false)
		if blocked {
			if is_loop {
				return .Loopback_Not_Allowed, "Hostname resolved to loopback address"
			}
			return .Private_IP_Blocked, "Hostname resolved to a blocked private or reserved IP"
		}
	}
	return .None, ""
}

is_loopback_endpoint_url :: proc(
	raw_url: string,
	resolver: DNS_Resolver_Proc = nil,
	resolver_user: rawptr = nil,
) -> bool {
	trimmed := strings.trim_space(raw_url)
	if len(trimmed) == 0 {
		return false
	}
	ge, _ := validate_endpoint_url(trimmed, true, resolver, resolver_user)
	if ge != .None {
		return false
	}
	parsed, perr, _ := jnet.parse_url(trimmed)
	if perr != .None || len(parsed.host) == 0 {
		return false
	}
	host := strings.to_lower(parsed.host, context.temp_allocator)
	unwrapped := host
	if strings.has_prefix(host, "[") && strings.has_suffix(host, "]") && len(host) > 2 {
		unwrapped = host[1:len(host) - 1]
	}
	if addr := net.parse_address(unwrapped); addr != nil {
		blocked, is_loop := is_blocked_ip(addr, true)
		return !blocked && is_loop
	}
	if host != "localhost" {
		return false
	}
	addrs: []net.Address
	ok: bool
	if resolver != nil {
		addrs, ok = resolver(resolver_user, host, context.temp_allocator)
	} else {
		addrs, ok = os_resolve_host_ips(host, context.temp_allocator)
	}
	if !ok || len(addrs) == 0 {
		return false
	}
	for a in addrs {
		blocked, is_loop := is_blocked_ip(a, true)
		if blocked || !is_loop {
			return false
		}
	}
	return true
}
