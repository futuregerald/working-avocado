package sec

import "core:mem"
import "core:sync"
import "jatelo:keychain"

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

validate_secret_label :: keychain.validate_label
wipe_string           :: keychain.wipe_string
wipe_bytes            :: keychain.wipe_bytes

map_keychain_error :: proc(err: keychain.Keychain_Error) -> Sec_Error {
	switch err {
	case .None:
		return .None
	case .Not_Found:
		return .Not_Found
	case .Invalid_Input:
		return .Invalid_Input
	case .Access_Denied:
		return .Access_Denied
	case .Backend_Unavailable:
		return .Backend_Unavailable
	case .Timeout:
		return .Timeout
	case .Process_Failed:
		return .Process_Failed
	}
	return .Backend_Unavailable
}

@(private="file")
g_os_store_mu: sync.Mutex

@(private="file")
g_os_store_inited: bool

@(private="file")
g_os_store: keychain.OS_Store

@(private="file")
g_os_store_vtable: keychain.Secret_Store

@(private="file")
ensure_os_store_inited :: proc() -> keychain.Secret_Store {
	sync.mutex_lock(&g_os_store_mu)
	defer sync.mutex_unlock(&g_os_store_mu)
	if !g_os_store_inited {
		_ = keychain.os_store_init(&g_os_store, "Working Avocado", "WorkingAvocado")
		g_os_store_vtable = keychain.os_store_as_store(&g_os_store)
		g_os_store_inited = true
	}
	return g_os_store_vtable
}

@(private="file")
os_adapter_get :: proc(user: rawptr, service, account: string, allocator: mem.Allocator) -> (string, Sec_Error) {
	_ = user
	st := ensure_os_store_inited()
	val, err := st.get(st.user, service, account, allocator)
	return val, map_keychain_error(err)
}

@(private="file")
os_adapter_set :: proc(user: rawptr, service, account, secret: string) -> Sec_Error {
	_ = user
	st := ensure_os_store_inited()
	return map_keychain_error(st.set(st.user, service, account, secret))
}

@(private="file")
os_adapter_del :: proc(user: rawptr, service, account: string) -> Sec_Error {
	_ = user
	st := ensure_os_store_inited()
	return map_keychain_error(st.del(st.user, service, account))
}

@(private="file")
os_adapter_backend_name :: proc(user: rawptr) -> string {
	_ = user
	st := ensure_os_store_inited()
	return st.backend_name(st.user)
}

production_secret_store :: proc() -> Secret_Store {
	_ = ensure_os_store_inited()
	return Secret_Store{
		user         = nil,
		get          = os_adapter_get,
		set          = os_adapter_set,
		del          = os_adapter_del,
		backend_name = os_adapter_backend_name,
	}
}

Mock_Secret_Store :: struct {
	mu:       sync.Mutex,
	inner:    keychain.Mock_Store,
	fail_get: Sec_Error,
	fail_set: Sec_Error,
}

mock_secret_store_init :: proc(m: ^Mock_Secret_Store, allocator := context.allocator) {
	if m == nil {
		return
	}
	m^ = {}
	keychain.mock_store_init(&m.inner, allocator)
}

mock_secret_store_destroy :: proc(m: ^Mock_Secret_Store) {
	if m == nil {
		return
	}
	sync.mutex_lock(&m.mu)
	keychain.mock_store_destroy(&m.inner)
	m.fail_get = .None
	m.fail_set = .None
	sync.mutex_unlock(&m.mu)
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
	fg := m.fail_get
	sync.mutex_unlock(&m.mu)
	if fg != .None {
		return "", fg
	}
	st := keychain.mock_store_as_store(&m.inner)
	val, err := st.get(st.user, service, account, allocator)
	return val, map_keychain_error(err)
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
	fs := m.fail_set
	sync.mutex_unlock(&m.mu)
	if fs != .None {
		return fs
	}
	st := keychain.mock_store_as_store(&m.inner)
	return map_keychain_error(st.set(st.user, service, account, secret))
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
	st := keychain.mock_store_as_store(&m.inner)
	return map_keychain_error(st.del(st.user, service, account))
}

@(private="file")
mock_store_backend_name :: proc(user: rawptr) -> string {
	m := cast(^Mock_Secret_Store)user
	if m == nil {
		return "System Keychain"
	}
	st := keychain.mock_store_as_store(&m.inner)
	return st.backend_name(st.user)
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
