package wa_ui

import "core:math"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import "jatelo:anim"
import cav "jatelo:cavendish"
import "jatelo:render"
import "jatelo:scene"
import "jatelo:ui"

@(private="file")
WA_Button_Payload :: struct {
	label:        string,
	icon:         ui.Icon_Kind,
	chevron_left: bool,
	bg:           render.Color,
	fg:           render.Color,
	border:       render.Color,
	focus_color:  render.Color,
	font:         render.Font_ID,
	press_p:      f32,
	face_h:       f32,
	radius:       f32,
	border_w:     f32,
	font_size:    f32,
	focused:      bool,
	disabled:     bool,
}

@(private="file")
draw_wa_button :: proc(p: ^WA_Button_Payload, painter: scene.Canvas_Painter) {
	r := painter.r
	b := painter.bounds
	if r == nil || b.w <= 0 || b.h <= 0 {
		return
	}
	sc := f32(1.0) if p.disabled else cav.press_scale(p.press_p)
	dw := b.w * (1.0 - sc)
	dh := p.face_h * (1.0 - sc)
	dy := f32(0) if p.disabled else (f32(1.0) * p.press_p)

	face_rect := render.Rect{
		b.x + dw * 0.5,
		b.y + dy + dh * 0.5,
		max(f32(4), b.w - dw),
		max(f32(4), p.face_h - dh),
	}

	if p.border_w > 0 && p.border[3] > 0 {
		render.draw_rect(r, face_rect, p.border, p.radius)
	}

	inset := p.border_w if (p.border_w > 0 && p.border[3] > 0) else f32(0)
	inner := render.Rect{
		face_rect.x + inset,
		face_rect.y + inset,
		max(f32(0), face_rect.w - 2 * inset),
		max(f32(0), face_rect.h - 2 * inset),
	}
	if p.bg[3] > 0 {
		render.draw_rect(r, inner, p.bg, max(f32(0), p.radius - inset))
	}

	if p.focused && !p.disabled {
		ring := render.Rect{face_rect.x - 2, face_rect.y - 2, face_rect.w + 4, face_rect.h + 4}
		render.draw_rect_hollow(r, ring, 1.5, p.focus_color, p.radius + 2)
	}

	fnt := p.font if int(p.font) > 0 else render.font_bold(r)
	has_icon := p.icon != .None || p.chevron_left
	icon_sz := p.font_size + 1.0
	icon_gap: f32 = 6.0 if (has_icon && len(p.label) > 0) else 0
	tw: f32 = 0
	lh: f32 = p.font_size * 1.2
	if len(p.label) > 0 {
		tw, lh = render.measure_text(r, p.label, p.font_size, fnt)
	}
	content_w := (icon_sz if has_icon else 0) + icon_gap + tw
	cx := face_rect.x + (face_rect.w - content_w) * 0.5

	if painter.dl != nil && inner.w > 0 && inner.h > 0 {
		render.draw_list_push_clip(painter.dl, inner)
	}
	if has_icon {
		iy := face_rect.y + (face_rect.h - icon_sz) * 0.5
		if p.chevron_left {
			ib := render.Rect{cx, iy, icon_sz, icon_sz}
			s := icon_sz / 16.0
			sw := max(f32(1.4), 1.85 * s)
			pts := [3][2]f32{
				{ib.x + 10.5 * s, ib.y + 3.2 * s},
				{ib.x + 5.5 * s, ib.y + 8.0 * s},
				{ib.x + 10.5 * s, ib.y + 12.8 * s},
			}
			render.draw_polyline(r, pts[:], sw, p.fg, aa = true)
		} else {
			ui.draw_icon(r, p.icon, render.Rect{cx, iy, icon_sz, icon_sz}, p.fg, 1.85)
		}
		cx += icon_sz + icon_gap
	}
	if len(p.label) > 0 {
		asc := render.text_ascent(r, p.font_size, fnt)
		ty := face_rect.y + (face_rect.h - lh) * 0.5 + asc
		render.draw_text(r, p.label, cx, ty, p.fg, p.font_size, fnt)
	}
	if painter.dl != nil && inner.w > 0 && inner.h > 0 {
		render.draw_list_pop_clip(painter.dl)
	}
}

wa_button :: proc(props: cav.Button_Props) -> ui.Node {
	return wa_button_impl(props, false)
}

wa_chevron_left_button :: proc(props: cav.Button_Props) -> ui.Node {
	return wa_button_impl(props, true)
}

@(private="file")
wa_button_impl :: proc(props: cav.Button_Props, chevron_left: bool) -> ui.Node {
	if !chevron_left && !props.disabled && !(props.variant == .Secondary && !props.on_header) {
		return cav.button(props)
	}

	fc := ui.current_ctx()
	assert(fc != nil, "wa_button requires an active Frame_Ctx")
	theme := cav.use_theme()
	p := theme.palette
	ty := theme.typography

	raw_id := ui.scoped_id(props.key) if len(props.key) > 0 else ui.Widget_ID(0)
	rid := scene.widget_resolve_id(&fc.sctx, raw_id)

	bg, hover_bg, fg, bdr: render.Color
	bdr_w: f32 = 1.5
	use_bold := false

	if props.disabled {
		bg = p.bg_muted if p.is_dark else p.bg_subtle
		hover_bg = bg
		fg = disabled_fg_color(p.is_dark)
		bdr = p.line
		bdr_w = 1.0
		use_bold = props.variant == .Primary || props.variant == .Ink
	} else {
		bg = p.bg_muted if p.is_dark else p.surface
		hover_bg = render.color_tint(p.bg_muted, 0.06) if p.is_dark else p.bg_subtle
		fg = p.fg
		bdr = control_border_color(p.is_dark)
		bdr_w = 1.5
		use_bold = false
	}

	face_h: f32 = 36
	pad_x: f32 = 14
	font_sz: f32 = ty.button_label
	rad: f32 = 10
	switch props.size {
	case .Compact:
		face_h = 30
		pad_x = 11
		font_sz = ty.compact_button_label
		rad = 9
	case .Default:
		face_h = 36
		pad_x = 14
		font_sz = ty.button_label
		rad = 10
	case .Large:
		face_h = 42
		pad_x = 18
		font_sz = ty.button_label + 1.0
		rad = 11
	}

	burst_enabled := props.burst.? or_else true
	reduced := cav.reduced_motion()
	now_ns: i64
	if fc.sctx.now_ns > 0 {
		now_ns = fc.sctx.now_ns
	} else if fc.anim != nil && fc.anim.now_ns > 0 {
		now_ns = fc.anim.now_ns
	} else {
		now_ns = time.now()._nsec
	}

	hovered := false
	focused := false
	focus_vis := false
	pressed := false
	pulse_active := false
	clicked := false
	bounds: render.Rect

	if fc.sctx.widgets != nil {
		if !props.disabled {
			scene.widget_make_focusable(&fc.sctx, rid)
		}
		st := scene.widget_get(&fc.sctx, rid, .Canvas)
		bounds = st.last_rect
		ws := fc.sctx.widgets
		in_overlay := ws.frame > 1 && st.last_overlay_frame == ws.frame - 1
		overlay_blocked := scene.mouse_over_overlay(&fc.sctx) && !in_overlay
		kbd_overlay_blocked := len(ws.overlay_rects_prev) > 0 && !in_overlay
		topmost := !props.disabled && !overlay_blocked && scene.widget_is_topmost_interactive(&fc.sctx, rid)
		hovered = topmost
		focused = !props.disabled && scene.widget_has_focus(&fc.sctx, rid)

		if !props.disabled && fc.sctx.input != nil {
			inp := fc.sctx.input
			if topmost && inp.mouse_pressed[.Left] {
				scene.widget_focus(&fc.sctx, rid)
				focused = true
				if burst_enabled {
					cav.spawn_burst_at(bounds, inp.mouse_pos, true)
				}
				if inp.mouse_released[.Left] {
					clicked = true
					st.pressed = false
					if !reduced {
						st.press_pulse_until_ns = max(i64) if now_ns > max(i64) - ui.TACTILE_CLICK_PULSE_NS else now_ns + ui.TACTILE_CLICK_PULSE_NS
					}
				} else {
					st.pressed = true
				}
			} else if st.pressed && inp.mouse_released[.Left] {
				st.pressed = false
				if topmost {
					clicked = true
					if !reduced && st.anim_t < 0.7 {
						st.press_pulse_until_ns = max(i64) if now_ns > max(i64) - ui.TACTILE_CLICK_PULSE_NS else now_ns + ui.TACTILE_CLICK_PULSE_NS
					}
				}
			} else if st.pressed && !inp.mouse_buttons[.Left] {
				st.pressed = false
			}

			if focused && !kbd_overlay_blocked && (.Enter in inp.keys_pressed || .Space in inp.keys_pressed) {
				clicked = true
				if burst_enabled {
					cav.spawn_burst_at(bounds, {}, false)
				}
				if !reduced {
					st.press_pulse_until_ns = max(i64) if now_ns > max(i64) - ui.TACTILE_CLICK_PULSE_NS else now_ns + ui.TACTILE_CLICK_PULSE_NS
				}
			}
		} else {
			st.pressed = false
			st.press_pulse_until_ns = 0
		}

		if reduced {
			st.press_pulse_until_ns = 0
		} else if st.press_pulse_until_ns > 0 {
			remaining := st.press_pulse_until_ns - now_ns
			if remaining > 0 && remaining <= ui.TACTILE_CLICK_PULSE_NS {
				pulse_active = true
				scene.widget_request_frame_at(&fc.sctx, st.press_pulse_until_ns)
				if fc.anim != nil {
					anim.manager_schedule_wake(fc.anim, st.press_pulse_until_ns)
				}
			} else {
				st.press_pulse_until_ns = 0
			}
		}

		pressed = st.pressed
		focus_vis = !props.disabled && scene.widget_focus_visible(&fc.sctx, rid)
		scene.widget_set(&fc.sctx, rid, st)
	}

	if clicked && !props.disabled {
		if fc.sctx.widgets != nil {
			scene.widget_request_frame_at(&fc.sctx, 1)
		}
		_ = ui.invoke_handler(props.on_click)
	}

	visual_pressed := !props.disabled && (pressed || pulse_active)
	press_target: f32 = 1.0 if visual_pressed else 0.0
	press_p := clamp(
		anim.animate_f32(fc.anim, anim.transition_key_u64(u64(rid), 0xca01), press_target, cav.DUR_PRESS, anim.EASE_SNAPPY),
		0, 1,
	)
	if fc.sctx.widgets != nil {
		if st_ptr, ok := &fc.sctx.widgets.states[rid]; ok {
			st_ptr.anim_t = press_p
		}
	}

	target_fill := hover_bg if (!props.disabled && hovered && press_p < 0.05) else bg
	anim_fill := anim.animate_color(
		fc.anim,
		anim.transition_key_u64(u64(rid), 0xca05),
		target_fill,
		cav.DUR_HOVER,
		anim.EASE_OUT,
	)
	target_bdr := render.color_tint(bdr, 0.08) if (!props.disabled && hovered && bdr[3] > 0) else bdr
	anim_bdr := anim.animate_color(
		fc.anim,
		anim.transition_key_u64(u64(rid), 0xca06),
		target_bdr,
		cav.DUR_HOVER,
		anim.EASE_OUT,
	)

	r := fc.sctx.renderer
	fnt := cav.resolve_font_bold(r, theme.fonts) if use_bold else cav.resolve_font_semibold(r, theme.fonts)
	tw: f32 = 0
	if len(props.label) > 0 {
		if r != nil {
			tw, _ = render.measure_text(r, props.label, font_sz, fnt)
		}
		if tw <= 0 {
			tw = f32(len(props.label)) * font_sz * 0.62
		}
	}
	has_icon := props.icon != .None || chevron_left
	icon_extra: f32 = (font_sz + 1.0) if has_icon else 0
	gap_extra: f32 = 6.0 if (has_icon && len(props.label) > 0) else 0
	content_w := math.ceil(tw + icon_extra + gap_extra) + pad_x * 2 + bdr_w * 2
	safe_min_w := f32(0) if (math.is_nan(props.min_width) || math.is_inf(props.min_width) || props.min_width < 0) else props.min_width
	safe_w := f32(0) if (math.is_nan(props.width) || math.is_inf(props.width) || props.width < 0) else props.width
	calc_w := safe_w if safe_w > 0 else max(max(f32(36), safe_min_w), content_w)
	outer_h := face_h

	a11y_lbl := props.a11y_label if len(props.a11y_label) > 0 else props.label
	if fc.sctx.a11y != nil && len(a11y_lbl) > 0 {
		scene.a11y_emit(
			fc.sctx.a11y,
			.Button,
			a11y_lbl,
			id       = rid,
			bounds   = bounds,
			focused  = focused && !props.disabled,
			disabled = props.disabled,
		)
	}

	payload := new(WA_Button_Payload, context.temp_allocator)
	payload^ = WA_Button_Payload{
		label        = strings.clone(props.label, context.temp_allocator),
		icon         = props.icon,
		chevron_left = chevron_left,
		bg           = anim_fill,
		fg           = fg,
		border       = anim_bdr,
		focus_color  = p.yellow if p.is_dark else p.ink,
		font         = fnt,
		press_p      = press_p,
		face_h       = face_h,
		radius       = rad,
		border_w     = bdr_w,
		font_size    = font_sz,
		focused      = focus_vis,
		disabled     = props.disabled,
	}

	node := scene.canvas(
		&fc.sctx,
		payload,
		draw_wa_button,
		id     = rid,
		width  = calc_w,
		height = outer_h,
		min_w  = calc_w,
		min_h  = outer_h,
		cursor = .Default if props.disabled else .Pointer,
		clip   = false,
	)

	if props.st != {} {
		return ui.box(node, st = props.st)
	}
	return node
}

wa_prose_text :: proc(
	str: string,
	font_size: f32,
	line_height: f32,
	color: render.Color,
	font_id: render.Font_ID = 0,
	max_width: f32 = 0,
	selectable: bool = false,
) -> ui.Node {
	return ui.rich_text(
		ui.t(str, st = ui.Style{font_size = font_size, color = color, font_id = font_id}),
		max_width   = max_width,
		size        = font_size,
		line_height = line_height,
		selectable  = selectable,
	)
}

@(private="file")
Tabular_Text_Payload :: struct {
	text:      string,
	font_size: f32,
	color:     render.Color,
	font:      render.Font_ID,
	align:     scene.Cross_Align,
}

@(private="file")
is_ascii_digit :: proc(r: rune) -> bool {
	return r >= '0' && r <= '9'
}

@(private="package")
measure_tabular_metrics :: proc(
	r: ^render.Renderer,
	str: string,
	font_size: f32,
	font: render.Font_ID,
) -> (total_w: f32, line_h: f32, digit_w: f32) {
	if r == nil {
		digit_w = font_size * 0.62
		line_h = math.ceil(font_size * 1.25)
		i := 0
		for i < len(str) {
			ch, sz := utf8.decode_rune_in_string(str[i:])
			if sz <= 0 { sz = 1 }
			if is_ascii_digit(ch) {
				total_w += digit_w
			} else if ch == ' ' || ch == '.' || ch == ',' || ch == ':' || ch == '/' || ch == '-' {
				total_w += font_size * 0.34
			} else {
				total_w += font_size * 0.56
			}
			i += sz
		}
		return math.ceil(total_w), line_h, digit_w
	}

	fnt := font
	digits := [10]string{"0", "1", "2", "3", "4", "5", "6", "7", "8", "9"}
	for d in digits {
		dw, lh := render.measure_text(r, d, font_size, fnt)
		if dw > digit_w { digit_w = dw }
		if lh > line_h { line_h = lh }
	}
	if digit_w <= 0 { digit_w = font_size * 0.62 }
	if line_h <= 0 { line_h = math.ceil(font_size * 1.25) }

	i := 0
	for i < len(str) {
		ch, sz := utf8.decode_rune_in_string(str[i:])
		if sz <= 0 { sz = 1 }
		seg := str[i:i + sz]
		if is_ascii_digit(ch) {
			total_w += digit_w
		} else {
			cw, _ := render.measure_text(r, seg, font_size, fnt)
			total_w += cw if cw > 0 else font_size * 0.34
		}
		i += sz
	}
	return math.ceil(total_w), math.ceil(line_h), digit_w
}

@(private="file")
draw_wa_tabular_text :: proc(p: ^Tabular_Text_Payload, painter: scene.Canvas_Painter) {
	r := painter.r
	b := painter.bounds
	if r == nil || b.w <= 0 || b.h <= 0 || len(p.text) == 0 {
		return
	}
	fnt := p.font
	total_w, line_h, digit_w := measure_tabular_metrics(r, p.text, p.font_size, fnt)
	x := b.x
	switch p.align {
	case .Center:
		x = b.x + max(f32(0), (b.w - total_w) * 0.5)
	case .End:
		x = b.x + max(f32(0), b.w - total_w)
	case .Start, .Stretch:
		x = b.x
	}
	asc := render.text_ascent(r, p.font_size, fnt)
	y := b.y + (b.h - line_h) * 0.5 + asc

	i := 0
	for i < len(p.text) {
		ch, sz := utf8.decode_rune_in_string(p.text[i:])
		if sz <= 0 { sz = 1 }
		seg := p.text[i:i + sz]
		if is_ascii_digit(ch) {
			cw, _ := render.measure_text(r, seg, p.font_size, fnt)
			dx := max(f32(0), (digit_w - cw) * 0.5)
			render.draw_text(r, seg, x + dx, y, p.color, p.font_size, fnt)
			x += digit_w
		} else {
			cw, _ := render.measure_text(r, seg, p.font_size, fnt)
			render.draw_text(r, seg, x, y, p.color, p.font_size, fnt)
			x += cw if cw > 0 else p.font_size * 0.34
		}
		i += sz
	}
}

wa_tabular_text :: proc(
	str: string,
	font_size: f32,
	color: render.Color,
	font_id: render.Font_ID = 0,
	align: scene.Cross_Align = .Start,
) -> ui.Node {
	fc := ui.current_ctx()
	assert(fc != nil, "wa_tabular_text requires an active Frame_Ctx")
	total_w, line_h, _ := measure_tabular_metrics(fc.sctx.renderer, str, font_size, font_id)
	calc_w := max(f32(4), total_w)
	calc_h := max(f32(12), line_h)

	rid := scene.widget_resolve_id(&fc.sctx, 0)
	bounds: render.Rect
	if fc.sctx.widgets != nil {
		wst := scene.widget_get(&fc.sctx, rid, .Canvas)
		bounds = wst.last_rect
	}
	if fc.sctx.a11y != nil && len(str) > 0 {
		scene.a11y_emit(
			fc.sctx.a11y,
			.Text,
			str,
			id         = rid,
			bounds     = bounds,
			text_value = str,
		)
	}

	payload := new(Tabular_Text_Payload, context.temp_allocator)
	payload^ = Tabular_Text_Payload{
		text      = strings.clone(str, context.temp_allocator),
		font_size = font_size,
		color     = color,
		font      = font_id,
		align     = align,
	}
	return scene.canvas(
		&fc.sctx,
		payload,
		draw_wa_tabular_text,
		id              = rid,
		width           = calc_w,
		height          = calc_h,
		min_w           = calc_w,
		min_h           = calc_h,
		clip            = false,
		non_interactive = true,
	)
}
