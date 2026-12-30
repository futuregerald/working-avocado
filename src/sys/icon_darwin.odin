#+build darwin
package sys

import "core:c"
import objc "core:sys/darwin/ObjectiveC"

@(ignore_duplicates)
foreign import icon_objc_lib "system:objc"

@(default_calling_convention="c")
foreign icon_objc_lib {
	@(link_name="objc_msgSend")
	icon_objc_msgSend :: proc(self: objc.id, op: objc.SEL, #c_vararg args: ..any) ---
	@(link_name="objc_autoreleasePoolPush")
	icon_objc_pool_push :: proc() -> rawptr ---
	@(link_name="objc_autoreleasePoolPop")
	icon_objc_pool_pop :: proc(pool: rawptr) ---
}

@(private="file")
icon_sel :: proc(name: cstring) -> objc.SEL {
	return objc.sel_registerName(name)
}

@(private="file")
icon_cls :: proc(name: cstring) -> objc.id {
	return cast(objc.id)objc.objc_getClass(name)
}

@(private="file")
icon_msg_id :: proc(obj: objc.id, sel: objc.SEL) -> objc.id {
	fn := cast(proc "c" (objc.id, objc.SEL) -> objc.id)icon_objc_msgSend
	return fn(obj, sel)
}

@(private="file")
icon_msg_id_id :: proc(obj: objc.id, sel: objc.SEL, a0: objc.id) -> objc.id {
	fn := cast(proc "c" (objc.id, objc.SEL, objc.id) -> objc.id)icon_objc_msgSend
	return fn(obj, sel, a0)
}

@(private="file")
icon_msg_id_bytes_len :: proc(obj: objc.id, sel: objc.SEL, ptr: rawptr, length: c.ulong) -> objc.id {
	fn := cast(proc "c" (objc.id, objc.SEL, rawptr, c.ulong) -> objc.id)icon_objc_msgSend
	return fn(obj, sel, ptr, length)
}

@(private="file")
icon_msg_void_id :: proc(obj: objc.id, sel: objc.SEL, a0: objc.id) {
	fn := cast(proc "c" (objc.id, objc.SEL, objc.id))icon_objc_msgSend
	fn(obj, sel, a0)
}

@(private="file")
icon_msg_void :: proc(obj: objc.id, sel: objc.SEL) {
	fn := cast(proc "c" (objc.id, objc.SEL))icon_objc_msgSend
	fn(obj, sel)
}

@(private="package")
apply_native_dock_icon_png :: proc(png_bytes: []u8) -> bool {
	if is_headless_run() || len(png_bytes) == 0 {
		return true
	}
	pool := icon_objc_pool_push()
	defer icon_objc_pool_pop(pool)

	ns_app_cls := icon_cls("NSApplication")
	if ns_app_cls == nil {
		return false
	}
	ns_app := icon_msg_id(ns_app_cls, icon_sel("sharedApplication"))
	if ns_app == nil {
		return false
	}

	ns_data_cls := icon_cls("NSData")
	ns_img_cls := icon_cls("NSImage")
	if ns_data_cls == nil || ns_img_cls == nil {
		return false
	}

	ns_data := icon_msg_id_bytes_len(ns_data_cls, icon_sel("dataWithBytes:length:"), raw_data(png_bytes), c.ulong(len(png_bytes)))
	if ns_data == nil {
		return false
	}

	alloc_img := icon_msg_id(ns_img_cls, icon_sel("alloc"))
	if alloc_img == nil {
		return false
	}
	ns_img := icon_msg_id_id(alloc_img, icon_sel("initWithData:"), ns_data)
	if ns_img == nil {
		return false
	}
	defer icon_msg_void(ns_img, icon_sel("release"))

	icon_msg_void_id(ns_app, icon_sel("setApplicationIconImage:"), ns_img)
	return true
}
