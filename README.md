# kobo-wiktionary-dict

A better dictionary for Kobo e-readers, built from Wiktionary.

The Kobo's built-in English dictionary is fine until you hit a word it doesn't know, and it doesn't know a lot of words, including the most common words of every other language. This turns the English Wiktionary into Kobo dictionaries that live in the stock reader: tap a word, get a definition. No KOReader, no NickelMenu, no firmware patches.

You get two dictionaries:

| File | What's in it | Entries | Size |
|---|---|---|---|
| `dicthtml-en.zip` | English | ~810,000 | ~90 MB |
| `dicthtml-en-en.zip` | Every language Wiktionary covers (5,000+), each entry labelled, e.g. "French · noun"; CJK-script words left out by default | ~4.0 million (~4.4 million with CJK) | ~430 MB (~530 MB) |

Each entry has the part of speech, pronunciation (IPA), numbered senses with up to two examples, and a short etymology. Inflected forms point back to their base word, so tapping "ran" finds "run" and "était" finds "être".

*Numbers are from a December 2026 Wiktionary dump. Wiktionary grows, so yours will differ.*

```mermaid
flowchart LR
    A["Wiktionary dump<br/>(kaikki.org, ~2.9 GB)"] --> B["kobo_dict_tools.py<br/>convert, in parallel"]
    B --> C["dictfiles (.df)"]
    C --> D["dictgen<br/>(pack)"]
    D --> E["dicthtml-*.zip"]
    E --> F["install_to_kobo.sh"]
    F --> G["Kobo"]
```

## Requirements

- Linux with `bash`, `python3` (3.8+), `curl` and `unzip`. `rsync` is optional and gives nicer progress bars.
- About 10 GB of free disk space while building.
- A Kobo running firmware 4.x that supports custom dictionaries in `.kobo/custom-dict/`. Tested on a Kobo Libra Colour running 4.46.

## Quick start

```bash
git clone https://github.com/wolfgangrumpf/kobo-wiktionary-dict.git
bash kobo-wiktionary-dict/build_kobo_dicts.sh
# plug in the Kobo and tap Connect, then:
bash kobo-wiktionary-dict/install_to_kobo.sh --make-default
```

By default the all-languages dictionary leaves out words written in Chinese, Japanese or Korean characters, because they make lookups slower (see [Lookup speed](#lookup-speed)). If you read those languages, build with `EXCLUDE_LANGS="" bash kobo-wiktionary-dict/build_kobo_dicts.sh`.

Eject the Kobo, restart it, and look up a word.

The first build downloads about 3 GB. On an 8-core laptop the rest takes around 5 minutes: roughly 2 to convert and 2½ to pack. Later builds reuse the download.

## Making it the default

The Kobo chooses a dictionary from the book's language, so English books always open the built-in English dictionary, and picking a custom one doesn't stick. `--make-default` gets around this by putting our English dictionary in the built-in one's place:

- Kobo's original is backed up first, into `~/kobo-dict-work/backup/`, once per Kobo (by serial number).
- `--restore-default` puts the original back.
- If a Kobo update ever restores its own dictionary, run `--make-default` again. Unchanged files are skipped, so it's quick.

If English books still show the old dictionary after restarting, switch the device language to something else and back in Settings → Language and dictionaries. That refreshes the Kobo's dictionary cache.

The all-languages dictionary is always installed as an extra one. Pick it in the dictionary panel when you need it.

## Several Kobos

Build once, then plug in each Kobo in turn and run the installer. Backups are kept separately for each device, so every Kobo can be restored to its own original.

## Lookup speed

On a Kobo Libra Colour, the English dictionary answers about as fast as Kobo's own. The all-languages dictionary is slower: up to about 4 seconds with everything in, and somewhat faster without CJK scripts (the default). The Kobo shows no spinner while it works, so give it a moment before assuming it froze.

Why: Kobo dictionaries are split into files named after each word's first two characters. Alphabets make a few hundred combinations each, but Chinese, Japanese and Korean make one for nearly every word.

| All-languages build | Internal files | Size |
|---|---|---|
| Default (CJK scripts left out) | ~44,000 | ~432 MB |
| `EXCLUDE_LANGS=""` (everything) | ~258,000 | ~526 MB |
| English only, for comparison | ~1,300 | ~87 MB |

Every look-up in that dictionary still pays for the chunk of entries sharing the word's first two letters, which is bigger when dozens of languages share an alphabet. To trade coverage for speed, also exclude languages you never read, e.g. `EXCLUDE_LANGS="CJK,Latin,Old English"`, or use the English dictionary as your default (`--make-default`) and switch to the all-languages one only for foreign words.

## Options

Build, as environment variables:

| Variable | Effect |
|---|---|
| `EN_ONLY=1` | English dictionary only (much faster to pack) |
| `EXCLUDE_LANGS="..."` | What to leave out of the all-languages dictionary. Default `CJK`: every word written in Chinese, Japanese or Korean characters. `""` keeps everything; language names can be added, e.g. `"CJK,Latin"`. |
| `WORKERS=N` | Parallel workers (default: all cores but one) |
| `KEEP_FORM_OF=1` | Keep pure inflection entries ("ran: past of run"). Bigger, rarely needed. |
| `OFFLINE=1` | Don't touch the network; reuse what's already downloaded |
| `KOBO_DICT_WORK=/dir` | Work folder (default `~/kobo-dict-work`) |

Install:

| Flag | Effect |
|---|---|
| *(none)* | Add both dictionaries as custom dictionaries |
| `--make-default` | Our English one replaces Kobo's built-in English |
| `--restore-default` | Put Kobo's original back |
| `--english-only` | Skip the all-languages dictionary |
| `KOBO_MOUNT=/path` | Kobo mount point, if it isn't found automatically |

## Tests

```bash
bash tests/run_tests.sh
```

The tests run offline in a few seconds. They cover the converter on toy data and the installer against fake Kobos.

## Troubleshooting

Logs go to `~/kobo-dict-work/logs/`. Each script has a "debug map" at the top that says where to look when a stage fails. Common ones:

- **Kobo not found:** tap Connect on the Kobo, or set `KOBO_MOUNT`.
- **dictgen complains about a word:** a Wiktionary headword broke one of dictgen's rules (quotes, slashes and so on). The converter filters the known cases. Open an issue with the word and I'll add it.
- **Slow lookups:** see [Lookup speed](#lookup-speed).

## Credits and licences

- Dictionary content: [Wiktionary](https://en.wiktionary.org/) contributors, under [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/). If you share the dictionaries you build, they carry that licence and need that attribution. Every entry says "Wiktionary (CC BY-SA)".
- Wiktionary data extraction: [Wiktextract / kaikki.org](https://kaikki.org/) by Tatu Ylonen.
- Kobo dictionary packing: [dictutil / dictgen](https://github.com/pgaskin/dictutil) by Patrick Gaskin, downloaded at build time.
- This repository's code: MIT, see [LICENSE](LICENSE).

Not affiliated with Kobo, Rakuten or the Wikimedia Foundation.
