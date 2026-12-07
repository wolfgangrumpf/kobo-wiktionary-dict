#!/usr/bin/env bash
# =============================================================================
# build_kobo_dicts.sh — build a Wiktionary-based Kobo custom dictionary
#   Source: kaikki.org Wiktextract dump of English Wiktionary (~2.9 GB)
#   Output: dicthtml-en.zip     English only   (Kobo: "English (Custom)")
#           dicthtml-en-en.zip  all languages  (Kobo: a second English entry)
#   Set EN_ONLY=1 to skip the all-languages dictionary.
#   By default, headwords written in Chinese, Japanese or Korean characters are
#   left out of it (they make ~220k of its ~260k internal files, which slows
#   lookups). EXCLUDE_LANGS="" keeps everything; language names can be added
#   too: EXCLUDE_LANGS="CJK,Latin".
#
# Usage:
#   bash build_kobo_dicts.sh
#
# Env overrides:
#   KOBO_DICT_WORK=/abs/dir   work dir (default $HOME/kobo-dict-work)
#   WORKERS=N                 parallel parse workers (default: all cores - 1)
#   KEEP_FORM_OF=1            keep pure-inflection entries ("ran" → "past of run");
#                             bigger dict, normally unneeded because inflections
#                             are already attached to their base word as variants
#   SKIP_SELFTEST=1           skip the toy-data self-test
#   OFFLINE=1                 no network: reuse already-downloaded dictgen and
#                             Wiktionary dump (fails clearly if they're missing)
#
# Log: $KOBO_DICT_WORK/logs/  (start there if anything fails)
#
# DEBUG MAP — where to look when a stage fails:
#   [1 preflight]  missing tool → apt install curl unzip python3
#   [2 selftest]   toy conversion or dictgen failed → files in $WORK/selftest
#   [3 download]   network/URL change → just re-run; download resumes
#   [4 convert]    low entry count → re-run converter with --debug --limit 50000
#   [5 dictgen]    "invalid dictfile" → run the 'check' subcommand on the .df
#   [6 verify]     zip lacks 'words' index → dictgen output is broken
# =============================================================================
set -Eeuo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOLS="$KIT_DIR/kobo_dict_tools.py"
WORK="${KOBO_DICT_WORK:-$HOME/kobo-dict-work}"
WORKERS="${WORKERS:-$(( $(nproc) > 1 ? $(nproc) - 1 : 1 ))}"
DICTGEN_URL="https://github.com/pgaskin/dictutil/releases/download/v0.3.2/dictgen-linux-64bit"
WIKT_URL="https://kaikki.org/dictionary/raw-wiktextract-data.jsonl.gz"

mkdir -p "$WORK"/{bin,src,df,out,logs,selftest}
LOG="$WORK/logs/build-$(date +%Y%m%d-%H%M%S).log"
exec > >(tee -a "$LOG") 2>&1
trap 'echo; echo "!!! FAILED at line $LINENO (stage: ${STAGE:-?}). Log: $LOG"; exit 1' ERR

STAGE=""
stage() { STAGE="$1"; echo; echo "================ [$1] $(date '+%H:%M:%S') ================"; }

# run a long silent command with a live elapsed-time spinner
spin() {
  local label="$1"; shift
  "$@" & local pid=$! s=0 c='|/-\'
  while kill -0 "$pid" 2>/dev/null; do
    printf '\r  %s %s  %ds ' "$label" "${c:s%4:1}" "$s"; sleep 1; s=$((s+1))
  done
  local rc=0; wait "$pid" || rc=$?
  printf '\r  %s done in %ds (rc=%d)\n' "$label" "$s" "$rc"
  return $rc
}

fetch() {  # fetch URL DEST  (resumable, progress bar, skips if already complete)
  if [[ "${OFFLINE:-0}" == 1 ]]; then
    [[ -s "$2" ]] || { echo "  OFFLINE=1 but $2 is missing"; return 1; }
    echo "  OFFLINE: using existing $(basename "$2") ($(( $(stat -c %s "$2")/1024/1024 )) MB)"; return 0
  fi
  if [[ -s "$2" ]]; then
    local remote local_sz
    remote=$(curl -sIL "$1" | tr -d '\r' | awk 'tolower($1)=="content-length:"{n=$2} END{print n+0}')
    local_sz=$(stat -c %s "$2")
    if [[ "$remote" -gt 0 && "$remote" -eq "$local_sz" ]]; then
      echo "  already downloaded ($((local_sz/1024/1024)) MB): $(basename "$2")"; return 0
    fi
    echo "  partial file ($((local_sz/1024/1024)) of $((remote/1024/1024)) MB) — resuming"
  fi
  echo "  downloading $1"
  curl -L --fail --retry 5 --retry-delay 5 -C - --progress-bar -o "$2" "$1" || {
    rc=$?; [[ $rc -eq 33 ]] && { echo "  (server refused resume; restarting)"; rm -f "$2";
      curl -L --fail --retry 5 --progress-bar -o "$2" "$1"; } || return $rc; }
}

echo "Kobo Wiktionary build — log: $LOG"
echo "kit=$KIT_DIR work=$WORK workers=$WORKERS keep_form_of=${KEEP_FORM_OF:-0} exclude_langs='${EXCLUDE_LANGS-CJK}'"

# ----------------------------------------------------------------------------
stage "1 preflight"
for t in python3 curl unzip; do
  command -v "$t" >/dev/null || { echo "missing tool: $t"; exit 1; }
done
python3 - <<'EOF'
import sys; assert sys.version_info >= (3, 8), "need python >= 3.8"
print("  python", sys.version.split()[0], "OK")
EOF
FREE_GB=$(df -BG --output=avail "$WORK" | tail -1 | tr -dc 0-9)
echo "  free space in $WORK: ${FREE_GB} GB"
(( FREE_GB >= 10 )) || { echo "need >= 10 GB free"; exit 1; }

if [[ ! -x "$WORK/bin/dictgen" ]]; then
  fetch "$DICTGEN_URL" "$WORK/bin/dictgen"; chmod +x "$WORK/bin/dictgen"
fi
"$WORK/bin/dictgen" --help >/dev/null 2>&1 || { echo "dictgen won't run"; exit 1; }
echo "  dictgen OK"

# ----------------------------------------------------------------------------
stage "2 selftest (toy data)"
if [[ "${SKIP_SELFTEST:-0}" != 1 ]]; then
  ST="$WORK/selftest"
  python3 "$TOOLS" make-toy --outdir "$ST"
  python3 "$TOOLS" wiktionary --input "$ST/toy-wiktextract.jsonl.gz" --output "$ST/wk.df" --workers 2
  python3 "$TOOLS" check --input "$ST/wk.df" --expect run,serendipity --min-entries 2
  "$WORK/bin/dictgen" -o "$ST/dicthtml-toy.zip" "$ST/wk.df"
  unzip -l "$ST/dicthtml-toy.zip" | grep -qw words || { echo "toy zip has no 'words' index"; exit 1; }
  echo "  selftest PASS"
else
  echo "  skipped"
fi

# ----------------------------------------------------------------------------
stage "3 download Wiktionary"
fetch "$WIKT_URL" "$WORK/src/raw-wiktextract-data.jsonl.gz"
WSZ=$(stat -c %s "$WORK/src/raw-wiktextract-data.jsonl.gz")
echo "  wiktionary dump: $((WSZ/1024/1024)) MB"
(( WSZ > 1500000000 )) || { echo "wiktionary dump suspiciously small"; exit 1; }

# ----------------------------------------------------------------------------
stage "4 convert"
FORMOF=(); [[ "${KEEP_FORM_OF:-0}" == 1 ]] && FORMOF=(--keep-form-of)
ALL=(); [[ "${EN_ONLY:-0}" != 1 ]] && ALL=(--output-all "$WORK/df/wiktionary-all.df" --exclude-langs "${EXCLUDE_LANGS-CJK}")
python3 "$TOOLS" wiktionary --input "$WORK/src/raw-wiktextract-data.jsonl.gz" \
        --output "$WORK/df/wiktionary.df" "${ALL[@]}" --workers "$WORKERS" "${FORMOF[@]}"
python3 "$TOOLS" check --input "$WORK/df/wiktionary.df" \
        --expect run,serendipity,cromulent,zebra --min-entries 300000
if (( ${#ALL[@]} )); then
  python3 "$TOOLS" check --input "$WORK/df/wiktionary-all.df" \
        --expect run,chat,être,haus,gato,canis --min-entries 1000000
fi

# ----------------------------------------------------------------------------
stage "5 dictgen"
spin "packing dicthtml-en.zip (English)" "$WORK/bin/dictgen" -o "$WORK/out/dicthtml-en.zip" "$WORK/df/wiktionary.df"
if (( ${#ALL[@]} )); then
  spin "packing dicthtml-en-en.zip (all languages)" "$WORK/bin/dictgen" -o "$WORK/out/dicthtml-en-en.zip" "$WORK/df/wiktionary-all.df"
fi

# ----------------------------------------------------------------------------
stage "6 verify"
for Z in "$WORK"/out/dicthtml-*.zip; do
  unzip -l "$Z" | grep -qw words || { echo "BROKEN (no words index): $Z"; exit 1; }
  printf '  OK  %-22s %5s MB  %s files\n' "$(basename "$Z")" \
    "$(( $(stat -c %s "$Z")/1024/1024 ))" "$(unzip -l "$Z" | tail -1 | awk '{print $2}')"
done

echo
echo "DONE. Dictionaries in $WORK/out/"
echo "Next: plug in the Kobo, tap Connect, then run:  bash \"$KIT_DIR/install_to_kobo.sh\""
echo "Log: $LOG"
