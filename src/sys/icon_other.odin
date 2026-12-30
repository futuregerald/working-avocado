#+build !darwin
package sys

@(private="package")
apply_native_dock_icon_png :: proc(png_bytes: []u8) -> bool {
	_ = png_bytes
	return true
}
