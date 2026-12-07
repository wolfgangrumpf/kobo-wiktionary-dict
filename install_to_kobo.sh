#!/usr/bin/env bash
# =============================================================================
# install_to_kobo.sh — copy the built dictionaries onto a USB-connected Kobo.
#
# Usage:
#   bash install_to_kobo.sh                    # add both as custom dictionaries
#   bash install_to_kobo.sh --make-default     # English one replaces Kobo's
#                                              # built-in English (backed up first)
#   bash install_to_kobo.sh --restore-default  # put Kobo's original back
#   bash install_to_kobo.sh --english-only     # skip the all-languages dictionary
#
# Why --make-default: the Kobo picks the dictionary from the book's language, so
# English books always open the built-in English dictionary. Taking over its file
# (.kobo/dict/dicthtml.zip) makes ours the one they use. A Kobo firmware or
# dictionary update may put the original back; re-run to fix.
#
# Several Kobos: backups are kept per device (by serial number), so the same
# build can be installed on more than one reader and each can be restored.
#
# Env overrides:
#   KOBO_DICT_WORK=/abs/dir   where build_kobo_dicts.sh put things
#                             (default $HOME/kobo-dict-work)
#   KOBO_MOUNT=/abs/path      Kobo mount point if auto-detect fails
#
# DEBUG MAP:
#   "Kobo not found"       → tap Connect on the Kobo; check `lsblk`;
#                            set KOBO_MOUNT=/path/to/KOBOeReader
#   dictionary not listed  → restart the Kobo; check .kobo/custom-dict/ exists
#   English books still    → switch the device language away and back
#     show Kobo's old one    (Settings → Language and dictionaries)
# =============================================================================
set -Eeuo pipefail
WORK="${KOBO_DICT_WORK:-$HOME/kobo-dict-work}"
MAKE_DEFAULT=0; RESTORE=0; EN_ONLY=0
for a in "$@"; do
  case "$a" in
    --make-default) MAKE_DEFAULT=1 ;;
    --restore-default) RESTORE=1 ;;
    --english-only) EN_ONLY=1 ;;
    -h|--help) sed -n '2,31p' "$0"; exit 0 ;;
    *) echo "unknown option: $a (try --help)"; exit 1 ;;
  esac
done
(( MAKE_DEFAULT && RESTORE )) && { echo "choose --make-default or --restore-default, not both"; exit 1; }

mkdir -p "$WORK/logs" "$WORK/backup"
LOG="$WORK/logs/install-$(date +%Y%m%d-%H%M%S).log"
exec > >(tee -a "$LOG") 2>&1
trap 'echo "!!! FAILED at line $LINENO. Log: $LOG"' ERR

copy_verified() {  # SRC DEST — copy with progress, then byte-compare
  local src="$1" dst="$2"
  if command -v rsync >/dev/null; then rsync --info=progress2 --inplace "$src" "$dst"
  else cp -v "$src" "$dst"; fi
  cmp -s "$src" "$dst" || { echo "  COPY MISMATCH: $dst"; exit 1; }
  echo "  verified"
}

# ---- find the Kobo
KOBO="${KOBO_MOUNT:-}"
if [[ -z "$KOBO" ]]; then
  for c in "/run/media/$USER/KOBOeReader" "/media/$USER/KOBOeReader" "/mnt/KOBOeReader"; do
    [[ -d "$c/.kobo" ]] && { KOBO="$c"; break; }
  done
fi
[[ -n "$KOBO" && -d "$KOBO/.kobo" ]] || {
  echo "Kobo not found. Plug it in, tap Connect, or set KOBO_MOUNT=/path/to/KOBOeReader"; exit 1; }
SERIAL=$(cut -d, -f1 "$KOBO/.kobo/version" 2>/dev/null | tr -dc 'A-Za-z0-9' || true)
SERIAL="${SERIAL:-unknown}"
FW=$(cut -d, -f3 "$KOBO/.kobo/version" 2>/dev/null || true)
echo "Kobo at: $KOBO  (serial ${SERIAL}, firmware ${FW:-?})"

# ---- custom dictionaries
DEST="$KOBO/.kobo/custom-dict"
mkdir -p "$DEST"
FILES=()
(( MAKE_DEFAULT )) || FILES+=("$WORK/out/dicthtml-en.zip")
(( EN_ONLY )) || { [[ -f "$WORK/out/dicthtml-en-en.zip" ]] && FILES+=("$WORK/out/dicthtml-en-en.zip"); } || true
for f in ${FILES[@]+"${FILES[@]}"}; do
  [[ -f "$f" ]] || { echo "missing $f — run build_kobo_dicts.sh first"; exit 1; }
  b="$DEST/$(basename "$f")"
  if [[ -f "$b" && $(stat -c %s "$b") == $(stat -c %s "$f") ]] && cmp -s "$b" "$f"; then
    echo "$(basename "$f") already up to date on the Kobo"; continue
  fi
  FREE_MB=$(df -BM --output=avail "$KOBO" | tail -1 | tr -dc 0-9)
  SIZE_MB=$(( $(stat -c %s "$f")/1024/1024 ))
  (( FREE_MB > SIZE_MB + 50 )) || { echo "not enough space on the Kobo for $(basename "$f") (${SIZE_MB} MB)"; exit 1; }
  echo "copying $(basename "$f") (${SIZE_MB} MB)…"
  copy_verified "$f" "$b"
done

# ---- built-in English dictionary: take over, or restore
BUILTIN="$KOBO/.kobo/dict/dicthtml.zip"
ORIG_BAK="$WORK/backup/kobo-builtin-dicthtml-${SERIAL}.zip"
if (( MAKE_DEFAULT )); then
  OURS="$WORK/out/dicthtml-en.zip"
  [[ -f "$OURS" ]] || { echo "missing $OURS — run build_kobo_dicts.sh first"; exit 1; }
  [[ -d "$KOBO/.kobo/dict" ]] || { echo "no .kobo/dict on this Kobo — download Kobo's English dictionary first (Settings → Language and dictionaries)"; exit 1; }
  if [[ -f "$BUILTIN" && ! -f "$ORIG_BAK" ]]; then
    if cmp -s "$BUILTIN" "$OURS"; then
      echo "built-in slot already holds our dictionary; no original to back up"
    else
      cp "$BUILTIN" "$ORIG_BAK" && echo "  Kobo's original backed up to $ORIG_BAK"
    fi
  fi
  if cmp -s "$BUILTIN" "$OURS" 2>/dev/null; then
    echo "built-in English dictionary is already ours"
  else
    echo "installing ours as the built-in English dictionary…"
    copy_verified "$OURS" "$BUILTIN"
  fi
  # a custom-dict copy would now be a duplicate entry in the picker
  if [[ -f "$DEST/dicthtml-en.zip" ]]; then rm -v "$DEST/dicthtml-en.zip"; fi
fi
if (( RESTORE )); then
  [[ -f "$ORIG_BAK" ]] || { echo "no backup for this Kobo (serial $SERIAL) at $ORIG_BAK — nothing to restore"; exit 1; }
  echo "restoring Kobo's original English dictionary…"
  copy_verified "$ORIG_BAK" "$BUILTIN"
fi

echo "syncing (can take a minute after large copies)…"
sync & p=$!; s=0
while kill -0 "$p" 2>/dev/null; do printf '\r  sync %ds' "$s"; sleep 1; s=$((s+1)); done; echo
echo
echo "DONE. Eject the Kobo safely, then restart it."
echo "Log: $LOG"
