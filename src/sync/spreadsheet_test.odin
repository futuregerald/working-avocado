package wa_sync

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import "../model"
import "../sys"

@(private="file")
free_ss_imports :: proc(entries: []model.CSV_Role_Import) {
	for i in 0 ..< len(entries) {
		model.destroy_csv_role_import(&entries[i])
	}
	delete(entries)
}

@(test)
test_spreadsheet_inspect_and_convert_csv_tsv_xlsx_and_zip_guard :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	base := fmt.tprintf("/tmp/wa-ss-test-%d", time.now()._nsec)
	tsv_path := fmt.tprintf("%s/tracker.tsv", base)
	csv_path := fmt.tprintf("%s/custom.csv", base)
	xlsx_path := fmt.tprintf("%s/workbook.xlsx", base)
	bad_xxe_xlsx := fmt.tprintf("%s/xxe.xlsx", base)
	bad_utf16_xlsx := fmt.tprintf("%s/utf16_xxe.xlsx", base)
	bad_ext := fmt.tprintf("%s/secret.txt", base)
	defer {
		_ = os.remove(tsv_path)
		_ = os.remove(csv_path)
		_ = os.remove(xlsx_path)
		_ = os.remove(bad_xxe_xlsx)
		_ = os.remove(bad_utf16_xlsx)
		_ = os.remove(bad_ext)
		_ = os.remove(base)
	}

	testing.expect(t, sys.ensure_private_dir(base))

	tsv_data := "Employer\tPosition\tPay\tLink\tStatus\nNorthstar Cloud\tDirector of Runtime\t$310k-$350k\thttps://jobs.ashbyhq.com/northstar/1\tApplied\nVela Systems\tVP Platform\t$340k\thttps://jobs.lever.co/vela/2\tUp Next\n"
	testing.expect(t, os.write_entire_file(tsv_path, transmute([]u8)tsv_data) == nil)

	csv_sb: strings.Builder
	strings.builder_init_len_cap(&csv_sb, 0, 8192, context.temp_allocator)
	strings.write_string(&csv_sb, "Firm,Opening,Band,Posting,Memo\n")
	for i in 0 ..< 110 {
		fmt.sbprintf(&csv_sb, "Firm %d,Director %d,$280k-$320k,https://example.com/jobs/%d,Note %d\n", i, i, i, i)
	}
	testing.expect(t, os.write_entire_file(csv_path, transmute([]u8)strings.to_string(csv_sb)) == nil)
	testing.expect(t, os.write_entire_file(bad_ext, transmute([]u8)string("nope")) == nil)

	py_bin, has_py := sys.find_executable_in_path([]string{"python3", "python"}, context.temp_allocator)
	testing.expect(t, has_py && len(py_bin) > 0)
	if !has_py {
		return
	}

	mk_xlsx_py := `import sys, zipfile
out_good, out_xxe, out_utf16 = sys.argv[1], sys.argv[2], sys.argv[3]
with zipfile.ZipFile(out_good, 'w', zipfile.ZIP_DEFLATED) as z:
    z.writestr('xl/workbook.xml', '<?xml version="1.0"?><workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="Summary" sheetId="1" r:id="rId1"/><sheet name="Pipeline" sheetId="2" r:id="rId2"/></sheets></workbook>')
    z.writestr('xl/_rels/workbook.xml.rels', '<?xml version="1.0"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Target="/xl/worksheets/sheet2.xml"/></Relationships>')
    z.writestr('xl/sharedStrings.xml', '<?xml version="1.0"?><sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><si><r><t>Org</t></r><r><t> Name</t></r></si><si><t>Job Title</t></si><si><t>Comp</t></si><si><t>URL</t></si><si><t>Briar Compute</t></si><si><t>Staff Eng Manager</t></si><si><t>$290k</t></si><si><t>https://boards.greenhouse.io/briar/jobs/77</t></si></sst>')
    z.writestr('xl/worksheets/sheet1.xml', '<?xml version="1.0"?><worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData><row r="1"><c r="A1" t="inlineStr"><is><t>Summary Only</t></is></c></row></sheetData></worksheet>')
    z.writestr('xl/worksheets/sheet2.xml', '<?xml version="1.0"?><worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData><row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c><c r="D1" t="s"><v>2</v></c><c r="E1" t="s"><v>3</v></c></row><row r="2"><c r="A2" t="s"><v>4</v></c><c r="B2" t="s"><v>5</v></c><c r="D2" t="s"><v>6</v></c><c r="E2" t="s"><v>7</v></c></row></sheetData></worksheet>')
with zipfile.ZipFile(out_xxe, 'w', zipfile.ZIP_DEFLATED) as z:
    z.writestr('xl/workbook.xml', '<!DOCTYPE foo [<!ENTITY lol "lol">]><workbook/>')
with zipfile.ZipFile(out_utf16, 'w', zipfile.ZIP_DEFLATED) as z:
    z.writestr('xl/workbook.xml', '<!DOCTYPE foo [<!ENTITY lol "lol">]><workbook/>'.encode('utf-16-le'))
`
	_, rc, ok_gen, gen_err := sys.run_subprocess_bounded([]string{py_bin, "-I", "-B", "-c", mk_xlsx_py, xlsx_path, bad_xxe_xlsx, bad_utf16_xlsx}, 15_000, 65536, nil, context.temp_allocator)
	testing.expectf(t, ok_gen && rc == 0, "failed generating xlsx fixture: %s", gen_err)

	summary_csv, serr_csv, sok_csv := inspect_spreadsheet_file(csv_path, "", context.allocator)
	defer if len(summary_csv) > 0 { delete(summary_csv) }
	defer if len(serr_csv) > 0 { delete(serr_csv) }
	testing.expectf(t, sok_csv, "inspect csv failed: %s", serr_csv)
	testing.expect(t, len(summary_csv) <= 4096)
	testing.expect(t, strings.contains(summary_csv, `"row_count": 110`) || strings.contains(summary_csv, `"row_count":110`))

	entries_tsv, skip_tsv, err_tsv, ok_tsv := convert_spreadsheet_to_roles(tsv_path, "{}", "", context.allocator)
	defer free_ss_imports(entries_tsv)
	defer if len(err_tsv) > 0 { delete(err_tsv) }
	testing.expectf(t, ok_tsv, "convert tsv failed: %s", err_tsv)
	testing.expect_value(t, skip_tsv, 0)
	testing.expect_value(t, len(entries_tsv), 2)
	testing.expect_value(t, entries_tsv[0].role.company, "Northstar Cloud")
	testing.expect_value(t, entries_tsv[0].role.stage, model.Stage.Applied)

	summary_xl, serr_xl, sok_xl := inspect_spreadsheet_file(xlsx_path, "Pipeline", context.allocator)
	defer if len(summary_xl) > 0 { delete(summary_xl) }
	defer if len(serr_xl) > 0 { delete(serr_xl) }
	testing.expectf(t, sok_xl, "inspect xlsx failed: %s", serr_xl)
	testing.expect(t, strings.contains(summary_xl, "Pipeline"))
	testing.expect(t, strings.contains(summary_xl, "Org Name"))

	entries_xl, skip_xl, err_xl, ok_xl := convert_spreadsheet_to_roles(xlsx_path, `{"company":"Org Name","title":"Job Title","compensation":"Comp","apply_url":"URL"}`, "Pipeline", context.allocator)
	defer free_ss_imports(entries_xl)
	defer if len(err_xl) > 0 { delete(err_xl) }
	testing.expectf(t, ok_xl, "convert xlsx failed: %s", err_xl)
	testing.expect_value(t, skip_xl, 0)
	testing.expect_value(t, len(entries_xl), 1)
	testing.expect_value(t, entries_xl[0].role.company, "Briar Compute")
	testing.expect_value(t, entries_xl[0].role.title, "Staff Eng Manager")
	testing.expect_value(t, entries_xl[0].role.pay_max_k, 290)

	_, xxe_err, xxe_ok := inspect_spreadsheet_file(bad_xxe_xlsx, "", context.allocator)
	defer if len(xxe_err) > 0 { delete(xxe_err) }
	testing.expect(t, !xxe_ok)

	_, utf16_err, utf16_ok := inspect_spreadsheet_file(bad_utf16_xlsx, "", context.allocator)
	defer if len(utf16_err) > 0 { delete(utf16_err) }
	testing.expect(t, !utf16_ok)

	_, dotdir_err, dotdir_ok := inspect_spreadsheet_file("~/.docker/config.json", "", context.allocator)
	defer if len(dotdir_err) > 0 { delete(dotdir_err) }
	testing.expect(t, !dotdir_ok)

	_, dotseg_err, dotseg_ok := inspect_spreadsheet_file(fmt.tprintf("%s/./custom.csv", base), "", context.allocator)
	defer if len(dotseg_err) > 0 { delete(dotseg_err) }
	testing.expect(t, !dotseg_ok)

	_, dblslash_err, dblslash_ok := inspect_spreadsheet_file(fmt.tprintf("%s//custom.csv", base), "", context.allocator)
	defer if len(dblslash_err) > 0 { delete(dblslash_err) }
	testing.expect(t, !dblslash_ok)

	_, ext_err, ext_ok := inspect_spreadsheet_file(bad_ext, "", context.allocator)
	defer if len(ext_err) > 0 { delete(ext_err) }
	testing.expect(t, !ext_ok)

	_, trav_err, trav_ok := inspect_spreadsheet_file("/tmp/../etc/passwd.csv", "", context.allocator)
	defer if len(trav_err) > 0 { delete(trav_err) }
	testing.expect(t, !trav_ok)
}
