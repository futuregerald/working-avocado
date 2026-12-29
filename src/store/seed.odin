package wa_store

import "jatelo:db"
import "../model"

seed_demo_profiles :: proc(s: ^Store) -> db.Error {
	if s == nil || s.conn == nil {
		return db.make_error(.Closed, "store is closed")
	}
	seeds := model.demo_seed_profiles()
	return db.tx_with_user(s.conn, &seeds, proc(c: ^db.DB, u: rawptr) -> db.Error {
		list := cast(^[2]model.Demo_Profile_Seed)u
		for ps in list^ {
			_, exists, qerr := db.query_one(i64, c, "SELECT id FROM profiles WHERE slug = ?", db.arg(ps.slug))
			if !db.error_ok(qerr) {
				return qerr
			}
			if exists {
				continue
			}

			pres, perr := db.exec(
				c,
				`INSERT INTO profiles(slug, display_name, first_name, email, monogram, subtitle, quote_idx, created_at, updated_at)
				 VALUES(?, ?, ?, ?, ?, ?, 0, datetime('now'), datetime('now'))`,
				db.arg(ps.slug),
				db.arg(ps.display_name),
				db.arg(ps.first_name),
				db.arg(ps.email),
				db.arg(ps.monogram),
				db.arg(ps.subtitle),
			)
			if !db.error_ok(perr) {
				return perr
			}
			pid := pres.last_insert_rowid

			if _, rerr := db.exec(
				c,
				`INSERT INTO resumes(profile_id, label, mode, file_path, body_text, is_primary, enc_version, updated_at)
				 VALUES(?, ?, ?, ?, ?, 1, 0, datetime('now'))`,
				db.arg(pid),
				db.arg(ps.resume_label),
				db.arg(model.resume_mode_label(ps.resume_mode)),
				db.arg(ps.resume_file),
				db.arg(ps.resume_text),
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
					if _, cerr := db.exec(
						c,
						`INSERT INTO cover_letters(profile_id, role_id, body, saved, enc_version, updated_at)
						 VALUES(?, ?, ?, ?, 0, datetime('now'))`,
						db.arg(pid),
						db.arg(rid),
						db.arg(rs.cover_letter),
						db.arg(rs.letter_saved),
					); !db.error_ok(cerr) {
						return cerr
					}
				}

				for pr, p_idx in rs.prep {
					if _, prerr := db.exec(
						c,
						`INSERT INTO prep_items(profile_id, role_id, kind, prompt, hint, user_notes, done, sort_order)
						 VALUES(?, ?, ?, ?, ?, ?, ?, ?)`,
						db.arg(pid),
						db.arg(rid),
						db.arg(model.prep_kind_label(pr.kind)),
						db.arg(pr.prompt),
						db.arg(pr.hint),
						db.arg(pr.user_notes),
						db.arg(pr.done),
						db.arg(p_idx),
					); !db.error_ok(prerr) {
						return prerr
					}
				}

				for nt in rs.notes {
					if _, nerr := db.exec(
						c,
						`INSERT INTO role_notes(profile_id, role_id, body, ai_learn, enc_version, created_at, updated_at)
						 VALUES(?, ?, ?, 0, 0, ?, datetime('now'))`,
						db.arg(pid),
						db.arg(rid),
						db.arg(nt.body),
						db.arg(nt.created_at),
					); !db.error_ok(nerr) {
						return nerr
					}
				}

				if rs.offer.has_offer {
					o := rs.offer
					if _, oerr := db.exec(
						c,
						`INSERT INTO offer_details(profile_id, role_id, base_salary, annual_bonus, equity, sign_on, deadline, benefits, notes, enc_version, updated_at)
						 VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, 0, datetime('now'))`,
						db.arg(pid),
						db.arg(rid),
						db.arg(o.base_salary),
						db.arg(o.annual_bonus),
						db.arg(o.equity),
						db.arg(o.sign_on),
						db.arg(o.deadline),
						db.arg(o.benefits),
						db.arg(o.notes),
					); !db.error_ok(oerr) {
						return oerr
					}
				}

				for vt in rs.vault {
					if _, verr := db.exec(
						c,
						`INSERT INTO offer_vault_items(profile_id, role_id, kind, title, category, meta, file_path, content, ai_learn, enc_version, created_at)
						 VALUES(?, ?, ?, ?, ?, ?, ?, ?, 0, 0, ?)`,
						db.arg(pid),
						db.arg(rid),
						db.arg(model.vault_kind_label(vt.kind)),
						db.arg(vt.title),
						db.arg(vt.category),
						db.arg(vt.meta),
						db.arg(vt.file_path),
						db.arg(vt.content),
						db.arg(vt.created_at),
					); !db.error_ok(verr) {
						return verr
					}
				}

				if ferr := sync_role_fts_locked(c, rid); !db.error_ok(ferr) {
					return ferr
				}
			}
		}
		return {}
	})
}
