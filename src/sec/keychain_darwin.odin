#+build darwin
package sec

import "core:crypto"
import "core:mem"
import "core:strings"
import CF "core:sys/darwin/CoreFoundation"
import Sec "core:sys/darwin/Security"

@(private="file")
map_darwin_status :: proc(status: CF.OSStatus) -> Sec_Error {
	switch status {
	case 0:
		return .None
	case -25300:
		return .Not_Found
	case -25308, -25315, -25293, -128:
		return .Access_Denied
	case -25307:
		return .Backend_Unavailable
	case:
		return .Backend_Unavailable
	}
}

@(private="file")
darwin_get :: proc(user: rawptr, service, account: string, allocator: mem.Allocator) -> (string, Sec_Error) {
	_ = user
	if !validate_secret_label(service) || !validate_secret_label(account) {
		return "", .Invalid_Input
	}
	svc_c, serr := strings.clone_to_cstring(service, context.temp_allocator)
	acct_c, aerr := strings.clone_to_cstring(account, context.temp_allocator)
	if serr != nil || aerr != nil {
		return "", .Invalid_Input
	}
	pw_len: CF.UInt32 = 0
	pw_data: rawptr = nil
	item_ref: Sec.SecKeychainItemRef = nil
	status := Sec.SecKeychainFindGenericPassword(
		nil,
		CF.UInt32(len(service)),
		svc_c,
		CF.UInt32(len(account)),
		acct_c,
		&pw_len,
		&pw_data,
		&item_ref,
	)
	if item_ref != nil {
		CF.Release(CF.TypeRef(item_ref))
	}
	if status != 0 {
		if pw_data != nil {
			if pw_len > 0 {
				crypto.zero_explicit(pw_data, int(pw_len))
			}
			_ = Sec.SecKeychainItemFreeContent(nil, pw_data)
		}
		return "", map_darwin_status(status)
	}
	out := ""
	if pw_data != nil && pw_len > 0 {
		buf := make([]u8, int(pw_len), allocator)
		src := ([^]u8)(pw_data)[:int(pw_len)]
		copy(buf, src)
		out = string(buf)
		crypto.zero_explicit(pw_data, int(pw_len))
		_ = Sec.SecKeychainItemFreeContent(nil, pw_data)
	} else if pw_data != nil {
		_ = Sec.SecKeychainItemFreeContent(nil, pw_data)
	}
	return out, .None
}

@(private="file")
darwin_set :: proc(user: rawptr, service, account, secret: string) -> Sec_Error {
	_ = user
	if !validate_secret_label(service) || !validate_secret_label(account) {
		return .Invalid_Input
	}
	svc_c, serr := strings.clone_to_cstring(service, context.temp_allocator)
	acct_c, aerr := strings.clone_to_cstring(account, context.temp_allocator)
	if serr != nil || aerr != nil {
		return .Invalid_Input
	}

	item_ref: Sec.SecKeychainItemRef = nil
	find_status := Sec.SecKeychainFindGenericPassword(
		nil,
		CF.UInt32(len(service)),
		svc_c,
		CF.UInt32(len(account)),
		acct_c,
		nil,
		nil,
		&item_ref,
	)
	secret_ptr := raw_data(secret) if len(secret) > 0 else nil
	if find_status == 0 && item_ref != nil {
		defer CF.Release(CF.TypeRef(item_ref))
		mod_status := Sec.SecKeychainItemModifyAttributesAndData(
			item_ref,
			nil,
			CF.UInt32(len(secret)),
			secret_ptr,
		)
		return map_darwin_status(mod_status)
	}
	if item_ref != nil {
		CF.Release(CF.TypeRef(item_ref))
	}
	if find_status != -25300 && find_status != 0 {
		return map_darwin_status(find_status)
	}
	add_status := Sec.SecKeychainAddGenericPassword(
		nil,
		CF.UInt32(len(service)),
		svc_c,
		CF.UInt32(len(account)),
		acct_c,
		CF.UInt32(len(secret)),
		secret_ptr,
		nil,
	)
	return map_darwin_status(add_status)
}

@(private="file")
darwin_del :: proc(user: rawptr, service, account: string) -> Sec_Error {
	_ = user
	if !validate_secret_label(service) || !validate_secret_label(account) {
		return .Invalid_Input
	}
	svc_c, serr := strings.clone_to_cstring(service, context.temp_allocator)
	acct_c, aerr := strings.clone_to_cstring(account, context.temp_allocator)
	if serr != nil || aerr != nil {
		return .Invalid_Input
	}
	item_ref: Sec.SecKeychainItemRef = nil
	status := Sec.SecKeychainFindGenericPassword(
		nil,
		CF.UInt32(len(service)),
		svc_c,
		CF.UInt32(len(account)),
		acct_c,
		nil,
		nil,
		&item_ref,
	)
	if status != 0 {
		if item_ref != nil {
			CF.Release(CF.TypeRef(item_ref))
		}
		return map_darwin_status(status)
	}
	if item_ref == nil {
		return .Not_Found
	}
	defer CF.Release(CF.TypeRef(item_ref))
	del_status := Sec.SecKeychainItemDelete(item_ref)
	return map_darwin_status(del_status)
}

@(private="file")
darwin_backend_name :: proc(user: rawptr) -> string {
	_ = user
	return "System Keychain"
}

@(private="package")
os_secret_store :: proc() -> Secret_Store {
	return Secret_Store{
		user         = nil,
		get          = darwin_get,
		set          = darwin_set,
		del          = darwin_del,
		backend_name = darwin_backend_name,
	}
}
