#+build windows
package sec

import "core:crypto"
import "core:mem"
import "core:strings"
import "core:sys/windows"

foreign import advapi32 "system:Advapi32.lib"

@(private="file")
CRED_TYPE_GENERIC :: 1

@(private="file")
CRED_PERSIST_LOCAL_MACHINE :: 2

@(private="file")
WIN_ERROR_NOT_FOUND :: 1168

@(private="file")
WIN_ERROR_ACCESS_DENIED :: 5

@(private="file")
CREDENTIAL_ATTRIBUTEW :: struct {
	Keyword:   windows.LPCWSTR,
	Flags:     windows.DWORD,
	ValueSize: windows.DWORD,
	Value:     ^u8,
}

@(private="file")
CREDENTIALW :: struct {
	Flags:              windows.DWORD,
	Type:               windows.DWORD,
	TargetName:         windows.LPCWSTR,
	Comment:            windows.LPCWSTR,
	LastWritten:        windows.FILETIME,
	CredentialBlobSize: windows.DWORD,
	CredentialBlob:     ^u8,
	Persist:            windows.DWORD,
	AttributeCount:     windows.DWORD,
	Attributes:         ^CREDENTIAL_ATTRIBUTEW,
	TargetAlias:        windows.LPCWSTR,
	UserName:           windows.LPCWSTR,
}

@(default_calling_convention="system")
foreign advapi32 {
	CredReadW   :: proc(TargetName: windows.LPCWSTR, Type: windows.DWORD, Flags: windows.DWORD, Credential: ^^CREDENTIALW) -> windows.BOOL ---
	CredWriteW  :: proc(Credential: ^CREDENTIALW, Flags: windows.DWORD) -> windows.BOOL ---
	CredDeleteW :: proc(TargetName: windows.LPCWSTR, Type: windows.DWORD, Flags: windows.DWORD) -> windows.BOOL ---
	CredFree    :: proc(Buffer: rawptr) ---
}

@(private="file")
win_target_name :: proc(service, account: string) -> (windows.LPCWSTR, bool) {
	full := strings.concatenate({"WorkingAvocado/", service, "/", account}, context.temp_allocator)
	w := windows.utf8_to_wstring(full, context.temp_allocator)
	if w == nil {
		return nil, false
	}
	return w, true
}

@(private="file")
map_win_last_error :: proc() -> Sec_Error {
	code := windows.GetLastError()
	if code == WIN_ERROR_NOT_FOUND {
		return .Not_Found
	}
	if code == WIN_ERROR_ACCESS_DENIED {
		return .Access_Denied
	}
	return .Backend_Unavailable
}

@(private="file")
win_get :: proc(user: rawptr, service, account: string, allocator: mem.Allocator) -> (string, Sec_Error) {
	_ = user
	if !validate_secret_label(service) || !validate_secret_label(account) {
		return "", .Invalid_Input
	}
	target, ok := win_target_name(service, account)
	if !ok {
		return "", .Invalid_Input
	}
	cred: ^CREDENTIALW = nil
	if !CredReadW(target, CRED_TYPE_GENERIC, 0, &cred) {
		return "", map_win_last_error()
	}
	if cred == nil {
		return "", .Not_Found
	}
	defer CredFree(cred)
	out := ""
	if cred.CredentialBlob != nil && cred.CredentialBlobSize > 0 {
		sz := int(cred.CredentialBlobSize)
		buf := make([]u8, sz, allocator)
		src := ([^]u8)(cred.CredentialBlob)[:sz]
		copy(buf, src)
		out = string(buf)
		crypto.zero_explicit(cred.CredentialBlob, sz)
	}
	return out, .None
}

@(private="file")
win_set :: proc(user: rawptr, service, account, secret: string) -> Sec_Error {
	_ = user
	if !validate_secret_label(service) || !validate_secret_label(account) {
		return .Invalid_Input
	}
	if len(secret) > 2560 {
		return .Invalid_Input
	}
	target, ok := win_target_name(service, account)
	if !ok {
		return .Invalid_Input
	}
	user_w := windows.utf8_to_wstring(account, context.temp_allocator)
	cred := CREDENTIALW{
		Type               = CRED_TYPE_GENERIC,
		TargetName         = target,
		CredentialBlobSize = windows.DWORD(len(secret)),
		CredentialBlob     = raw_data(secret) if len(secret) > 0 else nil,
		Persist            = CRED_PERSIST_LOCAL_MACHINE,
		UserName           = user_w,
	}
	if !CredWriteW(&cred, 0) {
		return map_win_last_error()
	}
	return .None
}

@(private="file")
win_del :: proc(user: rawptr, service, account: string) -> Sec_Error {
	_ = user
	if !validate_secret_label(service) || !validate_secret_label(account) {
		return .Invalid_Input
	}
	target, ok := win_target_name(service, account)
	if !ok {
		return .Invalid_Input
	}
	if !CredDeleteW(target, CRED_TYPE_GENERIC, 0) {
		return map_win_last_error()
	}
	return .None
}

@(private="file")
win_backend_name :: proc(user: rawptr) -> string {
	_ = user
	return "System Keychain"
}

@(private="package")
os_secret_store :: proc() -> Secret_Store {
	return Secret_Store{
		user         = nil,
		get          = win_get,
		set          = win_set,
		del          = win_del,
		backend_name = win_backend_name,
	}
}
