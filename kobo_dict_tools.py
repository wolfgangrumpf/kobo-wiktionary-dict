#!/usr/bin/env python3
"""
kobo_dict_tools.py - convert dictionary sources into dictgen "dictfile" (.df)
format, which pgaskin's dictgen then packs into Kobo dicthtml zips.

Subcommands
  wiktionary   kaikki.org raw Wiktextract JSONL(.gz) -> .df  (multiprocess);
               --output-all also writes an every-language dictfile
  check        sanity-check a .df: entry count, expected words present
  make-toy     write tiny toy inputs for self-tests

Stdlib only. Every subcommand prints a progress line to stderr at least once
per second for long jobs, and supports --debug for extra diagnostics.

DEBUG TIPS (where to look when something breaks)
  * Zero entries from wiktionary  -> the lang_code pre-filter (EN_RE) no
    longer matches the dump format; run with --debug --limit 2000 and look
    at the "sample raw line" printout.
  * dictgen errors on a .df       -> run `check` on that .df; it reports the
    first malformed line number.
"""
import argparse
import gzip
import html
import io
import json
import multiprocessing as mp
import os
import re
import sys
import time

# ---------------------------------------------------------------- helpers

def log(msg):
    print(f"[kdt {time.strftime('%H:%M:%S')}] {msg}", file=sys.stderr, flush=True)


class Progress:
    """Prints a one-line progress report to stderr at most once per second."""

    def __init__(self, label, total=None):
        self.label, self.total = label, total
        self.start = self.last = time.time()

    def update(self, done, extra="", force=False):
        now = time.time()
        if not force and now - self.last < 1.0:
            return
        self.last = now
        el = now - self.start
        if self.total:
            pct = 100.0 * done / self.total
            eta = (el / done * (self.total - done)) if done else 0
            msg = f"\r{self.label}: {pct:5.1f}%  elapsed {el:6.0f}s  ETA {eta:6.0f}s  {extra}   "
        else:
            msg = f"\r{self.label}: {done:,}  elapsed {el:6.0f}s  {extra}   "
        sys.stderr.write(msg)
        sys.stderr.flush()

    def finish(self, done, extra=""):
        self.update(done, extra, force=True)
        sys.stderr.write("\n")


def one_line(s):
    """dictfile headers/bodies must not contain newlines."""
    return re.sub(r"[\r\n]+", " ", s).strip()


# dictgen rejects these in headwords/variants ('"' only there); the tag-like
# substrings are also illegal in info lines and definitions.
DICTGEN_BAD_TAGS = ("<w", "</w", "<html", "</html", "<var", "</var", "<a name=")


def dictgen_legal_word(w):
    # dictgen also names its index files after a word's first two letters; a
    # non-ASCII word with "/" there (Russian "в/ч") yields an illegal prefix.
    # ASCII ones like "w/o" are normalized by dictgen and pack fine.
    if "/" in w[:2] and not w[:2].isascii():
        return False
    return bool(w.strip()) and '"' not in w and not any(b in w for b in DICTGEN_BAD_TAGS)


def df_entry(head, body_html, info=None, variants=()):
    """Render one dictfile entry. Body is raw HTML on a single line.
    Returns "" if the headword is something dictgen would refuse."""
    head = one_line(head)
    if not dictgen_legal_word(head):
        return ""
    out = [f"@ {head}"]
    if info:
        info = one_line(info)
        if not any(b in info for b in DICTGEN_BAD_TAGS):
            out.append(f": {info}")
    seen = {head.lower()}
    for v in variants:
        v = one_line(v)
        if dictgen_legal_word(v) and v.lower() not in seen:
            seen.add(v.lower())
            out.append(f"& {v}")
    out.append("<html>" + one_line(body_html))
    return "\n".join(out) + "\n"


def src_tag(label):
    return f'<p><small><i>{html.escape(label, quote=False)}</i></small></p>'

# ---------------------------------------------------------------- wiktionary

EN_RE = re.compile(r'"lang_code"\s*:\s*"en"')
FORM_TAGS = {"plural", "past", "present", "participle", "comparative",
             "superlative", "third-person", "gerund", "singular"}
SKIP_FORM_TAGS = {"table-tags", "inflection-template", "romanization",
                  "class", "obsolete", "archaic", "dialectal"}
SHOW_SENSE_TAGS = {"obsolete", "archaic", "slang", "informal", "rare",
                   "dated", "colloquial", "vulgar", "figuratively",
                   "dialectal", "British", "US", "transitive", "intransitive"}


_CJK_RANGES = ((0x2E80, 0x9FFF), (0xA960, 0xA97F), (0xAC00, 0xD7AF), (0xF900, 0xFAFF),
               (0xFF00, 0xFFEF), (0x20000, 0x3134F))


def is_cjk_word(w):
    """True if the headword starts with a Han, kana or Hangul character."""
    c = ord(w[0]) if w else 0
    return any(lo <= c <= hi for lo, hi in _CJK_RANGES)


def render_wiktionary(obj, keep_form_of=False, all_langs=False, exclude=frozenset()):
    """Return (df_text, status) for one Wiktextract object.
    all_langs=True keeps every language and labels entries "French · noun"."""
    word = obj.get("word")
    senses = obj.get("senses") or []
    if not word or not senses or (not all_langs and obj.get("lang_code") != "en"):
        return "", "skip-nonword"
    if all_langs and obj.get("lang") in exclude:
        return "", "skip-excluded-lang"
    if all_langs and "CJK" in exclude and is_cjk_word(word):
        return "", "skip-excluded-cjk-script"
    if not keep_form_of and all(("form_of" in s or "alt_of" in s) for s in senses):
        return "", "skip-formof"

    items = []
    for s in senses:
        gl = s.get("glosses") or s.get("raw_glosses")
        if not gl:
            continue
        g = html.escape(gl[-1])
        tags = [t for t in (s.get("tags") or []) if t in SHOW_SENSE_TAGS]
        if tags:
            g = f"<i>({html.escape(', '.join(tags))})</i> " + g
        exs = [e.get("text") for e in (s.get("examples") or []) if e.get("text")][:2]
        for e in exs:
            g += f'<br/><small>&#8220;{html.escape(e)}&#8221;</small>'
        items.append(f"<li>{g}</li>")
    if not items:
        return "", "skip-nogloss"

    ipa = next((x["ipa"] for x in (obj.get("sounds") or []) if x.get("ipa")), None)
    parts = []
    if ipa:
        parts.append(f"<p>{html.escape(ipa)}</p>")
    parts.append("<ol>" + "".join(items) + "</ol>")
    ety = obj.get("etymology_text")
    if ety:
        ety = ety if len(ety) < 600 else ety[:600] + "&#8230;"
        parts.append(f"<p><small><b>Etymology:</b> {html.escape(ety)}</small></p>")
    parts.append(src_tag("Wiktionary (CC BY-SA)"))

    variants = []
    for f in obj.get("forms") or []:
        form, tags = f.get("form", ""), set(f.get("tags") or [])
        if (form and form != word and form != "-" and " " not in form
                and tags & FORM_TAGS and not tags & SKIP_FORM_TAGS):
            variants.append(form)
    info = obj.get("pos")
    if all_langs:
        info = " \u00b7 ".join(x for x in (obj.get("lang"), info) if x)
    txt = df_entry(word, "".join(parts), info, variants[:30])
    return txt, ("ok" if txt else "skip-illegal-headword")


def _wk_worker(args):
    lines, keep_form_of, want_all, exclude = args
    out, out_all, stats = [], [], {}
    for ln in lines:
        try:
            obj = json.loads(ln)
        except json.JSONDecodeError:
            stats["bad-json"] = stats.get("bad-json", 0) + 1
            continue
        if obj.get("lang_code") == "en":
            txt, st = render_wiktionary(obj, keep_form_of)
            stats["en:" + st] = stats.get("en:" + st, 0) + 1
            if txt:
                out.append(txt)
        if want_all:
            txt, st = render_wiktionary(obj, keep_form_of, all_langs=True, exclude=exclude)
            stats["all:" + st] = stats.get("all:" + st, 0) + 1
            if txt:
                out_all.append(txt)
    return "".join(out), "".join(out_all), stats


def _wk_chunks(path, chunk_lines, keep_form_of, limit, prog, debug, want_all=False,
               exclude=frozenset()):
    raw = open(path, "rb")
    total = os.path.getsize(path)
    stream = gzip.GzipFile(fileobj=raw) if path.endswith(".gz") else raw
    text = io.TextIOWrapper(stream, encoding="utf-8", errors="replace")
    buf, n, kept = [], 0, 0
    prog.total = total
    for line in text:
        n += 1
        if debug and n == 1:
            log(f"sample raw line: {line[:300]}")
        if want_all or ('"en"' in line and EN_RE.search(line)):
            buf.append(line)
            kept += 1
            if len(buf) >= chunk_lines:
                yield (buf, keep_form_of, want_all, exclude)
                buf = []
        if n % 20000 == 0:
            prog.update(raw.tell(), f"lines {n:,}  kept {kept:,}")
        if limit and n >= limit:
            break
    if buf:
        yield (buf, keep_form_of, want_all, exclude)
    prog.finish(raw.tell() if not limit else total, f"lines {n:,}  kept {kept:,}")
    if kept == 0:
        log("WARNING: no English lines matched the pre-filter. Check EN_RE "
            "against the sample raw line (--debug).")


def cmd_wiktionary(a):
    workers = a.workers or max(1, (os.cpu_count() or 2) - 1)
    want_all = bool(a.output_all)
    exclude = frozenset(x.strip() for x in a.exclude_langs.split(",") if x.strip())
    log(f"wiktionary: {a.input} -> {a.output}"
        + (f" + all languages -> {a.output_all}" if want_all else "")
        + f"  workers={workers} keep_form_of={a.keep_form_of} limit={a.limit}"
        + (f"  excluding={sorted(exclude)}" if exclude else ""))
    prog = Progress("  wiktionary read")
    totals = {}
    out_all = open(a.output_all, "w", encoding="utf-8") if want_all else None
    try:
        with open(a.output, "w", encoding="utf-8") as out, mp.Pool(workers) as pool:
            for txt, txt_all, stats in pool.imap(_wk_worker, _wk_chunks(
                    a.input, 2000, a.keep_form_of, a.limit, prog, a.debug, want_all, exclude)):
                out.write(txt)
                if out_all:
                    out_all.write(txt_all)
                for k, v in stats.items():
                    totals[k] = totals.get(k, 0) + v
    finally:
        if out_all:
            out_all.close()
    log(f"wiktionary stats: {dict(sorted(totals.items()))}")
    en, al = totals.get("en:ok", 0), totals.get("all:ok", 0)
    log(f"wiktionary entries written: english {en:,}" + (f"  all-languages {al:,}" if want_all else ""))
    return 0 if en and (al or not want_all) else 2


# ---------------------------------------------------------------- check

def cmd_check(a):
    heads, problems = set(), 0
    entries = 0
    state = "start"
    with open(a.input, encoding="utf-8") as f:
        for n, line in enumerate(f, 1):
            if line.startswith(("@ ", "& ")) and not dictgen_legal_word(line[2:].strip()):
                problems += 1
                if problems <= 5:
                    log(f"  check: word dictgen will refuse at line {n}: {line.strip()!r}")
            if line.startswith("@ "):
                entries += 1
                heads.add(line[2:].strip().lower())
                state = "head"
            elif line.startswith((": ", "& ")) or line.strip() == "::":
                if state not in ("head",):
                    problems += 1
                    if problems <= 5:
                        log(f"  check: header line outside entry at {n}")
            elif line.startswith("<html>"):
                state = "body"
            elif line.strip():
                if state == "start":
                    problems += 1
                    if problems <= 5:
                        log(f"  check: text before first entry at line {n}")
    missing = [w for w in (a.expect or "").split(",") if w and w.lower() not in heads]
    log(f"check {a.input}: entries={entries:,} unique={len(heads):,} "
        f"problems={problems} missing_expected={missing}")
    ok = entries >= a.min_entries and not missing and problems == 0
    log("check: PASS" if ok else "check: FAIL")
    return 0 if ok else 3

# ---------------------------------------------------------------- toy data

def cmd_make_toy(a):
    os.makedirs(a.outdir, exist_ok=True)
    wk = [
        {"word": "run", "pos": "verb", "lang_code": "en",
         "sounds": [{"ipa": "/ɹʌn/"}],
         "forms": [{"form": "runs", "tags": ["present", "singular", "third-person"]},
                   {"form": "ran", "tags": ["past"]},
                   {"form": "running", "tags": ["participle", "present"]}],
         "etymology_text": "From Old English rinnan.",
         "senses": [{"glosses": ["To move swiftly on foot."],
                     "examples": [{"text": "I run every morning."}]},
                    {"glosses": ["To flee."], "tags": ["informal"]}]},
        {"word": "ran", "pos": "verb", "lang_code": "en",
         "senses": [{"glosses": ["simple past of run"], "form_of": [{"word": "run"}]}]},
        {"word": 'B"H', "pos": "phrase", "lang_code": "en",
         "senses": [{"glosses": ["illegal headword for dictgen"]}]},
        {"word": "quote", "pos": "noun", "lang_code": "en",
         "forms": [{"form": 'quo"tes', "tags": ["plural"]}, {"form": "quotes", "tags": ["plural"]}],
         "senses": [{"glosses": ["A quotation."]}]},
        {"word": "в/ч", "pos": "noun", "lang_code": "ru", "lang": "Russian",
         "senses": [{"glosses": ["military unit (abbreviation)"]}]},
        {"word": "w/o", "pos": "prep", "lang_code": "en", "lang": "English",
         "senses": [{"glosses": ["without"]}]},
        {"word": "猫", "pos": "character", "lang_code": "zh", "lang": "Chinese",
         "senses": [{"glosses": ["cat"]}]},
        {"word": "猫", "pos": "character", "lang_code": "mul", "lang": "Translingual",
         "senses": [{"glosses": ["Han character, radical 犬"]}]},
        {"word": "Felis catus", "pos": "name", "lang_code": "mul", "lang": "Translingual",
         "senses": [{"glosses": ["Taxonomic name of the domestic cat."]}]},
        {"word": "chat", "pos": "noun", "lang_code": "fr", "lang": "French",
         "senses": [{"glosses": ["cat"]}]},
        {"word": "être", "pos": "verb", "lang_code": "fr", "lang": "French",
         "forms": [{"form": "était", "tags": ["imperfect", "third-person", "singular"]}],
         "senses": [{"glosses": ["to be"]}]},
        {"word": "était", "pos": "verb", "lang_code": "fr", "lang": "French",
         "senses": [{"glosses": ["third-person singular imperfect indicative of être"],
                     "form_of": [{"word": "être"}]}]},
        {"word": "serendipity", "pos": "noun", "lang_code": "en",
         "senses": [{"glosses": ["A happy accident & <fortunate> find."]}]},
    ]
    with gzip.open(os.path.join(a.outdir, "toy-wiktextract.jsonl.gz"), "wt",
                   encoding="utf-8") as f:
        for o in wk:
            f.write(json.dumps(o, ensure_ascii=False) + "\n")
        f.write("{not json\n")
    log(f"toy data written to {a.outdir}")
    return 0

# ---------------------------------------------------------------- main

def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__,
                                formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--debug", action="store_true")
    sp = p.add_subparsers(dest="cmd", required=True)

    w = sp.add_parser("wiktionary")
    w.add_argument("--input", required=True)
    w.add_argument("--output", required=True, help="English-only dictfile")
    w.add_argument("--output-all", default="", help="optional all-languages dictfile")
    w.add_argument("--exclude-langs", default="",
                   help='comma-separated Wiktionary language names to leave out of the '
                        'all-languages dictfile, e.g. "Latin,Esperanto"; the special name CJK '
                        'drops every headword written in Han, kana or Hangul, whatever its language')
    w.add_argument("--workers", type=int, default=0)
    w.add_argument("--keep-form-of", action="store_true",
                   help="keep pure inflection entries (bigger dictionary)")
    w.add_argument("--limit", type=int, default=0, help="stop after N raw lines (testing)")

    c = sp.add_parser("check")
    c.add_argument("--input", required=True)
    c.add_argument("--expect", default="")
    c.add_argument("--min-entries", type=int, default=1)

    t = sp.add_parser("make-toy")
    t.add_argument("--outdir", required=True)

    a = p.parse_args(argv)
    # allow --debug either before or after the subcommand
    a.debug = a.debug or "--debug" in (argv or sys.argv)
    fn = {"wiktionary": cmd_wiktionary, "check": cmd_check,
          "make-toy": cmd_make_toy}[a.cmd]
    return fn(a)


if __name__ == "__main__":
    sys.exit(main())
