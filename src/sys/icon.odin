package sys

import "core:c"
import "core:image/png"
import "core:os"
import "core:strings"
import "jatelo:platform"
import "vendor:sdl3"

APP_ICON_PNG :: #load("../../assets/icon/app_icon_128.png")

@(private="file")
env_nonempty :: proc(name: string) -> bool {
	return len(strings.trim_space(os.get_env(name, context.temp_allocator))) > 0
}

is_headless_run :: proc() -> bool {
	return env_nonempty("JATELO_HEADLESS") ||
		env_nonempty("JATELO_SMOKE_FRAMES") ||
		env_nonempty("JATELO_BENCH_FRAMES")
}

decode_embedded_app_icon_rgba :: proc(allocator := context.allocator) -> (pixels: []u8, width: i32, height: i32, ok: bool) {
	img, err := png.load_from_bytes(APP_ICON_PNG, {.alpha_add_if_missing}, context.temp_allocator)
	if err != nil || img == nil {
		return nil, 0, 0, false
	}
	defer png.destroy(img)
	if img.width <= 0 || img.height <= 0 || img.channels != 4 {
		return nil, 0, 0, false
	}
	expected := img.width * img.height * 4
	if len(img.pixels) < expected {
		return nil, 0, 0, false
	}
	out := make([]u8, expected, allocator)
	copy(out, img.pixels[:expected])
	return out, i32(img.width), i32(img.height), true
}

apply_app_window_icon :: proc(w: platform.Window_Handle) -> bool {
	if is_headless_run() || w.sdl_window == nil {
		return true
	}
	pixels, width, height, ok := decode_embedded_app_icon_rgba(context.allocator)
	if !ok || len(pixels) == 0 {
		return false
	}
	surf := sdl3.CreateSurfaceFrom(c.int(width), c.int(height), .RGBA32, raw_data(pixels), c.int(width * 4))
	if surf == nil {
		delete(pixels)
		return false
	}
	applied := sdl3.SetWindowIcon(w.sdl_window, surf)
	sdl3.DestroySurface(surf)
	delete(pixels)
	_ = apply_native_dock_icon_png(APP_ICON_PNG)
	return applied
}
