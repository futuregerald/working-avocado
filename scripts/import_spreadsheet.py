#!/usr/bin/env python3
import argparse
import csv
import io
import json
import os
import re
import sys
import xml.etree.ElementTree as ET
import zipfile

MAX_XLSX_ENTRIES = 500
MAX_XLSX_UNCOMPRESSED_BYTES = 64 * 1024 * 1024
MAX_SAMPLE_ROWS = 5
MAX_CELL_PREVIEW = 160
MAX_CONVERT_ROWS = 10000

CANONICAL_FIELDS = [
    ("company", "Company"),
    ("title", "Title"),
    ("compensation", "Compensation"),
    ("fit_score", "Fit Score"),
    ("fit", "Fit"),
    ("stage", "Stage"),
    ("work_mode", "Work Mode"),
    ("location", "Location"),
    ("source", "Source"),
    ("apply_url", "Apply URL"),
    ("age", "Age"),
    ("feedback", "Feedback"),
    ("why_fits", "Why It Fits"),
    ("notes", "Notes"),
]

HEADER_SYNONYMS = {
    "company": [
        "company", "organization", "org", "employer", "company name", "firm",
    ],
    "title": [
        "title", "role", "job title", "position", "role title", "opening", "job",
    ],
    "compensation": [
        "compensation", "salary", "comp", "salary range", "pay", "tc", "total comp", "base",
    ],
    "fit_score": [
        "fit score", "score", "match score", "match %", "fit %", "rating",
    ],
    "fit": [
        "fit", "stretch", "role tier", "tier", "fit tier", "priority",
    ],
    "stage": [
        "stage", "status", "application status", "pipeline", "state", "progress",
    ],
    "work_mode": [
        "work mode", "work arrangement", "remote", "arrangement", "modality", "workplace",
    ],
    "location": [
        "location", "city", "region", "geo", "timezone", "hq",
    ],
    "source": [
        "source", "discovery source", "channel", "board", "origin", "found via",
    ],
    "apply_url": [
        "apply url", "link", "job posting url", "url", "posting url", "job link", "apply link", "jd link", "jd url",
    ],
    "age": [
        "age", "date added", "posted", "listing age", "date", "found date", "updated",
    ],
    "feedback": [
        "feedback", "verdict", "decision", "thumb",
    ],
    "why_fits": [
        "why it fits", "key alignment / fit notes", "alignment", "fit notes", "why", "summary", "highlights", "vibe",
    ],
    "notes": [
        "notes", "personal notes", "comments", "next steps", "memo",
    ],
}

XML_DOCTYPE_RE = re.compile(rb"<!\s*(DOCTYPE|ENTITY)\b", re.IGNORECASE)
CELL_REF_RE = re.compile(r"^([A-Za-z]+)")


def fail(msg):
    sys.stderr.write(msg + "\n")
    sys.exit(1)


def col_letters_to_index(letters):
    idx = 0
    for ch in letters.upper():
        idx = idx * 26 + (ord(ch) - ord("A") + 1)
    return idx - 1


def read_zip_member_bounded(zf, member_name, state):
    total_read = state["bytes"]
    chunks = []
    with zf.open(member_name, "r") as fh:
        while True:
            chunk = fh.read(65536)
            if not chunk:
                break
            total_read += len(chunk)
            if total_read > MAX_XLSX_UNCOMPRESSED_BYTES:
                fail("XLSX archive exceeds uncompressed safety limit (64 MiB)")
            chunks.append(chunk)
    state["bytes"] = total_read
    data = b"".join(chunks)
    if XML_DOCTYPE_RE.search(data):
        fail("XLSX contains disallowed XML DOCTYPE/ENTITY declarations")
    return data


def parse_xml_strict(raw):
    if raw.startswith((b"\xff\xfe", b"\xfe\xff", b"\x00\x00\xfe\xff", b"\xff\xfe\x00\x00")):
        fail("XLSX XML uses disallowed UTF-16/UTF-32 encoding")
    if b"\x00" in raw:
        fail("XLSX XML contains disallowed NUL bytes")
    if XML_DOCTYPE_RE.search(raw):
        fail("XLSX contains disallowed XML DOCTYPE/ENTITY declarations")
    parser = ET.XMLParser()
    expat = getattr(parser, "parser", None)
    if expat is not None:
        def _reject(*_args, **_kwargs):
            fail("XLSX contains disallowed XML DOCTYPE/ENTITY declarations")
        expat.StartDoctypeDeclHandler = _reject
        expat.EntityDeclHandler = _reject
        expat.UnparsedEntityDeclHandler = _reject
        expat.ExternalEntityRefHandler = _reject
    try:
        parser.feed(raw)
        return parser.close()
    except SystemExit:
        raise
    except Exception as exc:
        fail("Failed to parse XLSX XML: " + str(exc))


def strip_ns(tag):
    if "}" in tag:
        return tag.split("}", 1)[1]
    return tag


def parse_xlsx_shared_strings(zf, member_map, state):
    key = "xl/sharedstrings.xml"
    if key not in member_map:
        return []
    raw = read_zip_member_bounded(zf, member_map[key], state)
    root = parse_xml_strict(raw)
    strings_out = []
    for elem in root:
        if strip_ns(elem.tag) != "si":
            continue
        parts = []
        for sub in elem.iter():
            if strip_ns(sub.tag) == "t" and sub.text is not None:
                parts.append(sub.text)
        strings_out.append("".join(parts))
    return strings_out


def normalize_xlsx_target(target):
    t = target.replace("\\", "/").lstrip("/")
    if not t.startswith("xl/"):
        t = "xl/" + t
    parts = []
    for seg in t.split("/"):
        if not seg or seg == ".":
            continue
        if seg == "..":
            if parts:
                parts.pop()
            continue
        parts.append(seg)
    return "/".join(parts)


def parse_xlsx_sheets(path, requested_sheet=None):
    try:
        zf = zipfile.ZipFile(path, "r")
    except Exception as exc:
        fail("Failed to open XLSX archive: " + str(exc))

    with zf:
        infos = zf.infolist()
        if len(infos) > MAX_XLSX_ENTRIES:
            fail("XLSX archive exceeds entry count limit (500)")
        member_map = {info.filename.lower(): info.filename for info in infos}
        state = {"bytes": 0}

        if "xl/workbook.xml" not in member_map:
            fail("Invalid XLSX: missing xl/workbook.xml")

        rels = {}
        rels_key = "xl/_rels/workbook.xml.rels"
        if rels_key in member_map:
            rels_xml = read_zip_member_bounded(zf, member_map[rels_key], state)
            rels_root = parse_xml_strict(rels_xml)
            for rel in rels_root:
                if strip_ns(rel.tag) != "Relationship":
                    continue
                rid = rel.attrib.get("Id", "")
                target = rel.attrib.get("Target", "")
                if rid and target:
                    rels[rid] = normalize_xlsx_target(target)

        wb_xml = read_zip_member_bounded(zf, member_map["xl/workbook.xml"], state)
        wb_root = parse_xml_strict(wb_xml)
        sheet_defs = []
        for elem in wb_root.iter():
            if strip_ns(elem.tag) != "sheet":
                continue
            name = elem.attrib.get("name", "").strip()
            rid = ""
            for k, v in elem.attrib.items():
                if strip_ns(k) == "id":
                    rid = v
                    break
            target = rels.get(rid, "")
            if not target:
                idx = len(sheet_defs) + 1
                target = "xl/worksheets/sheet{}.xml".format(idx)
            sheet_defs.append((name or "Sheet{}".format(len(sheet_defs) + 1), target))

        if not sheet_defs:
            fail("Invalid XLSX: no worksheets found")

        sheet_names = [name for name, _ in sheet_defs]
        chosen_name, chosen_target = sheet_defs[0]
        if requested_sheet:
            req_low = requested_sheet.strip().lower()
            matched = None
            for name, target in sheet_defs:
                if name.lower() == req_low:
                    matched = (name, target)
                    break
            if matched is None:
                fail("Requested sheet not found: " + requested_sheet)
            chosen_name, chosen_target = matched

        target_key = chosen_target.lower()
        if target_key not in member_map:
            fail("Worksheet XML missing in XLSX: " + chosen_target)

        shared_strings = parse_xlsx_shared_strings(zf, member_map, state)
        sheet_xml = read_zip_member_bounded(zf, member_map[target_key], state)
        sheet_root = parse_xml_strict(sheet_xml)

        rows = []
        for row_elem in sheet_root.iter():
            if strip_ns(row_elem.tag) != "row":
                continue
            row_vals = []
            next_col = 0
            for cell in row_elem:
                if strip_ns(cell.tag) != "c":
                    continue
                ref = cell.attrib.get("r", "")
                m = CELL_REF_RE.match(ref)
                if m:
                    col_idx = col_letters_to_index(m.group(1))
                else:
                    col_idx = next_col
                if col_idx < 0 or col_idx > 256:
                    continue
                while len(row_vals) <= col_idx:
                    row_vals.append("")
                next_col = col_idx + 1

                cell_type = cell.attrib.get("t", "")
                val = ""
                if cell_type == "inlineStr":
                    parts = []
                    for sub in cell.iter():
                        if strip_ns(sub.tag) == "t" and sub.text is not None:
                            parts.append(sub.text)
                    val = "".join(parts)
                else:
                    v_text = None
                    for sub in cell:
                        if strip_ns(sub.tag) == "v":
                            v_text = sub.text if sub.text is not None else ""
                            break
                    if v_text is not None:
                        if cell_type == "s":
                            try:
                                si = int(v_text.strip())
                                if 0 <= si < len(shared_strings):
                                    val = shared_strings[si]
                            except ValueError:
                                val = ""
                        elif cell_type == "b":
                            val = "TRUE" if v_text.strip() == "1" else "FALSE"
                        else:
                            val = v_text
                row_vals[col_idx] = val.strip()

            while row_vals and row_vals[-1] == "":
                row_vals.pop()
            if any(c != "" for c in row_vals):
                rows.append(row_vals)
            if len(rows) > MAX_CONVERT_ROWS + 32:
                break

        return sheet_names, chosen_name, rows


def read_delimited_rows(path, delimiter):
    try:
        with open(path, "r", encoding="utf-8-sig", newline="") as fh:
            reader = csv.reader(fh, delimiter=delimiter)
            rows = []
            for row in reader:
                cleaned = [c.strip() for c in row]
                if any(c != "" for c in cleaned):
                    rows.append(cleaned)
                if len(rows) > MAX_CONVERT_ROWS + 32:
                    break
            return rows
    except UnicodeDecodeError:
        with open(path, "r", encoding="latin-1", newline="") as fh:
            reader = csv.reader(fh, delimiter=delimiter)
            rows = []
            for row in reader:
                cleaned = [c.strip() for c in row]
                if any(c != "" for c in cleaned):
                    rows.append(cleaned)
                if len(rows) > MAX_CONVERT_ROWS + 32:
                    break
            return rows


def read_json_rows(path):
    try:
        with open(path, "r", encoding="utf-8-sig") as fh:
            data = json.load(fh)
    except Exception as exc:
        fail("Failed to parse JSON file: " + str(exc))

    records = []
    if isinstance(data, list):
        records = [item for item in data if isinstance(item, dict)]
    elif isinstance(data, dict):
        if isinstance(data.get("roles"), list):
            for entry in data["roles"]:
                if isinstance(entry, dict):
                    row = dict(entry)
                    notes = entry.get("notes")
                    if isinstance(notes, list):
                        bodies = [
                            str(n.get("body", "")).strip()
                            for n in notes
                            if isinstance(n, dict) and str(n.get("body", "")).strip()
                        ]
                        row["notes"] = "\n---\n".join(bodies)
                    records.append(row)
        elif isinstance(data.get("items"), list):
            records = [item for item in data["items"] if isinstance(item, dict)]

    if not records:
        return []

    headers = []
    seen = set()
    for rec in records[:200]:
        for k in rec.keys():
            ks = str(k).strip()
            if ks and ks not in seen and not isinstance(rec[k], (dict, list)):
                seen.add(ks)
                headers.append(ks)
    rows = [headers]
    for rec in records[:MAX_CONVERT_ROWS]:
        row = []
        for h in headers:
            v = rec.get(h, "")
            row.append("" if v is None else str(v).strip())
        rows.append(row)
    return rows


def load_tabular_file(path, sheet_name=None):
    ext = os.path.splitext(path)[1].lower()
    if ext == ".xlsx":
        sheets, active_sheet, rows = parse_xlsx_sheets(path, sheet_name)
        return "xlsx", sheets, active_sheet, rows
    if ext == ".tsv":
        return "tsv", [], "", read_delimited_rows(path, "\t")
    if ext == ".csv":
        return "csv", [], "", read_delimited_rows(path, ",")
    if ext == ".json":
        return "json", [], "", read_json_rows(path)
    fail("Unsupported file format: " + ext)


def match_field_for_header(header_text):
    norm = re.sub(r"\s+", " ", header_text.strip().lower())
    if not norm:
        return None
    for field, syns in HEADER_SYNONYMS.items():
        if norm in syns:
            return field
    for field, syns in HEADER_SYNONYMS.items():
        for syn in syns:
            if len(syn) >= 4 and syn in norm:
                return field
    return None


def detect_header_and_map(rows):
    if not rows:
        return 0, [], {}
    best_idx = 0
    best_score = -1
    best_map = {}

    scan_limit = min(len(rows), 10)
    for r_idx in range(scan_limit):
        row = rows[r_idx]
        non_empty = [c for c in row if c.strip()]
        if len(non_empty) < 2:
            continue
        cand_map = {}
        score = 0
        for c_idx, cell in enumerate(row):
            field = match_field_for_header(cell)
            if field and field not in cand_map:
                cand_map[field] = cell.strip()
                score += 3 if field in ("company", "title") else 1
        if score > best_score:
            best_score = score
            best_idx = r_idx
            best_map = cand_map

    raw_headers = rows[best_idx]
    headers = []
    seen = {}
    for idx, h in enumerate(raw_headers):
        label = h.strip() if h.strip() else "Column {}".format(idx + 1)
        count = seen.get(label, 0)
        seen[label] = count + 1
        if count > 0:
            label = "{} ({})".format(label, count + 1)
        headers.append(label)

    final_map = {}
    for c_idx, h in enumerate(headers):
        orig = raw_headers[c_idx].strip() if c_idx < len(raw_headers) else h
        field = match_field_for_header(orig)
        if field and field not in final_map:
            final_map[field] = h

    return best_idx, headers, final_map


def truncate_val(val):
    s = str(val).strip()
    if len(s) > MAX_CELL_PREVIEW:
        return s[:MAX_CELL_PREVIEW - 3] + "..."
    return s


def cmd_inspect(path, sheet_name):
    fmt, sheets, active_sheet, rows = load_tabular_file(path, sheet_name)
    header_idx, headers, suggested_map = detect_header_and_map(rows)
    data_rows = rows[header_idx + 1:] if rows else []

    samples = []
    for row in data_rows[:MAX_SAMPLE_ROWS]:
        obj = {}
        for i, h in enumerate(headers):
            val = row[i] if i < len(row) else ""
            if val != "":
                obj[h] = truncate_val(val)
        samples.append(obj)

    payload = {
        "format": fmt,
        "sheets": sheets,
        "active_sheet": active_sheet,
        "headers": headers,
        "row_count": len(data_rows),
        "sample_rows": samples,
        "suggested_map": suggested_map,
    }
    sys.stdout.write(json.dumps(payload, ensure_ascii=True) + "\n")


def resolve_col_index(spec, headers):
    if spec is None:
        return -1
    if isinstance(spec, int):
        return spec if 0 <= spec < len(headers) else -1
    s = str(spec).strip()
    if not s:
        return -1
    for i, h in enumerate(headers):
        if h == s:
            return i
    s_low = s.lower()
    for i, h in enumerate(headers):
        if h.lower() == s_low:
            return i
    if s.isdigit():
        idx = int(s)
        if 0 <= idx < len(headers):
            return idx
    return -1


def cmd_convert(path, map_json, sheet_name):
    fmt, _, _, rows = load_tabular_file(path, sheet_name)
    _ = fmt
    header_idx, headers, suggested_map = detect_header_and_map(rows)
    data_rows = rows[header_idx + 1:] if rows else []

    user_map = {}
    if map_json and map_json.strip():
        try:
            parsed = json.loads(map_json)
            if not isinstance(parsed, dict):
                fail("column_map must be a JSON object")
            user_map = parsed
        except Exception as exc:
            fail("Invalid column_map JSON: " + str(exc))

    effective_map = dict(suggested_map)
    for k, v in user_map.items():
        if v is None or str(v).strip() == "":
            effective_map.pop(k, None)
        else:
            effective_map[k] = v

    col_indices = {}
    for key, _ in CANONICAL_FIELDS:
        col_indices[key] = resolve_col_index(effective_map.get(key), headers)

    if col_indices["company"] < 0 or col_indices["title"] < 0:
        fail("Column mapping must identify both company and title columns")

    out = io.StringIO()
    writer = csv.writer(out, lineterminator="\n")
    writer.writerow([label for _, label in CANONICAL_FIELDS])

    emitted = 0
    for row in data_rows:
        if emitted >= MAX_CONVERT_ROWS:
            break
        out_row = []
        for key, _ in CANONICAL_FIELDS:
            ci = col_indices[key]
            val = row[ci].strip() if (ci >= 0 and ci < len(row)) else ""
            out_row.append(val)
        if not out_row[0] and not out_row[1]:
            continue
        writer.writerow(out_row)
        emitted += 1

    sys.stdout.write(out.getvalue())


def main():
    parser = argparse.ArgumentParser(description="Working Avocado spreadsheet inspector and converter")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_ins = sub.add_parser("inspect")
    p_ins.add_argument("path")
    p_ins.add_argument("--sheet", default="")

    p_conv = sub.add_parser("convert")
    p_conv.add_argument("path")
    p_conv.add_argument("--map", dest="col_map", default="{}")
    p_conv.add_argument("--sheet", default="")

    args = parser.parse_args()
    if args.cmd == "inspect":
        cmd_inspect(args.path, args.sheet)
    elif args.cmd == "convert":
        cmd_convert(args.path, args.col_map, args.sheet)


if __name__ == "__main__":
    main()
