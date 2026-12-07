#!/usr/bin/env bash
# Offline tests: converter on toy data, and the installer against fake Kobos.
# Needs only bash, python3 and coreutils (no network, no dictgen, no Kobo).
#   bash tests/run_tests.sh
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOOLS="$ROOT/kobo_dict_tools.py"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok()   { echo "  PASS  $1"; pass=$((pass+1)); }
bad()  { echo "  FAIL  $1"; fail=$((fail+1)); }
expect() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

echo "== converter"
python3 "$TOOLS" make-toy --outdir "$T/toy" 2>/dev/null
python3 "$TOOLS" wiktionary --input "$T/toy/toy-wiktextract.jsonl.gz" \
  --output "$T/en.df" --output-all "$T/all.df" --workers 2 2>/dev/null
expect "English entries present"           'grep -q "^@ run$" "$T/en.df" && grep -q "^@ serendipity$" "$T/en.df"'
expect "inflections attached as variants"  'grep -q "^& ran$" "$T/en.df"'
expect "form-of entry dropped"             '! grep -q "^@ ran$" "$T/en.df"'
expect "foreign word not in English dict"  '! grep -q "^@ chat$" "$T/en.df"'
expect "foreign word in all-languages"     'grep -q "^@ chat$" "$T/all.df" && grep -q "^: French · noun$" "$T/all.df"'
expect "foreign inflection as variant"     'grep -q "^& était$" "$T/all.df"'
expect "quote in headword dropped"         '! grep -q "B\"H" "$T/all.df"'
expect "quote in variant dropped"          '! grep -q "quo\"tes" "$T/all.df"'
expect "non-ASCII slash prefix dropped"    '! grep -q "^@ в/ч" "$T/all.df"'
expect "ASCII slash word kept"             'grep -q "^@ w/o$" "$T/all.df"'
expect "HTML escaped"                      'grep -q "&amp; &lt;fortunate&gt;" "$T/en.df"'
expect "CJK kept by default"               'grep -q "^@ 猫$" "$T/all.df"'
python3 "$TOOLS" wiktionary --input "$T/toy/toy-wiktextract.jsonl.gz" --output "$T/en2.df" \
  --output-all "$T/all-nocjk.df" --exclude-langs "CJK" --workers 2 2>/dev/null
expect "CJK drops Han headwords (any lang)" '! grep -q "^@ 猫$" "$T/all-nocjk.df"'
expect "CJK keeps Translingual taxa"       'grep -q "^@ Felis catus$" "$T/all-nocjk.df"'
expect "CJK keeps French"                  'grep -q "^@ chat$" "$T/all-nocjk.df"'
python3 "$TOOLS" wiktionary --input "$T/toy/toy-wiktextract.jsonl.gz" --output "$T/en3.df" \
  --output-all "$T/all-nofr.df" --exclude-langs " French " --workers 2 2>/dev/null
expect "language name exclusion"           '! grep -q "^@ chat$" "$T/all-nofr.df" && grep -q "^@ 猫$" "$T/all-nofr.df"'
expect "--exclude-langs leaves English df" 'cmp -s "$T/en.df" "$T/en2.df"'
expect "check passes good file"            'python3 "$TOOLS" check --input "$T/all.df" --expect run,chat,être --min-entries 5 2>/dev/null'
printf '@ B"H\n<html>x\n' > "$T/bad1.df"
printf '@ в/ч\n<html>x\n' > "$T/bad2.df"
expect "check rejects quote"               '! python3 "$TOOLS" check --input "$T/bad1.df" 2>/dev/null'
expect "check rejects slash prefix"        '! python3 "$TOOLS" check --input "$T/bad2.df" 2>/dev/null'
expect "check rejects missing word"        '! python3 "$TOOLS" check --input "$T/en.df" --expect nosuchword 2>/dev/null'

echo "== installer (fake Kobos)"
W="$T/work"; mkdir -p "$W/out"
echo OURS > "$W/out/dicthtml-en.zip"; echo ALL > "$W/out/dicthtml-en-en.zip"
mkkobo() { mkdir -p "$T/$1/.kobo/dict"; echo "ORIG-$1" > "$T/$1/.kobo/dict/dicthtml.zip"
           echo "$2,4.1.15,4.46.0,4.1.15,4.1.15,00000000-0000-0000-0000-000000000390" > "$T/$1/.kobo/version"; }
inst() { KOBO_MOUNT="$T/$1" KOBO_DICT_WORK="$W" bash "$ROOT/install_to_kobo.sh" "${@:2}" >/dev/null 2>&1; }
mkkobo A N4180000001; mkkobo B N4180000002

inst A
expect "plain install adds both"           '[[ -f $T/A/.kobo/custom-dict/dicthtml-en.zip && -f $T/A/.kobo/custom-dict/dicthtml-en-en.zip ]]'
expect "plain install leaves built-in"     '[[ $(cat $T/A/.kobo/dict/dicthtml.zip) == ORIG-A ]]'
inst A --make-default
expect "make-default replaces built-in"    '[[ $(cat $T/A/.kobo/dict/dicthtml.zip) == OURS ]]'
expect "make-default backs up original"    '[[ $(cat $W/backup/kobo-builtin-dicthtml-N4180000001.zip) == ORIG-A ]]'
expect "make-default removes duplicate"    '[[ ! -f $T/A/.kobo/custom-dict/dicthtml-en.zip ]]'
inst A --make-default
expect "re-run keeps original backup"      '[[ $(cat $W/backup/kobo-builtin-dicthtml-N4180000001.zip) == ORIG-A ]]'
inst B --make-default
expect "second Kobo gets its own backup"   '[[ $(cat $W/backup/kobo-builtin-dicthtml-N4180000002.zip) == ORIG-B ]]'
inst A --restore-default
expect "restore puts A's original back"    '[[ $(cat $T/A/.kobo/dict/dicthtml.zip) == ORIG-A ]]'
inst B --restore-default
expect "restore puts B's original back"    '[[ $(cat $T/B/.kobo/dict/dicthtml.zip) == ORIG-B ]]'
mkkobo C N4180000003
expect "restore without backup fails"      '! inst C --restore-default'
expect "missing Kobo fails cleanly"        '! KOBO_MOUNT="$T/nope" KOBO_DICT_WORK="$W" bash "$ROOT/install_to_kobo.sh" >/dev/null 2>&1'
mkkobo D N4180000004; inst D --english-only
expect "--english-only skips all-langs"    '[[ ! -f $T/D/.kobo/custom-dict/dicthtml-en-en.zip ]]'

echo
echo "$pass passed, $fail failed"
(( fail == 0 ))
