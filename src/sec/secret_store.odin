package sec

import "core:crypto"
import "core:mem"
import "core:strings"
import "core:sync"

SERVICE_NAME :: "com.workingavocado.app"

Sec_Error :: enum u8 {
	None,
	Not_Found,
	Invalid_Input,
	Access_Denied,
	Backend_Unavailable,
	Not_Installed,
	Timeout,
	Crypto_Failed,
	Tampered,
	Process_Failed,
}

Secret_Get_Proc :: #type proc(user: rawptr, service, account: string, allocator: mem.Allocator) -> (string, Sec_Error)
Secret_Set_Proc :: #type proc(user: rawptr, service, account, secret: string) -> Sec_Error
Secret_Del_Proc :: #type proc(user: rawptr, service, account: string) -> Sec_Error
Secret_Backend_Proc :: #type proc(user: rawptr) -> string

Secret_Store :: struct {
	user:         rawptr,
	get:          Secret_Get_Proc,
	set:          Secret_Set_Proc,
	del:          Secret_Del_Proc,
	backend_name: Secret_Backend_Proc,
}

validate_secret_label :: proc(s: string) -> bool {
	if len(s) == 0 || len(s) > 128 {
		return false
	}
	if s[0] == '-' || s == "." || s == ".." {
		return false
	}
	for i in 0 ..< len(s) {
		ch := s[i]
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

wipe_string :: proc(s: ^string, alloc: mem.Allocator) {
	if s == nil || len(s^) == 0 {
		return
	}
	raw := transmute([]u8)(s^)
	crypto.zero_explicit(raw_data(raw), len(raw))
	delete(s^, alloc)
	s^ = ""
}

wipe_bytes :: proc(b: []u8) {
	if len(b) == 0 {
		return
	}
	crypto.zero_explicit(raw_data(b), len(b))
}

production_secret_store :: proc() -> Secret_Store {
	return os_secret_store()
}

Mock_Secret_Store :: struct {
	mu:        sync.Mutex,
	entries:   map[string]string,
	fail_get:  Sec_Error,
	fail_set:  Sec_Error,
	allocator: mem.Allocator,
}

mock_secret_store_init :: proc(m: ^Mock_Secret_Store, allocator := context.allocator) {
	if m == nil {
		return
	}
	m^ = Mock_Secret_Store{
		entries   = make(map[string]string, 8, allocator),
		allocator = allocator,
	}
}

mock_secret_store_destroy :: proc(m: ^Mock_Secret_Store) {
	if m == nil {
		return
	}
	sync.mutex_lock(&m.mu)
	alloc := m.allocator
	for k, v in m.entries {
		v_mut := v
		wipe_string(&v_mut, alloc)
		delete(k, alloc)
	}
	delete(m.entries)
	m.entries = nil
	sync.mutex_unlock(&m.mu)
}

@(private="file")
mock_make_key :: proc(service, account: string, allocator := context.temp_allocator) -> string {
	return strings.concatenate({service, "\x1f", account}, allocator)
}

@(private="file")
mock_store_get :: proc(user: rawptr, service, account: string, allocator: mem.Allocator) -> (string, Sec_Error) {
	if !validate_secret_label(service) || !validate_secret_label(account) {
		return "", .Invalid_Input
	}
	m := cast(^Mock_Secret_Store)user
	if m == nil {
		return "", .Backend_Unavailable
	}
	sync.mutex_lock(&m.mu)
	defer sync.mutex_unlock(&m.mu)
	if m.fail_get != .None {
		return "", m.fail_get
	}
	k := mock_make_key(service, account, context.temp_allocator)
	val, ok := m.entries[k]
	if !ok {
		return "", .Not_Found
	}
	return strings.clone(val, allocator), .None
}

@(private="file")
mock_store_set :: proc(user: rawptr, service, account, secret: string) -> Sec_Error {
	if !validate_secret_label(service) || !validate_secret_label(account) {
		return .Invalid_Input
	}
	m := cast(^Mock_Secret_Store)user
	if m == nil {
		return .Backend_Unavailable
	}
	sync.mutex_lock(&m.mu)
	defer sync.mutex_unlock(&m.mu)
	if m.fail_set != .None {
		return m.fail_set
	}
	k_tmp := mock_make_key(service, account, context.temp_allocator)
	if old_val, ok := m.entries[k_tmp]; ok {
		old_mut := old_val
		wipe_string(&old_mut, m.allocator)
		m.entries[k_tmp] = strings.clone(secret, m.allocator)
		return .None
	}
	k_owned := mock_make_key(service, account, m.allocator)
	m.entries[k_owned] = strings.clone(secret, m.allocator)
	return .None
}

@(private="file")
mock_store_del :: proc(user: rawptr, service, account: string) -> Sec_Error {
	if !validate_secret_label(service) || !validate_secret_label(account) {
		return .Invalid_Input
	}
	m := cast(^Mock_Secret_Store)user
	if m == nil {
		return .Backend_Unavailable
	}
	sync.mutex_lock(&m.mu)
	defer sync.mutex_unlock(&m.mu)
	k_tmp := mock_make_key(service, account, context.temp_allocator)
	if !(k_tmp in m.entries) {
		return .Not_Found
	}
	k_found, val_found := delete_key(&m.entries, k_tmp)
	v_mut := val_found
	wipe_string(&v_mut, m.allocator)
	delete(k_found, m.allocator)
	return .None
}

@(private="file")
mock_store_backend_name :: proc(user: rawptr) -> string {
	_ = user
	return "System Keychain"
}

mock_secret_store_as_store :: proc(m: ^Mock_Secret_Store) -> Secret_Store {
	return Secret_Store{
		user         = m,
		get          = mock_store_get,
		set          = mock_store_set,
		del          = mock_store_del,
		backend_name = mock_store_backend_name,
	}
}
