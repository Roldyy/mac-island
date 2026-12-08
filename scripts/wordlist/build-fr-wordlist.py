#!/usr/bin/env python3
"""Build Sources/PortKit/Services/Shelf/SecureZip/FrenchWordList.swift from the Grammalecte lexicon.

Source : lexique-grammalecte-fr-v7.7.txt (MPL 2.0), https://grammalecte.net/ . Download it yourself:
    curl -fsSL -o lexique.zip https://grammalecte.net/dic/lexique-grammalecte-fr-v7.7.zip
    unzip lexique.zip -d lexique && python3 scripts/wordlist/build-fr-wordlist.py lexique/lexique-grammalecte-fr-v7.7.txt

Selection (a passphrase word must be easy to read aloud and to type, with no accent):
  * common noun lemma in the singular (tag "nom" and "sg", form == lemma), lowercase ASCII a-z, 4 to 8 letters;
  * never also an infinitive, an adjective, a proper noun or a pronoun (drops "baiser", "anglais", "belge", "bleu"...);
  * no word on the blocklist below (rude, violent, sensitive, or confusing);
  * ranked by occurrences in the literature corpus, a better proxy for everyday words than the web corpus, which
    lets in rare jargon ("acrosome"); a word absent from literature is dropped;
  * no near-duplicate of a more frequent kept word: one letter of difference (substitution, insertion or deletion);
  * the TARGET most frequent survivors, then sorted alphabetically (the order carries no meaning).
Stdlib only, deterministic output.
"""
import sys
from pathlib import Path

TARGET = 4096
OUT = Path(__file__).resolve().parents[2] / "Sources/PortKit/Services/Shelf/SecureZip/FrenchWordList.swift"

# Rude, sexual, violent or discriminatory words, and words a client could read as an insult in a mail. Extend freely.
BLOCK = set("""
sexe sexuel fesse fesses cul culs bite queue pute putain merde con conne connard salop salope nazi nazis viol viols
violeur tuer crime meurtre mort morts suicide cancer sida drogue cocaine heroine negre negres juif juifs arabe arabes
bordel foutre nique niquer enculer couille couilles pipi caca vomi cadavre tumeur bombe attentat terreur
baiser avorton assassin bisexuel bagnole bagnard esclave bourreau massacre guerre soldat arme armes poison
nazisme racisme haine idiotie laideur laideron emmerde tuerie violence handicap urinoir cloaque gigolo boudin
malemort sang sangsue sanglot tombe cercueil funerailles deuil prison cachot pendu bagne torture supplice
urine excrement sperme vagin penis sein seins nichon anus rectum verge fesse bordel prostitue proxenete
suicide agonie epidemie peste lepre fievre infirme aveugle sourd muet boiteux bossu
tapette pede gouine abruti crapule fumier charogne ivrogne porc vermine dinde fiente salaud ordure canaille vaurien gredin
voyou pochard poivrot salopard racaille imbecile cretin andouille bouffon couard traitre menteur voleur escroc fripon
orgasme erection libido lesbienne charnier poignard pistolet fusil grenade revolver carabine mitraillette missile obus
gibet potence echafaud guillotine pendaison tombeau sepulture bucher enfer diable demon satan
islam rabbin imam bible coran mosquee eglise pape pretre moine allah dieu christ jesus hitler stalin
cocaine opium morphine heroine cannabis amphetamine
""".split())


def one_letter_apart(a: str, b: str) -> bool:
    if abs(len(a) - len(b)) > 1:
        return False
    if len(a) == len(b):
        return sum(x != y for x, y in zip(a, b)) == 1
    short, long_ = (a, b) if len(a) < len(b) else (b, a)
    return any(long_[:i] + long_[i + 1:] == short for i in range(len(long_)))


def main(path: str) -> None:
    nouns = {}          # word -> (literature occurrences, total occurrences, metaphone key)
    disqualified = set()  # words that are also infinitive / adjective / proper noun / pronoun
    with open(path, encoding="utf-8") as fh:
        header = None
        for line in fh:
            if line.startswith("id\tfid"):
                header = line.rstrip("\n").split("\t")
                continue
            if header is None or line.startswith("#") or not line.strip():
                continue
            cols = line.rstrip("\n").split("\t")
            if len(cols) < len(header):
                continue
            row = dict(zip(header, cols))
            word = row["Flexion"]
            if word != row["Lemme"] or not (4 <= len(word) <= 8):
                continue
            if not (word.isascii() and word.isalpha() and word.islower()):
                continue
            tags = set(row["Étiquettes"].split())
            if tags & {"adj", "infi", "npr", "prn"}:
                disqualified.add(word)
                continue
            if "nom" not in tags or "sg" not in tags or word in BLOCK:
                continue
            try:
                lit = int(row["Littérature"])
                total = int(row["Total occurrences"])
            except ValueError:
                continue
            if lit <= 0:
                continue
            best = nouns.get(word)
            if best is None or (lit, total) > best[:2]:
                nouns[word] = (lit, total, row["Metaphone2"])
    cands = {w: v for w, v in nouns.items() if w not in disqualified}

    ranked = sorted(cands.items(), key=lambda kv: (-kv[1][0], -kv[1][1], kv[0]))
    kept, by_len = [], {}
    for word, _ in ranked:
        near = by_len.get(len(word) - 1, []) + by_len.get(len(word), []) + by_len.get(len(word) + 1, [])
        if any(one_letter_apart(word, other) for other in near):
            continue
        kept.append(word)
        by_len.setdefault(len(word), []).append(word)
        if len(kept) == TARGET:
            break

    print(f"candidates={len(cands)} kept={len(kept)} target={TARGET}", file=sys.stderr)
    if len(kept) < TARGET:
        sys.exit("not enough words: relax the filters or take another lexicon")

    words = sorted(kept)
    lines = [
        "// SPDX-License-Identifier: MPL-2.0",
        "// GENERATED by scripts/wordlist/build-fr-wordlist.py. Do not edit by hand.",
        "//",
        "// Derived from the Grammalecte / Dicollecte French lexicon v7.7 (https://grammalecte.net/),",
        "// licensed under the Mozilla Public License 2.0 (https://www.mozilla.org/MPL/2.0/).",
        "// Selection: common nouns, singular, lowercase ASCII, 4 to 8 letters, no near-duplicates, 4096 words.",
        "// This file is a Covered Software work under MPL 2.0 section 3.3: it stays available under MPL 2.0 even inside the",
        "// GPL-3.0-or-later Mac Island app (secondary-license clause).",
        "",
        "enum FrenchWordList {",
        f"    /// {len(words)} words, 12 bits each.",
        "    static let words: [String] = [",
    ]
    for i in range(0, len(words), 8):
        lines.append("        " + ", ".join(f'"{w}"' for w in words[i:i + 8]) + ",")
    lines += ["    ]", "}", ""]
    OUT.write_text("\n".join(lines), encoding="utf-8")
    print(f"wrote {OUT}", file=sys.stderr)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    main(sys.argv[1])
