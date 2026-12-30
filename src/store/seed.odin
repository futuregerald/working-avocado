package wa_store

import "core:crypto/hash"
import "core:encoding/hex"
import "core:strings"
import "jatelo:db"
import "../model"
import "../sec"

@(private="file")
seed_resume_sha256 :: proc(text: string, allocator := context.temp_allocator) -> string {
	trimmed := strings.trim_space(text)
	if len(trimmed) == 0 {
		return ""
	}
	digest: [32]u8
	hash.hash_string_to_buffer(.SHA256, trimmed, digest[:])
	encoded := hex.encode(digest[:], allocator)
	return strings.to_lower(string(encoded), allocator)
}

@(private="file")
Seed_Ctx :: struct {
	seeds:  [2]model.Demo_Profile_Seed,
	cipher: ^sec.Cipher,
}

seed_demo_profiles :: proc(s: ^Store) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	ctx := Seed_Ctx{
		seeds  = model.demo_seed_profiles(),
		cipher = s.cipher,
	}
	return db.tx_with_user(s.conn, &ctx, proc(c: ^db.DB, u: rawptr) -> db.Error {
		p := cast(^Seed_Ctx)u
		omit_notes := p.cipher != nil && p.cipher.initialized
		for ps in p.seeds {
			_, exists, qerr := db.query_one(i64, c, "SELECT id FROM profiles WHERE slug = ?", db.arg(ps.slug))
			if !db.error_ok(qerr) {
				return qerr
			}
			if exists {
				continue
			}

			p_ver := 1 if omit_notes else 0
			pres, perr := db.exec(
				c,
				`INSERT INTO profiles(slug, display_name, first_name, email, monogram, subtitle, quote_idx, enc_version, created_at, updated_at)
				 VALUES(?, ?, ?, ?, ?, ?, 0, ?, datetime('now'), datetime('now'))`,
				db.arg(ps.slug),
				db.arg(ps.display_name),
				db.arg(ps.first_name),
				db.arg(ps.email),
				db.arg(ps.monogram),
				db.arg(ps.subtitle),
				db.arg(p_ver),
			)
			if !db.error_ok(perr) {
				return perr
			}
			pid := pres.last_insert_rowid

			enc_rfp, r_ver, er1 := encrypt_col(p.cipher, ps.resume_file, pid, "resumes", "file_path", context.temp_allocator)
			if !db.error_ok(er1) { return er1 }
			enc_rbt, _, er2 := encrypt_col(p.cipher, ps.resume_text, pid, "resumes", "body_text", context.temp_allocator)
			if !db.error_ok(er2) { return er2 }

			if _, rerr := db.exec(
				c,
				`INSERT INTO resumes(profile_id, label, mode, file_path, body_text, is_primary, enc_version, updated_at)
				 VALUES(?, ?, ?, ?, ?, 1, ?, datetime('now'))`,
				db.arg(pid),
				db.arg(ps.resume_label),
				db.arg(model.resume_mode_label(ps.resume_mode)),
				db.arg(enc_rfp),
				db.arg(enc_rbt),
				db.arg(r_ver),
			); !db.error_ok(rerr) {
				return rerr
			}

			for rs, r_idx in ps.roles {
				rres, rierr := db.exec(
					c,
					`INSERT INTO roles(
						profile_id, slug, company, title, comp_display, pay_max_k,
						location, work_mode, fit_score, fit_tier, age_label, age_days,
						stage, stage_note, source, org_note, apply_url, why_fits,
						vibe_source, vibe_text, stretch_note, full_jd_mandate,
						full_jd_responsibilities, full_jd_requirements, full_jd_benefits,
						feedback, is_new, sort_order, created_at, updated_at
					) VALUES(
						?, ?, ?, ?, ?, ?,
						?, ?, ?, ?, ?, ?,
						?, ?, ?, ?, ?, ?,
						?, ?, ?, ?,
						?, ?, ?,
						?, ?, ?, datetime('now'), datetime('now')
					)`,
					db.arg(pid),
					db.arg(rs.slug),
					db.arg(rs.company),
					db.arg(rs.title),
					db.arg(rs.comp_display),
					db.arg(rs.pay_max_k),
					db.arg(rs.location),
					db.arg(model.work_mode_label(rs.work_mode)),
					db.arg(rs.fit_score),
					db.arg(model.fit_tier_label(rs.fit_tier)),
					db.arg(rs.age_label),
					db.arg(rs.age_days),
					db.arg(model.stage_label(rs.stage)),
					db.arg(rs.stage_note),
					db.arg(rs.source),
					db.arg(rs.org_note),
					db.arg(rs.apply_url),
					db.arg(rs.why_fits),
					db.arg(rs.vibe_source),
					db.arg(rs.vibe_text),
					db.arg(rs.stretch_note),
					db.arg(rs.full_jd_mandate),
					db.arg(rs.full_jd_responsibilities),
					db.arg(rs.full_jd_requirements),
					db.arg(rs.full_jd_benefits),
					db.arg(model.feedback_label(rs.feedback)),
					db.arg(rs.is_new),
					db.arg(r_idx),
				)
				if !db.error_ok(rierr) {
					return rierr
				}
				rid := rres.last_insert_rowid

				if len(rs.cover_letter) > 0 {
					enc_cl, cl_ver, ecl := encrypt_col(p.cipher, rs.cover_letter, pid, "cover_letters", "body", context.temp_allocator)
					if !db.error_ok(ecl) { return ecl }
					if _, cerr := db.exec(
						c,
						`INSERT INTO cover_letters(profile_id, role_id, body, saved, enc_version, updated_at)
						 VALUES(?, ?, ?, ?, ?, datetime('now'))`,
						db.arg(pid),
						db.arg(rid),
						db.arg(enc_cl),
						db.arg(rs.letter_saved),
						db.arg(cl_ver),
					); !db.error_ok(cerr) {
						return cerr
					}
				}

				for pr, p_idx in rs.prep {
					pr_src := "Skill-Gap Coach" if pr.kind == .Improvement else "JD Analysis"
					if _, prerr := db.exec(
						c,
						`INSERT INTO prep_items(profile_id, role_id, kind, prompt, hint, user_notes, source, done, sort_order)
						 VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?)`,
						db.arg(pid),
						db.arg(rid),
						db.arg(model.prep_kind_label(pr.kind)),
						db.arg(pr.prompt),
						db.arg(pr.hint),
						db.arg(pr.user_notes),
						db.arg(pr_src),
						db.arg(pr.done),
						db.arg(p_idx),
					); !db.error_ok(prerr) {
						return prerr
					}
				}

				for nt in rs.notes {
					enc_nt, nt_ver, ent := encrypt_col(p.cipher, nt.body, pid, "role_notes", "body", context.temp_allocator)
					if !db.error_ok(ent) { return ent }
					if _, nerr := db.exec(
						c,
						`INSERT INTO role_notes(profile_id, role_id, body, ai_learn, enc_version, created_at, updated_at)
						 VALUES(?, ?, ?, 0, ?, ?, datetime('now'))`,
						db.arg(pid),
						db.arg(rid),
						db.arg(enc_nt),
						db.arg(nt_ver),
						db.arg(nt.created_at),
					); !db.error_ok(nerr) {
						return nerr
					}
				}

				if rs.offer.has_offer {
					o := rs.offer
					enc_on, o_ver, eo := encrypt_col(p.cipher, o.notes, pid, "offer_details", "notes", context.temp_allocator)
					if !db.error_ok(eo) { return eo }
					if _, oerr := db.exec(
						c,
						`INSERT INTO offer_details(profile_id, role_id, base_salary, annual_bonus, equity, sign_on, deadline, benefits, notes, enc_version, updated_at)
						 VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, datetime('now'))`,
						db.arg(pid),
						db.arg(rid),
						db.arg(o.base_salary),
						db.arg(o.annual_bonus),
						db.arg(o.equity),
						db.arg(o.sign_on),
						db.arg(o.deadline),
						db.arg(o.benefits),
						db.arg(enc_on),
						db.arg(o_ver),
					); !db.error_ok(oerr) {
						return oerr
					}
				}

				for vt in rs.vault {
					enc_vfp, v_ver, ev1 := encrypt_col(p.cipher, vt.file_path, pid, "offer_vault_items", "file_path", context.temp_allocator)
					if !db.error_ok(ev1) { return ev1 }
					enc_vct, _, ev2 := encrypt_col(p.cipher, vt.content, pid, "offer_vault_items", "content", context.temp_allocator)
					if !db.error_ok(ev2) { return ev2 }
					if _, verr := db.exec(
						c,
						`INSERT INTO offer_vault_items(profile_id, role_id, kind, title, category, meta, file_path, content, ai_learn, enc_version, created_at)
						 VALUES(?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?)`,
						db.arg(pid),
						db.arg(rid),
						db.arg(model.vault_kind_label(vt.kind)),
						db.arg(vt.title),
						db.arg(vt.category),
						db.arg(vt.meta),
						db.arg(enc_vfp),
						db.arg(enc_vct),
						db.arg(v_ver),
						db.arg(vt.created_at),
					); !db.error_ok(verr) {
						return verr
					}
				}

				if ferr := sync_role_fts_locked(c, rid, omit_notes); !db.error_ok(ferr) {
					return ferr
				}
			}

			r_hash := seed_resume_sha256(ps.resume_text, context.temp_allocator)
			target_titles := "Engineering Director, VP Engineering, Head of Platform"
			target_kws := "distributed systems, platform, cloud, remote, leadership"
			pref_ind := "developer tools, cloud infrastructure, security"
			min_comp := 260
			if ps.slug != "devon" {
				target_titles = "Executive Assistant, Chief of Staff, Operations Lead"
				target_kws = "executive operations, calendar, board prep, remote, travel"
				pref_ind = "design studios, climate, creative technology"
				min_comp = 120
			}
			enc_b, t_ver, et1 := encrypt_col(p.cipher, "", pid, "profile_taste", "learned_boosts", context.temp_allocator)
			if !db.error_ok(et1) { return et1 }
			enc_p, _, et2 := encrypt_col(p.cipher, "", pid, "profile_taste", "learned_penalties", context.temp_allocator)
			if !db.error_ok(et2) { return et2 }
			if _, terr := db.exec(
				c,
				`INSERT OR IGNORE INTO profile_taste(
					profile_id, target_titles, target_keywords, avoid_keywords,
					preferred_industries, avoided_industries, preferred_work_mode,
					min_comp_k, learned_boosts, learned_penalties, resume_hash,
					enc_version, updated_at
				) VALUES(?, ?, ?, '', ?, '', 'Remote', ?, ?, ?, ?, ?, datetime('now'))`,
				db.arg(pid),
				db.arg(target_titles),
				db.arg(target_kws),
				db.arg(pref_ind),
				db.arg(min_comp),
				db.arg(enc_b),
				db.arg(enc_p),
				db.arg(r_hash),
				db.arg(t_ver),
			); !db.error_ok(terr) {
				return terr
			}

			Seed_Source :: struct {
				kind:        string,
				slug_or_url: string,
				label:       string,
			}
			sources := [3]Seed_Source{
				{kind = "ashby", slug_or_url = "northstar-cloud", label = "Northstar Cloud (Ashby)"},
				{kind = "greenhouse", slug_or_url = "vela-systems", label = "Vela Systems (Greenhouse)"},
				{kind = "hn_algolia", slug_or_url = "who is hiring remote", label = "HN Who is Hiring"},
			}
			if ps.slug != "devon" {
				sources = [3]Seed_Source{
					{kind = "ashby", slug_or_url = "linden-studio", label = "Linden Studio (Ashby)"},
					{kind = "lever", slug_or_url = "harbor-design", label = "Harbor Design (Lever)"},
					{kind = "hn_algolia", slug_or_url = "who is hiring remote operations", label = "HN Remote Operations"},
				}
			}
			for src in sources {
				if _, serr := db.exec(
					c,
					`INSERT OR IGNORE INTO job_sources(profile_id, kind, slug_or_url, label, enabled, auto_discovered, last_checked_at, last_error, created_at)
					 VALUES(?, ?, ?, ?, 1, 0, '', '', datetime('now'))`,
					db.arg(pid),
					db.arg(src.kind),
					db.arg(src.slug_or_url),
					db.arg(src.label),
				); !db.error_ok(serr) {
					return serr
				}
			}
		}
		return {}
	})
}
