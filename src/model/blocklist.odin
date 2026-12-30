package model

import "core:strings"

@(private="file")
ascii_lower_byte :: proc(b: u8) -> u8 {
	if b >= 'A' && b <= 'Z' {
		return b + 32
	}
	return b
}

wildcard_match_ci :: proc(pattern: string, text: string) -> bool {
	pat := strings.trim_space(pattern)
	if len(pat) == 0 {
		return false
	}
	trimmed_text := strings.trim_space(text)
	pi := 0
	ti := 0
	star_pi := -1
	star_ti := 0

	for ti < len(trimmed_text) {
		if pi < len(pat) && (pat[pi] == '?' || ascii_lower_byte(pat[pi]) == ascii_lower_byte(trimmed_text[ti])) {
			pi += 1
			ti += 1
		} else if pi < len(pat) && pat[pi] == '*' {
			star_pi = pi
			star_ti = ti
			pi += 1
		} else if star_pi >= 0 {
			pi = star_pi + 1
			star_ti += 1
			ti = star_ti
		} else {
			return false
		}
	}

	for pi < len(pat) && pat[pi] == '*' {
		pi += 1
	}
	return pi == len(pat)
}

extract_url_host_lower :: proc(raw_url: string, allocator := context.temp_allocator) -> string {
	trimmed := strings.trim_space(raw_url)
	if len(trimmed) == 0 {
		return ""
	}
	rest := trimmed
	if sep := strings.index(rest, "://"); sep >= 0 {
		rest = rest[sep + 3:]
	}
	if slash := strings.index_byte(rest, '/'); slash >= 0 {
		rest = rest[:slash]
	}
	if q := strings.index_byte(rest, '?'); q >= 0 {
		rest = rest[:q]
	}
	if frag := strings.index_byte(rest, '#'); frag >= 0 {
		rest = rest[:frag]
	}
	if at := strings.last_index_byte(rest, '@'); at >= 0 {
		rest = rest[at + 1:]
	}
	if len(rest) > 0 && rest[0] == '[' {
		if close := strings.index_byte(rest, ']'); close > 0 {
			rest = rest[1:close]
		}
	} else if colon := strings.index_byte(rest, ':'); colon >= 0 {
		rest = rest[:colon]
	}
	rest = strings.trim_right(strings.trim_space(rest), ".")
	if len(rest) == 0 {
		return ""
	}
	return strings.to_lower(rest, allocator)
}

role_matches_blocklist :: proc(
	company: string,
	title: string,
	apply_url: string,
	rules: []Blocklist_Rule,
) -> (blocked: bool, matched_pattern: string) {
	if len(rules) == 0 {
		return false, ""
	}
	host := extract_url_host_lower(apply_url, context.temp_allocator)
	for rule in rules {
		if !rule.enabled {
			continue
		}
		pat := strings.trim_space(rule.pattern)
		if len(pat) == 0 {
			continue
		}
		switch rule.scope {
		case .Company:
			if len(company) > 0 && wildcard_match_ci(pat, company) {
				return true, rule.pattern
			}
		case .Domain:
			if len(host) > 0 && wildcard_match_ci(pat, host) {
				return true, rule.pattern
			}
		case .Title:
			if len(title) > 0 && wildcard_match_ci(pat, title) {
				return true, rule.pattern
			}
		case .Any:
			if (len(company) > 0 && wildcard_match_ci(pat, company)) ||
				(len(title) > 0 && wildcard_match_ci(pat, title)) ||
				(len(host) > 0 && wildcard_match_ci(pat, host)) {
				return true, rule.pattern
			}
		}
	}
	return false, ""
}
