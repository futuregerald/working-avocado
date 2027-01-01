package wa_ui

import "core:fmt"
import "core:math"
import "core:strings"
import cav "jatelo:cavendish"
import "jatelo:render"
import "jatelo:scene"
import "jatelo:ui"

@(private="file")
Brand_Payload :: struct {
	kind:         u8,
	outer_ink:    render.Color,
	inner_ink:    render.Color,
	rind:         render.Color,
	flesh:        render.Color,
	pit:          render.Color,
	leaf:         render.Color,
	unripe_flesh: render.Color,
	stale_rind:   render.Color,
	stale_flesh:  render.Color,
	shadow:       render.Color,
}

@(private="file")
scale_pt :: proc(b: render.Rect, x, y, vw, vh: f32) -> [2]f32 {
	return {b.x + (x / vw) * b.w, b.y + (y / vh) * b.h}
}

@(private="file")
draw_oval :: proc(r: ^render.Renderer, cx, cy, rx, ry: f32, col: render.Color, segments := 28) {
	pts := make([][2]f32, segments, context.temp_allocator)
	for i in 0 ..< segments {
		a := f32(i) * (2.0 * f32(math.PI) / f32(segments))
		pts[i] = {cx + math.cos(a) * rx, cy + math.sin(a) * ry}
	}
	render.draw_polygon(r, pts, col, aa = true)
}

@(private="file")
draw_oval_outline :: proc(r: ^render.Renderer, cx, cy, rx, ry, sw: f32, col: render.Color, segments := 28) {
	pts := make([][2]f32, segments + 1, context.temp_allocator)
	for i in 0 ..= segments {
		a := f32(i) * (2.0 * f32(math.PI) / f32(segments))
		pts[i] = {cx + math.cos(a) * rx, cy + math.sin(a) * ry}
	}
	render.draw_polyline(r, pts, sw, col, aa = true)
}

@(private="file")
draw_avocado_pear :: proc(r: ^render.Renderer, b: render.Rect, skin, flesh, pit, leaf, outer_ink, inner_ink: render.Color, sw_base: f32) {
	cx := b.x + b.w * 0.5
	s := min(b.w, b.h) / 48.0
	sw := max(f32(1.2), sw_base * s)

	leaf_pts := [4][2]f32{
		scale_pt(b, 24.5, 6.0, 48, 48),
		scale_pt(b, 30.5, 3.6, 48, 48),
		scale_pt(b, 36.0, 8.0, 48, 48),
		scale_pt(b, 29.0, 9.6, 48, 48),
	}
	render.draw_polygon(r, leaf_pts[:], leaf, aa = true)
	leaf_ring := [5][2]f32{leaf_pts[0], leaf_pts[1], leaf_pts[2], leaf_pts[3], leaf_pts[0]}
	render.draw_polyline(r, leaf_ring[:], sw * 0.85, outer_ink, aa = true)

	outer_pts: [28][2]f32
	for i in 0 ..< 28 {
		t := f32(i) * (2.0 * f32(math.PI) / 28.0)
		sn := math.sin(t)
		cs := math.cos(t)
		ry := f32(17.5) * s
		rx_top := f32(9.2) * s
		rx_bot := f32(14.0) * s
		blend := clamp((sn + 1.0) * 0.5, 0, 1)
		rx := rx_top + (rx_bot - rx_top) * blend
		outer_pts[i] = {cx + cs * rx, b.y + 25.8 * s + sn * ry}
	}
	render.draw_polygon(r, outer_pts[:], skin, aa = true)

	inner_pts: [28][2]f32
	for i in 0 ..< 28 {
		t := f32(i) * (2.0 * f32(math.PI) / 28.0)
		sn := math.sin(t)
		cs := math.cos(t)
		ry := f32(13.6) * s
		rx_top := f32(6.5) * s
		rx_bot := f32(10.6) * s
		blend := clamp((sn + 1.0) * 0.5, 0, 1)
		rx := rx_top + (rx_bot - rx_top) * blend
		inner_pts[i] = {cx + cs * rx, b.y + 26.2 * s + sn * ry}
	}
	render.draw_polygon(r, inner_pts[:], flesh, aa = true)

	outer_line: [29][2]f32
	copy(outer_line[:28], outer_pts[:])
	outer_line[28] = outer_pts[0]
	render.draw_polyline(r, outer_line[:], sw, outer_ink, aa = true)

	pit_cy := b.y + 30.5 * s
	draw_oval(r, cx, pit_cy, 5.4 * s, 6.0 * s, pit, 22)
	draw_oval_outline(r, cx, pit_cy, 5.4 * s, 6.0 * s, sw * 0.9, inner_ink, 22)
}

@(private="file")
draw_brand_mark :: proc(p: ^Brand_Payload, painter: scene.Canvas_Painter) {
	r := painter.r
	b := painter.bounds
	if r == nil || b.w <= 0 || b.h <= 0 {
		return
	}

	switch p.kind {
	case 0:
		draw_avocado_pear(r, b, p.rind, p.flesh, p.pit, p.leaf, p.outer_ink, p.inner_ink, 2.2)
	case 1:
		draw_avocado_pear(r, b, p.rind, p.flesh, p.pit, p.leaf, p.outer_ink, p.inner_ink, 2.0)
	case 2:
		draw_avocado_pear(r, b, p.rind, p.flesh, p.pit, p.leaf, p.outer_ink, p.inner_ink, 2.2)
	case 3:
		s := min(b.w, b.h) / 48.0
		sw := max(f32(1.4), 2.0 * s)
		draw_oval(r, b.x + 24.0 * s, b.y + 40.0 * s, 14.0 * s, 2.6 * s, p.shadow, 20)
		draw_oval(r, b.x + 24.8 * s, b.y + 27.5 * s, 12.8 * s, 9.0 * s, p.flesh, 24)
		draw_oval_outline(r, b.x + 24.8 * s, b.y + 27.5 * s, 12.8 * s, 9.0 * s, sw, p.outer_ink, 24)
		draw_oval(r, b.x + 27.0 * s, b.y + 28.0 * s, 4.8 * s, 4.0 * s, p.pit, 20)
		draw_oval_outline(r, b.x + 27.0 * s, b.y + 28.0 * s, 4.8 * s, 4.0 * s, sw * 0.85, p.inner_ink, 20)
		leaf := [4][2]f32{
			scale_pt(b, 15.5, 19.8, 48, 48),
			scale_pt(b, 14.0, 15.0, 48, 48),
			scale_pt(b, 18.2, 12.2, 48, 48),
			scale_pt(b, 17.8, 17.5, 48, 48),
		}
		render.draw_polygon(r, leaf[:], p.leaf, aa = true)
		leaf_ol := [5][2]f32{leaf[0], leaf[1], leaf[2], leaf[3], leaf[0]}
		render.draw_polyline(r, leaf_ol[:], sw * 0.8, p.outer_ink, aa = true)
		render.draw_bezier_quad(
			r,
			scale_pt(b, 18.6, 25.6, 48, 48),
			scale_pt(b, 20.2, 26.8, 48, 48),
			scale_pt(b, 21.8, 25.6, 48, 48),
			sw * 0.85,
			p.inner_ink,
			aa = true,
		)
	case 4:
		s := min(b.w, b.h) / 24.0
		sw := max(f32(1.3), 1.9 * s)
		render.draw_line(r, scale_pt(b, 12, 21, 24, 24), scale_pt(b, 12, 8, 24, 24), sw, p.leaf, aa = true)
		left_leaf := [4][2]f32{
			scale_pt(b, 12, 13.5, 24, 24),
			scale_pt(b, 7.2, 12.6, 24, 24),
			scale_pt(b, 6.0, 7.8, 24, 24),
			scale_pt(b, 10.8, 9.2, 24, 24),
		}
		render.draw_polygon(r, left_leaf[:], p.leaf, aa = true)
		right_leaf := [4][2]f32{
			scale_pt(b, 12, 10.8, 24, 24),
			scale_pt(b, 16.8, 9.8, 24, 24),
			scale_pt(b, 18.0, 5.0, 24, 24),
			scale_pt(b, 13.2, 6.6, 24, 24),
		}
		render.draw_polygon(r, right_leaf[:], p.leaf, aa = true)
	case 5:
		draw_avocado_pear(r, b, p.rind, p.unripe_flesh, p.pit, p.leaf, p.outer_ink, p.inner_ink, 2.0)
	case 6:
		draw_avocado_pear(r, b, p.stale_rind, p.stale_flesh, p.stale_rind, p.stale_rind, p.outer_ink, p.inner_ink, 2.0)
	}
}

@(private="file")
make_brand_canvas :: proc(kind: u8, size: f32) -> ui.Node {
	fc := ui.current_ctx()
	assert(fc != nil, "brand mark requires an active Frame_Ctx")
	th := cav.use_theme()
	p := th.palette
	av := avocado_colors_for(p.is_dark)
	shadow_col := render.Color{0, 0, 0, 0.42} if p.is_dark else render.Color{p.fg_mute[0], p.fg_mute[1], p.fg_mute[2], 0.16}
	payload := new(Brand_Payload, context.temp_allocator)
	payload^ = Brand_Payload{
		kind         = kind,
		outer_ink    = p.fg if p.is_dark else p.ink,
		inner_ink    = p.ink,
		rind         = av.rind,
		flesh        = av.flesh,
		pit          = av.pit,
		leaf         = av.leaf,
		unripe_flesh = av.unripe_flesh,
		stale_rind   = av.stale_rind,
		stale_flesh  = av.stale_flesh,
		shadow       = shadow_col,
	}
	return scene.canvas(
		&fc.sctx,
		payload,
		draw_brand_mark,
		width           = size,
		height          = size,
		min_w           = size,
		min_h           = size,
		clip            = false,
		non_interactive = true,
	)
}

avocado_emblem :: proc(size: f32 = 26) -> ui.Node {
	return make_brand_canvas(0, size)
}

avocado_ripe_mini :: proc(size: f32 = 16) -> ui.Node {
	return make_brand_canvas(1, size)
}

avocado_ripe_hero :: proc(size: f32 = 40) -> ui.Node {
	return make_brand_canvas(2, size)
}

avocado_resting :: proc(size: f32 = 42) -> ui.Node {
	return make_brand_canvas(3, size)
}

morning_sprig :: proc(size: f32 = 16) -> ui.Node {
	return make_brand_canvas(4, size)
}

avocado_fresh_picked :: proc(size: f32 = 16) -> ui.Node {
	return make_brand_canvas(5, size)
}

avocado_stale_counter :: proc(size: f32 = 24) -> ui.Node {
	return make_brand_canvas(6, size)
}

@(private="file")
Simple_Glyph_Payload :: struct {
	kind:  u8,
	color: render.Color,
}

@(private="file")
draw_simple_glyph :: proc(p: ^Simple_Glyph_Payload, painter: scene.Canvas_Painter) {
	r := painter.r
	b := painter.bounds
	if r == nil || b.w <= 0 || b.h <= 0 {
		return
	}
	switch p.kind {
	case 0:
		s := min(b.w, b.h) / 16.0
		sw := max(f32(1.4), 1.8 * s)
		pts := [3][2]f32{
			scale_pt(b, 10.5, 3.2, 16, 16),
			scale_pt(b, 5.5, 8.0, 16, 16),
			scale_pt(b, 10.5, 12.8, 16, 16),
		}
		render.draw_polyline(r, pts[:], sw, p.color, aa = true)
	case 1:
		s := min(b.w, b.h) / 16.0
		sw := max(f32(1.2), 1.5 * s)
		cx := b.x + b.w * 0.5
		shackle_r := 3.1 * s
		shackle_cy := b.y + 6.4 * s
		render.draw_arc(r, {cx, shackle_cy}, shackle_r, f32(math.PI), f32(2.0 * math.PI), sw, p.color, aa = true)
		render.draw_line(r, {cx - shackle_r, shackle_cy}, {cx - shackle_r, b.y + 8.0 * s}, sw, p.color, aa = true)
		render.draw_line(r, {cx + shackle_r, shackle_cy}, {cx + shackle_r, b.y + 8.0 * s}, sw, p.color, aa = true)
		body_w := 9.2 * s
		body_h := 6.2 * s
		body_rect := render.Rect{cx - body_w * 0.5, b.y + 7.6 * s, body_w, body_h}
		render.draw_rect(r, body_rect, p.color, max(f32(1.2), 1.8 * s))
	}
}

chevron_left_glyph :: proc(size: f32 = 13, color: render.Color) -> ui.Node {
	fc := ui.current_ctx()
	assert(fc != nil, "chevron_left_glyph requires an active Frame_Ctx")
	payload := new(Simple_Glyph_Payload, context.temp_allocator)
	payload^ = Simple_Glyph_Payload{kind = 0, color = color}
	return scene.canvas(
		&fc.sctx,
		payload,
		draw_simple_glyph,
		width  = size,
		height = size,
		min_w  = size,
		min_h  = size,
		clip   = false,
	)
}

voice_lock_glyph :: proc(size: f32 = 11, color: render.Color) -> ui.Node {
	fc := ui.current_ctx()
	assert(fc != nil, "voice_lock_glyph requires an active Frame_Ctx")
	payload := new(Simple_Glyph_Payload, context.temp_allocator)
	payload^ = Simple_Glyph_Payload{kind = 1, color = color}
	return scene.canvas(
		&fc.sctx,
		payload,
		draw_simple_glyph,
		width  = size,
		height = size,
		min_w  = size,
		min_h  = size,
		clip   = false,
	)
}

@(private="file")
Fit_Ring_Payload :: struct {
	score:     int,
	label:     string,
	track_col: render.Color,
	arc_col:   render.Color,
	bg_col:    render.Color,
	fg_col:    render.Color,
	font:      render.Font_ID,
}

@(private="file")
draw_fit_ring :: proc(p: ^Fit_Ring_Payload, painter: scene.Canvas_Painter) {
	r := painter.r
	b := painter.bounds
	if r == nil || b.w <= 0 || b.h <= 0 {
		return
	}
	cx := b.x + b.w * 0.5
	cy := b.y + b.h * 0.5
	rad := min(b.w, b.h) * 0.5 - 4.0
	sw: f32 = 4.5

	render.draw_circle(r, {cx, cy}, rad, p.bg_col, aa = true)
	render.draw_ring(r, {cx, cy}, rad, sw, p.track_col, aa = true)

	pct := clamp(f32(p.score) / 100.0, 0.0, 1.0)
	if pct > 0.01 {
		a0 := -f32(math.PI) * 0.5
		a1 := a0 + pct * 2.0 * f32(math.PI)
		render.draw_arc(r, {cx, cy}, rad, a0, a1, sw, p.arc_col, aa = true)
	}

	fnt := p.font if int(p.font) > 0 else render.font_bold(r)
	fs := clamp(min(b.w, b.h) * 0.24, f32(10.5), f32(16.0))
	total_w, lh, digit_w := measure_tabular_metrics(r, p.label, fs, fnt)
	asc := render.text_ascent(r, fs, fnt)
	tx := cx - total_w * 0.5
	ty := cy - lh * 0.5 + asc
	for idx := 0; idx < len(p.label); idx += 1 {
		ch := rune(p.label[idx])
		seg := p.label[idx:idx + 1]
		if ch >= '0' && ch <= '9' {
			cw, _ := render.measure_text(r, seg, fs, fnt)
			render.draw_text(r, seg, tx + max(f32(0), (digit_w - cw) * 0.5), ty, p.fg_col, fs, fnt)
			tx += digit_w
		} else {
			cw, _ := render.measure_text(r, seg, fs, fnt)
			render.draw_text(r, seg, tx, ty, p.fg_col, fs, fnt)
			tx += cw
		}
	}
}

fit_ring_gauge :: proc(score: int, is_stretch: bool, size: f32 = 56) -> ui.Node {
	fc := ui.current_ctx()
	assert(fc != nil, "fit_ring_gauge requires an active Frame_Ctx")
	th := cav.use_theme()
	p := th.palette

	payload := new(Fit_Ring_Payload, context.temp_allocator)
	payload^ = Fit_Ring_Payload{
		score     = clamp(score, 0, 100),
		label     = strings.clone(fmt.tprintf("%d%%", clamp(score, 0, 100)), context.temp_allocator),
		track_col = p.line,
		arc_col   = p.coral if is_stretch else p.green,
		bg_col    = p.surface,
		fg_col    = p.fg,
		font      = cav.resolve_font_bold(fc.sctx.renderer, th.fonts),
	}
	return scene.canvas(
		&fc.sctx,
		payload,
		draw_fit_ring,
		width  = size,
		height = size,
		min_w  = size,
		min_h  = size,
		clip   = false,
	)
}

@(private="file")
Voice_Mic_Payload :: struct {
	ink:       render.Color,
	accent:    render.Color,
	listening: bool,
	level:     f32,
}

@(private="package")
draw_voice_mic_in_rect :: proc(
	r: ^render.Renderer,
	b: render.Rect,
	ink: render.Color,
	accent: render.Color,
) {
	if r == nil || b.w <= 0 || b.h <= 0 {
		return
	}
	s := min(b.w, b.h) / 20.0
	sw := max(f32(1.4), 1.65 * s)
	col := ink
	cx := b.x + b.w * 0.5

	cap_w := 5.6 * s
	cap_h := 8.6 * s
	cap_x := cx - cap_w * 0.5
	cap_y := b.y + 2.2 * s
	cap_rad := cap_w * 0.5
	cap_rect := render.Rect{cap_x, cap_y, cap_w, cap_h}
	render.draw_round_rect(r, cap_rect, col, {cap_rad, cap_rad, cap_rad, cap_rad})
	inner_pad := max(f32(1.1), sw * 0.72)
	if cap_w > inner_pad * 2 && cap_h > inner_pad * 2 {
		in_rect := render.Rect{cap_x + inner_pad, cap_y + inner_pad, cap_w - inner_pad * 2, cap_h - inner_pad * 2}
		in_rad := max(f32(1.0), (cap_w - inner_pad * 2) * 0.5)
		render.draw_round_rect(r, in_rect, accent, {in_rad, in_rad, in_rad, in_rad})
	}

	arc_cy := b.y + 9.2 * s
	arc_rad := 5.4 * s
	render.draw_arc(r, {cx, arc_cy}, arc_rad, 0.0, f32(math.PI), sw, col, aa = true)

	stem_top := arc_cy + arc_rad
	stem_bot := b.y + 17.4 * s
	render.draw_line(r, {cx, stem_top}, {cx, stem_bot}, sw, col, aa = true)
	render.draw_line(r, {cx - 3.6 * s, stem_bot}, {cx + 3.6 * s, stem_bot}, sw, col, aa = true)
}

@(private="file")
draw_voice_mic :: proc(p: ^Voice_Mic_Payload, painter: scene.Canvas_Painter) {
	draw_voice_mic_in_rect(painter.r, painter.bounds, p.ink, p.accent)
}

voice_mic_glyph :: proc(size: f32 = 16, listening := false, level: f32 = 0) -> ui.Node {
	fc := ui.current_ctx()
	assert(fc != nil, "voice_mic_glyph requires an active Frame_Ctx")
	th := cav.use_theme()
	p := th.palette
	active_ink := render.rgb(0x141414) if p.is_dark else render.rgb(0xFFFFFF)
	active_accent := render.rgb(0xFFF8D6) if p.is_dark else p.coral
	payload := new(Voice_Mic_Payload, context.temp_allocator)
	payload^ = Voice_Mic_Payload{
		ink       = active_ink if listening else p.fg,
		accent    = active_accent if listening else p.surface,
		listening = listening,
		level     = clamp(level, 0, 1),
	}
	return scene.canvas(
		&fc.sctx,
		payload,
		draw_voice_mic,
		width  = size,
		height = size,
		min_w  = size,
		min_h  = size,
		clip   = false,
	)
}

@(private="file")
Voice_Level_Payload :: struct {
	level: f32,
	col:   render.Color,
	muted: render.Color,
}

@(private="file")
draw_voice_level_bar :: proc(p: ^Voice_Level_Payload, painter: scene.Canvas_Painter) {
	r := painter.r
	b := painter.bounds
	if r == nil || b.w <= 0 || b.h <= 0 {
		return
	}
	BARS :: 5
	weights := [BARS]f32{0.55, 0.85, 1.0, 0.78, 0.5}
	gap: f32 = 3.0
	bar_w := max(f32(2.5), (b.w - gap * f32(BARS - 1)) / f32(BARS))
	lvl := clamp(p.level, 0.08, 1.0)
	for i in 0 ..< BARS {
		h := clamp(b.h * (0.28 + 0.72 * lvl * weights[i]), f32(3.0), b.h)
		x := b.x + f32(i) * (bar_w + gap)
		y := b.y + (b.h - h) * 0.5
		col := p.col if (lvl * weights[i] > 0.14) else p.muted
		rad := bar_w * 0.5
		render.draw_round_rect(r, render.Rect{x, y, bar_w, h}, col, {rad, rad, rad, rad})
	}
}

voice_level_bar :: proc(level: f32, width: f32 = 42, height: f32 = 12, bar_col: Maybe(render.Color) = nil) -> ui.Node {
	fc := ui.current_ctx()
	assert(fc != nil, "voice_level_bar requires an active Frame_Ctx")
	th := cav.use_theme()
	p := th.palette
	eff_col := bar_col.? or_else p.ink
	payload := new(Voice_Level_Payload, context.temp_allocator)
	payload^ = Voice_Level_Payload{
		level = clamp(level, 0, 1),
		col   = eff_col,
		muted = p.fg_mute,
	}
	return scene.canvas(
		&fc.sctx,
		payload,
		draw_voice_level_bar,
		width  = width,
		height = height,
		min_w  = width,
		min_h  = height,
		clip   = false,
	)
}
