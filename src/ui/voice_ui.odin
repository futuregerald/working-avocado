package wa_ui

import "core:fmt"
import "core:os"
import "core:strings"
import cav "jatelo:cavendish"
import "jatelo:render"
import "jatelo:scene"
import "jatelo:ui"
import "../ai"
import "../model"
import "../sec"
import "../sys"
import "../voice"

Voice_Target :: enum u8 {
	None,
	Ask_Composer,
	Queue_Search,
	Notes_Composer,
}

@(private="file")
is_shared_tmp_dir :: proc(d: string) -> bool {
	c := strings.trim_right(strings.trim_space(d), "/")
	return c == "/tmp" || c == "/private/tmp" || c == "/var/tmp" || c == "/private/var/tmp"
}

app_state_voice_data_dir :: proc(st: ^App_State, allocator := context.temp_allocator) -> string {
	if st != nil && st.db_store != nil && len(st.db_store.db_path) > 0 && st.db_store.db_path != ":memory:" {
		d := os.dir(st.db_store.db_path)
		if len(d) > 0 && d != "." && !is_shared_tmp_dir(d) {
			return strings.clone(d, allocator)
		}
	}
	if dir, ok := sys.default_app_data_dir(allocator); ok {
		return dir
	}
	return ""
}

resolve_voice_cloud_api_key :: proc(st: ^App_State, allocator := context.temp_allocator) -> string {
	if st == nil || !st.settings.voice_cloud_opt_in || st.settings.voice_stt_mode != .Cloud {
		return ""
	}
	prov := strings.to_lower(strings.trim_space(st.settings.voice_cloud_provider), context.temp_allocator)
	acct := "api-key-gemini" if prov == "gemini" else "api-key-openai"
	if st.settings.vault_mode == "1password" {
		active_p := app_state_active_provider(st)
		op_matches_cloud := (prov == "gemini" && active_p == .Direct_Gemini) ||
			(prov != "gemini" && active_p == .Direct_OpenAI && len(strings.trim_space(st.settings.custom_base_url)) == 0)
		if op_matches_cloud {
			op_ref := strings.trim_space(st.settings.op_secret_ref)
			if len(op_ref) > 0 {
				if val, rerr := sec.resolve_op_uri(op_ref, st.op_runner, st.op_runner_user, 10_000, allocator); rerr == .None {
					return val
				}
			}
		}
	}
	if st.secrets.get != nil {
		if val, gerr := st.secrets.get(st.secrets.user, sec.SERVICE_NAME, acct, allocator); gerr == .None {
			return val
		}
	}
	return ""
}

app_state_cancel_voice :: proc(st: ^App_State) {
	if st == nil {
		return
	}
	if st.voice_capture.cancel != nil {
		st.voice_capture.cancel(st.voice_capture.user)
	}
	voice.voice_session_cancel(&st.voice_session)
	st.voice_listening = false
	st.voice_transcribing = false
	st.voice_rms_level = 0
	st.voice_elapsed_ms = 0
	st.voice_target = .None
	set_owned_str(&st.voice_status_text, "", st.allocator)
}

app_state_toggle_voice :: proc(st: ^App_State, target: Voice_Target) {
	if st == nil {
		return
	}
	if st.voice_transcribing {
		app_state_cancel_voice(st)
		return
	}
	if st.voice_listening {
		if st.voice_capture.stop_and_drain == nil {
			app_state_cancel_voice(st)
			return
		}
		samples, ok := st.voice_capture.stop_and_drain(st.voice_capture.user, context.allocator)
		st.voice_listening = false
		st.voice_rms_level = 0
		if !ok || len(samples) == 0 {
			if len(samples) > 0 { delete(samples) }
			st.voice_target = .None
			set_owned_str(&st.voice_status_text, "", st.allocator)
			show_toast(st, "No speech audio captured", "", .Info)
			return
		}
		defer delete(samples)

		data_dir := app_state_voice_data_dir(st, context.temp_allocator)
		cloud_key := resolve_voice_cloud_api_key(st, context.temp_allocator)
		defer {
			ck := cloud_key
			sec.wipe_string(&ck, context.temp_allocator)
		}
		cfg := voice.STT_Config{
			mode              = st.settings.voice_stt_mode,
			model_preset      = st.settings.voice_model_preset,
			cloud_opt_in      = st.settings.voice_cloud_opt_in,
			cloud_provider    = st.settings.voice_cloud_provider,
			whisper_bin       = st.settings.voice_whisper_bin,
			data_dir          = data_dir,
			api_key           = cloud_key,
			transport         = st.ai_transport,
			dns_resolver      = st.ai_session.dns_resolver,
			dns_resolver_user = st.ai_session.dns_resolver_user,
		}
		eng := st.voice_stt
		if eng.transcribe == nil {
			eng = voice.production_stt_engine()
		}
		if voice.voice_session_start_transcribe(&st.voice_session, eng, samples, cfg) {
			st.voice_transcribing = true
			set_owned_str(&st.voice_status_text, "Transcribing...", st.allocator)
		} else {
			st.voice_target = .None
			set_owned_str(&st.voice_status_text, "", st.allocator)
			show_toast(st, "Could not start speech transcription", "", .Warning)
		}
		return
	}

	if st.voice_capture.start == nil {
		show_toast(st, "Microphone input unavailable on this device", "", .Warning)
		return
	}
	ok, err_msg := st.voice_capture.start(st.voice_capture.user)
	if !ok {
		show_toast(st, "Could not start microphone", err_msg, .Warning)
		return
	}
	st.voice_target = target
	st.voice_listening = true
	st.voice_transcribing = false
	st.voice_rms_level = 0
	st.voice_elapsed_ms = 0
	set_owned_str(&st.voice_status_text, "Listening...", st.allocator)
}

app_state_start_model_download :: proc(st: ^App_State) {
	if st == nil || st.voice_model_downloading {
		return
	}
	data_dir := app_state_voice_data_dir(st, context.temp_allocator)
	if len(data_dir) == 0 {
		show_toast(st, "Could not resolve private data folder for model download", "", .Warning)
		return
	}
	models_dir, jerr := os.join_path([]string{data_dir, "models"}, context.temp_allocator)
	if jerr != nil {
		show_toast(st, "Could not prepare model folder", "", .Warning)
		return
	}
	if voice.voice_session_start_model_download(
		&st.voice_dl_session,
		voice.TINY_EN_MODEL_URL,
		voice.TINY_EN_MODEL_SHA256,
		models_dir,
		voice.TINY_EN_MODEL_FILENAME,
		st.ai_transport,
		st.ai_session.dns_resolver,
		st.ai_session.dns_resolver_user,
	) {
		st.voice_model_downloading = true
		st.voice_model_progress = 0.05
		show_toast(st, "Downloading local Tiny English model...", "Verified by SHA-256 on this device", .Info)
	}
}

@(private="file")
apply_voice_transcript :: proc(st: ^App_State, transcript: string) {
	clean := strings.trim_space(transcript)
	if len(clean) == 0 {
		return
	}
	switch st.voice_target {
	case .Ask_Composer:
		if len(strings.trim_space(st.ask_prompt_draft)) > 0 {
			joined := fmt.tprintf("%s %s", strings.trim_space(st.ask_prompt_draft), clean)
			set_owned_str(&st.ask_prompt_draft, joined, st.allocator)
		} else {
			set_owned_str(&st.ask_prompt_draft, clean, st.allocator)
		}
	case .Queue_Search:
		set_owned_str(&st.search_query, clean, st.allocator)
		app_state_recompute_visible_roles(st)
	case .Notes_Composer:
		if len(strings.trim_space(st.new_note_draft)) > 0 {
			joined := fmt.tprintf("%s %s", strings.trim_space(st.new_note_draft), clean)
			set_owned_str(&st.new_note_draft, joined, st.allocator)
		} else {
			set_owned_str(&st.new_note_draft, clean, st.allocator)
		}
	case .None:
	}
}

app_state_poll_voice :: proc(st: ^App_State, fc: ^ui.Frame_Ctx) {
	if st == nil {
		return
	}
	active := false
	if st.voice_listening && st.voice_capture.poll_level != nil {
		rms, elapsed, at_cap := st.voice_capture.poll_level(st.voice_capture.user)
		st.voice_rms_level = rms
		st.voice_elapsed_ms = elapsed
		active = true
		if at_cap {
			app_state_toggle_voice(st, st.voice_target)
		}
	}

	if res, has := voice.voice_session_poll_stt(&st.voice_session); has {
		defer voice.destroy_stt_result(&res, st.allocator)
		st.voice_transcribing = false
		set_owned_str(&st.voice_status_text, "", st.allocator)
		if res.ok {
			apply_voice_transcript(st, res.transcript)
		} else {
			show_toast(st, "Voice transcription failed", res.err_msg, .Warning)
		}
		st.voice_target = .None
		active = true
	}

	if dl, has_dl, prog := voice.voice_session_poll_download(&st.voice_dl_session); has_dl {
		defer voice.destroy_model_download_result(&dl, st.allocator)
		st.voice_model_downloading = false
		st.voice_model_progress = 1.0 if dl.ok else 0
		if dl.ok {
			show_toast(st, "Local voice model ready", voice.TINY_EN_MODEL_FILENAME, .Success)
		} else {
			show_toast(st, "Model download failed", dl.err_msg, .Warning)
		}
		active = true
	} else if st.voice_model_downloading {
		st.voice_model_progress = prog
		active = true
	}

	if (active || st.voice_transcribing) && fc != nil && fc.sctx.widgets != nil {
		scene.widget_request_frame_at(&fc.sctx, 1)
	}
}

@(private="file")
Voice_Mic_Btn_Payload :: struct {
	bg:          render.Color,
	hover_bg:    render.Color,
	border:      render.Color,
	ink:         render.Color,
	accent:      render.Color,
	focus_color: render.Color,
	listening:   bool,
	hovered:     bool,
	focused:     bool,
	pressed:     bool,
	disabled:    bool,
}

@(private="file")
draw_voice_mic_btn :: proc(p: ^Voice_Mic_Btn_Payload, painter: scene.Canvas_Painter) {
	r := painter.r
	b := painter.bounds
	if r == nil || b.w <= 0 || b.h <= 0 {
		return
	}
	sc: f32 = 0.984 if (p.pressed && !p.disabled) else 1.0
	dw := b.w * (1.0 - sc)
	dh := b.h * (1.0 - sc)
	face_rect := render.Rect{
		b.x + dw * 0.5,
		b.y + dh * 0.5,
		max(f32(4), b.w - dw),
		max(f32(4), b.h - dh),
	}

	rad: f32 = 9
	bdr_col := p.border
	fill := p.hover_bg if (p.hovered && !p.disabled && !p.pressed) else p.bg
	ink_col := p.ink
	acc_col := p.accent if p.listening else fill

	if p.disabled {
		bdr_col[3] *= 0.45
		fill[3] *= 0.45
		ink_col[3] *= 0.45
		acc_col[3] *= 0.45
	}

	render.draw_rect(r, face_rect, bdr_col, rad)
	in_b := render.Rect{
		face_rect.x + 1.5,
		face_rect.y + 1.5,
		max(f32(2), face_rect.w - 3.0),
		max(f32(2), face_rect.h - 3.0),
	}
	render.draw_rect(r, in_b, fill, max(f32(0), rad - 1.5))

	if p.focused && !p.disabled {
		ring := render.Rect{face_rect.x - 2, face_rect.y - 2, face_rect.w + 4, face_rect.h + 4}
		render.draw_rect_hollow(r, ring, 1.5, p.focus_color, rad + 2)
	}

	gsz := f32(16)
	gb := render.Rect{
		face_rect.x + (face_rect.w - gsz) * 0.5,
		face_rect.y + (face_rect.h - gsz) * 0.5,
		gsz,
		gsz,
	}
	draw_voice_mic_in_rect(r, gb, ink_col, acc_col)
}

voice_mic_button :: proc(st: ^App_State, target: Voice_Target, id_str: string, compact := false) -> ui.Node {
	fc := ui.current_ctx()
	th := cav.use_theme()
	p := th.palette
	is_active := (st.voice_listening || st.voice_transcribing) && st.voice_target == target
	is_other := (st.voice_listening || st.voice_transcribing) && st.voice_target != target
	btn_w := f32(34) if compact else f32(36)
	btn_h := f32(34) if compact else f32(36)

	rid := scene.widget_resolve_id(&fc.sctx, ui.scoped_id(id_str))
	hovered := false
	focused := false
	focus_vis := false
	pressed := false
	clicked := false
	bounds: render.Rect

	if fc.sctx.widgets != nil {
		wst := scene.widget_get(&fc.sctx, rid, .Canvas)
		bounds = wst.last_rect
		if !is_other {
			scene.widget_make_focusable(&fc.sctx, rid)
			focused = scene.widget_has_focus(&fc.sctx, rid)
			ws := fc.sctx.widgets
			in_overlay := ws.frame > 1 && wst.last_overlay_frame == ws.frame - 1
			overlay_blocked := scene.mouse_over_overlay(&fc.sctx) && !in_overlay
			kbd_overlay_blocked := len(ws.overlay_rects_prev) > 0 && !in_overlay
			topmost := !overlay_blocked && scene.widget_is_topmost_interactive(&fc.sctx, rid)
			hovered = topmost
			if fc.sctx.input != nil {
				inp := fc.sctx.input
				if topmost && inp.mouse_pressed[.Left] {
					scene.widget_focus(&fc.sctx, rid)
					focused = true
					if !st.settings.reduced_motion {
						cav.spawn_burst(bounds)
					}
					if inp.mouse_released[.Left] {
						clicked = true
						wst.pressed = false
					} else {
						wst.pressed = true
					}
				} else if wst.pressed && inp.mouse_released[.Left] {
					wst.pressed = false
					if topmost {
						clicked = true
					}
				} else if wst.pressed && !inp.mouse_buttons[.Left] {
					wst.pressed = false
				}
				if focused && !kbd_overlay_blocked && (.Enter in inp.keys_pressed || .Space in inp.keys_pressed) {
					clicked = true
					if !st.settings.reduced_motion {
						cav.spawn_burst(bounds)
					}
				}
			}
			focus_vis = scene.widget_focus_visible(&fc.sctx, rid)
		} else {
			wst.pressed = false
		}
		pressed = wst.pressed
		scene.widget_set(&fc.sctx, rid, wst)
	}

	if clicked && !is_other {
		if fc.sctx.widgets != nil {
			scene.widget_request_frame_at(&fc.sctx, 1)
		}
		app_state_toggle_voice(st, target)
		is_active = (st.voice_listening || st.voice_transcribing) && st.voice_target == target
	}

	a11y_lbl := "Stop voice recording" if is_active else "Start voice dictation"
	if fc.sctx.a11y != nil {
		scene.a11y_emit(
			fc.sctx.a11y,
			.Button,
			a11y_lbl,
			id       = rid,
			bounds   = bounds,
			focused  = focused && !is_other,
			disabled = is_other,
		)
	}

	bg_col := p.coral if is_active else (p.bg_muted if p.is_dark else p.surface)
	hover_col := p.coral if is_active else (render.color_tint(p.bg_muted, 0.06) if p.is_dark else p.bg_subtle)
	bdr_col: render.Color
	if is_active {
		bdr_col = render.rgb(0xFFFFFF) if p.is_dark else render.rgb(0x141414)
	} else {
		bdr_col = control_border_color(p.is_dark)
	}
	active_ink := render.rgb(0x141414) if p.is_dark else render.rgb(0xFFFFFF)
	active_accent := render.rgb(0xFFF8D6) if p.is_dark else bg_col

	payload := new(Voice_Mic_Btn_Payload, context.temp_allocator)
	payload^ = Voice_Mic_Btn_Payload{
		bg          = bg_col,
		hover_bg    = hover_col,
		border      = bdr_col,
		ink         = active_ink if is_active else p.fg,
		accent      = active_accent if is_active else bg_col,
		focus_color = p.yellow if p.is_dark else p.ink,
		listening   = is_active,
		hovered     = hovered,
		focused     = focus_vis,
		pressed     = pressed,
		disabled    = is_other,
	}
	return scene.canvas(
		&fc.sctx,
		payload,
		draw_voice_mic_btn,
		id     = rid,
		width  = btn_w,
		height = btn_h,
		min_w  = btn_w,
		min_h  = btn_h,
		cursor = .Default if is_other else .Pointer,
		clip   = false,
	)
}

format_voice_timer :: proc(
	elapsed_ms: int,
	max_ms := sys.AUDIO_MAX_SECONDS * 1000,
	allocator := context.temp_allocator,
) -> string {
	cap_ms := max_ms if max_ms > 0 else 60_000
	clamped_ms := clamp(elapsed_ms, 0, cap_ms)
	el_s := clamped_ms / 1000
	max_s := cap_ms / 1000
	return fmt.aprintf("%d:%02d / %d:%02d", el_s / 60, el_s % 60, max_s / 60, max_s % 60, allocator = allocator)
}

voice_status_pill_colors :: proc(transcribing: bool) -> (bg: render.Color, fg: render.Color, border: render.Color) {
	if transcribing {
		return render.rgb(0xFFF3B0), render.rgb(0x141414), render.rgb(0x8C6000)
	}
	return render.rgb(0xC93518), render.rgb(0xFFFFFF), render.rgb(0x141414)
}

voice_status_pill :: proc(st: ^App_State, target: Voice_Target) -> (ui.Node, bool) {
	if st == nil || st.voice_target != target || (!st.voice_listening && !st.voice_transcribing) {
		return {}, false
	}
	fc := ui.current_ctx()
	th := cav.use_theme()
	fnt_semi := cav.resolve_font_semibold(fc.sctx.renderer, th.fonts)
	bg_col, fg_col, bdr_col := voice_status_pill_colors(st.voice_transcribing)

	if st.voice_transcribing {
		is_cloud := st.settings.voice_stt_mode == .Cloud && st.settings.voice_cloud_opt_in
		label := "Transcribing via cloud..." if is_cloud else "Transcribing locally..."
		leading := ui.icon_view(&fc.sctx, .Sparkles, size = 11, color = fg_col) if is_cloud else voice_lock_glyph(11, fg_col)
		pill := scene.row(
			leading,
			ui.text(label, st = ui.Style{font_size = 11.0, font_id = fnt_semi, color = fg_col}),
			spacing      = 6,
			padding      = scene.pad_xy(10, 4),
			bg           = bg_col,
			radius       = 999,
			border_width = 1,
			border_color = bdr_col,
			cross_align  = .Center,
		)
		return pill, true
	}

	timer_str := format_voice_timer(st.voice_elapsed_ms)
	label := fmt.tprintf("Listening %s · Esc", timer_str)
	bar := voice_level_bar(st.voice_rms_level, 42, 12, fg_col)
	pill := scene.row(
		bar,
		wa_tabular_text(label, 11.0, fg_col, fnt_semi),
		spacing      = 8,
		padding      = scene.pad_xy(10, 4),
		bg           = bg_col,
		radius       = 999,
		border_width = 1,
		border_color = bdr_col,
		cross_align  = .Center,
	)
	return pill, true
}
