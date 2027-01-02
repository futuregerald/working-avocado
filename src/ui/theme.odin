package wa_ui

import cav "jatelo:cavendish"
import "jatelo:render"
import "jatelo:style"
import "../model"

Avocado_Colors :: struct {
	rind:         render.Color,
	flesh:        render.Color,
	pit:          render.Color,
	leaf:         render.Color,
	unripe_flesh: render.Color,
	stale_rind:   render.Color,
	stale_flesh:  render.Color,
}

avocado_colors_for :: proc(dark: bool) -> Avocado_Colors {
	return Avocado_Colors{
		rind         = render.rgb(0x2FC26A) if dark else render.rgb(0x007D30),
		flesh        = render.rgb(0xFFF8D6),
		pit          = render.rgb(0xFF7A61) if dark else render.rgb(0xC93518),
		leaf         = render.rgb(0x2FC26A) if dark else render.rgb(0x007D30),
		unripe_flesh = render.rgb(0x1C3D2A) if dark else render.rgb(0xD6F5E1),
		stale_rind   = render.rgb(0x6B705C),
		stale_flesh  = render.rgb(0x4A493B) if dark else render.rgb(0xEAE6CF),
	}
}

control_border_color :: proc(dark: bool) -> render.Color {
	return render.rgb(0x7C7C86) if dark else render.rgb(0x8A8A93)
}

disabled_fg_color :: proc(dark: bool) -> render.Color {
	return render.rgb(0x9E9EA8) if dark else render.rgb(0x686870)
}

resolve_app_palette :: proc(dark: bool, vibe: model.Desk_Vibe) -> cav.Palette {
	if vibe == .Quiet_Linen {
		return cav.palette_for(dark)
	}
	if dark {
		p := cav.palette_mollys_links_dark()
		p.bg = render.rgb(0x121212)
		p.bg_subtle = render.rgb(0x191919)
		p.bg_muted = render.rgb(0x232323)
		p.surface = render.rgb(0x1C1C1F)
		p.surface_elev = render.rgb(0x242429)
		p.fg = render.rgb(0xF5F5F5)
		p.fg2 = render.rgb(0xD4D4D8)
		p.fg_mute = render.rgb(0xA1A1AA)
		p.yellow = render.rgb(0xFFE01B)
		p.yellow_soft = render.rgb(0x332C0A)
		p.yellow_callout = render.rgb(0x2B2508)
		p.coral = render.rgb(0xFF6A4D)
		p.coral_tint = render.rgb(0x3A1D16)
		p.coral_text = render.rgb(0xFFC2B5)
		p.green = render.rgb(0x4ADE80)
		p.green_tint = render.rgb(0x132B1D)
		p.green_text = render.rgb(0x8CE8B1)
		p.ochre = render.rgb(0xFBBF24)
		p.danger_fg = render.rgb(0x141414)
		return p
	}
	p := cav.palette_mollys_links_light()
	p.header_bg = render.rgb(0xFFE01B)
	p.header_fg = render.rgb(0x141414)
	p.bg = render.rgb(0xFFFDF2)
	p.bg_subtle = render.rgb(0xF5F5F5)
	p.bg_muted = render.rgb(0xEBEBEB)
	p.surface = render.rgb(0xFFFFFF)
	p.surface_elev = render.rgb(0xFFFDF4)
	p.fg = render.rgb(0x141414)
	p.fg2 = render.rgb(0x3A3A3A)
	p.fg_mute = render.rgb(0x57534E)
	p.yellow = render.rgb(0xFFE01B)
	p.yellow_soft = render.rgb(0xFFF5B8)
	p.yellow_callout = render.rgb(0xFFF8CC)
	p.green = render.rgb(0x007D30)
	p.green_tint = render.rgb(0xD6F5E1)
	p.green_text = render.rgb(0x084C22)
	p.coral = render.rgb(0xC93518)
	p.coral_tint = render.rgb(0xFFD8CF)
	p.coral_text = render.rgb(0x5C1B0E)
	p.ochre = render.rgb(0x8C6000)
	p.danger_fg = render.rgb(0xFFFFFF)
	p.burst_accent = render.rgb(0xC93518)
	return p
}

resolve_app_theme :: proc(dark: bool, vibe: model.Desk_Vibe, fonts := cav.Font_Slots{}) -> cav.Theme {
	return cav.theme_resolve_with_palette(resolve_app_palette(dark, vibe), .Normal, fonts)
}

resolve_app_tokens :: proc(dark: bool, vibe: model.Desk_Vibe, fonts := cav.Font_Slots{}) -> style.Token_Set {
	return cav.tokens_from_palette(resolve_app_palette(dark, vibe), fonts)
}

relative_luminance_wcag :: proc(col: render.Color) -> f32 {
	r := clamp(col[0], f32(0), f32(1))
	g := clamp(col[1], f32(0), f32(1))
	b := clamp(col[2], f32(0), f32(1))
	return 0.2126 * r + 0.7152 * g + 0.0722 * b
}

contrast_ratio_wcag :: proc(a, b: render.Color) -> f32 {
	la := relative_luminance_wcag(a)
	lb := relative_luminance_wcag(b)
	hi := max(la, lb)
	lo := min(la, lb)
	return (hi + 0.05) / (lo + 0.05)
}
