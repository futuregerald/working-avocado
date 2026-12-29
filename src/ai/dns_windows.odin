#+build windows
package ai

import "core:mem"
import "core:net"
import "core:strings"
import "core:sys/windows"

@(private="package")
os_resolve_host_ips :: proc(host: string, allocator := context.temp_allocator) -> ([]net.Address, bool) {
	host_c, err := strings.clone_to_cstring(host, context.temp_allocator)
	if err != nil {
		return nil, false
	}
	hints: windows.ADDRINFOA
	hints.ai_family = windows.AF_UNSPEC
	hints.ai_socktype = windows.SOCK_STREAM

	res: ^windows.ADDRINFOA = nil
	rc := windows.getaddrinfo(host_c, nil, &hints, &res)
	if rc != 0 || res == nil {
		return nil, false
	}
	defer windows.freeaddrinfo(res)

	addrs := make([dynamic]net.Address, 0, 8, allocator)
	for rp := res; rp != nil; rp = rp.ai_next {
		if rp.ai_addr == nil {
			continue
		}
		if rp.ai_family == windows.AF_INET {
			s4 := cast(^windows.sockaddr_in)rp.ai_addr
			ip4 := transmute(net.IP4_Address)s4.sin_addr.s_addr
			append(&addrs, net.Address(ip4))
		} else if rp.ai_family == windows.AF_INET6 {
			s6 := cast(^windows.sockaddr_in6)rp.ai_addr
			ip6 := transmute(net.IP6_Address)s6.sin6_addr.s6_addr
			append(&addrs, net.Address(ip6))
		}
	}
	if len(addrs) == 0 {
		delete(addrs)
		return nil, false
	}
	return addrs[:], true
}
