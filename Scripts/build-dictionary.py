#!/usr/bin/env python3
"""Builds the offline English-Chinese dictionary of the Mac app: Resources/Dictionary/ecdict.tsv.

    python3 Scripts/build-dictionary.py               # download if needed, build
    python3 Scripts/build-dictionary.py --if-missing  # only when there is none yet
    python3 Scripts/build-dictionary.py --csv FILE    # from a copy that is already here

The data is ECDICT by skywind3000 (MIT, see Resources/Dictionary/ECDICT-LICENSE.txt), pinned to
the same commit as the Windows and Linux version and checked by its SHA-256. The result is about
50 MB and is not kept in git; run.sh and make-release.sh make it. Needs only Python 3.

One table, sorted by the bytes of its lowercased first column, so the app can map the file and
look up a word by halving, without reading or indexing it first. Two kinds of lines:

    word  sound  Chinese  English  forms  exams  rank-now  rank-BNC
    ran   >run:p                     (a form: "ran" is the past tense of "run")

"\\n" inside a field is written as a backslash and an n. The kinds of forms are ECDICT's letters:
p past, d past participle, i present participle, 3 third person, s plural, r and t comparison.
"""
import argparse
import csv
import hashlib
import os
import re
import subprocess
import sys
import tempfile

COMMIT = "39cfb9672c0906b63569e0453c2e6abfb9ab182a"
SHA256 = "d1ecbdf9ee2b920afb6f430ca6b6bb9f559588cf0dff86e04bd255f9390843cc"
URL = f"https://raw.githubusercontent.com/skywind3000/ECDICT/{COMMIT}/ecdict.csv"

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
OUT = os.path.join(ROOT, "Resources", "Dictionary", "ecdict.tsv")
CACHE = os.path.join(ROOT, ".build", "dictionary", f"ecdict-{COMMIT[:8]}.csv")

KINDS = "pdi3srt"
MAX_WORDS = 4
MAX_ENGLISH = 3
WORD = re.compile(r"[A-Za-z0-9][A-Za-z0-9 .,'&/+-]*")
# A person, a place or a film: a lookup in a book is hardly ever about these lists.
NAMES = re.compile(r"\[(?:人名|地名|电影)\]")


def field(text):
    """One field on one line."""
    lines = [" ".join(line.split()) for line in text.replace("\\r", "").replace("\\n", "\n").split("\n")]
    return "\\n".join(line for line in lines if line)


def sound(text):
    """ECDICT mixes several keyboards' phonetic letters; these are the ones in use today."""
    text = re.split(r"[;；]|\(\?@\)|[.,]\s", text)[0].strip(" /[]\u00a0")
    if not text or "\\" in text or re.search(r"[\u4e00-\u9fff\ue000-\uf8ff@?]", text):
        return ""
    for old, new in (("'", "ˈ"), ("ˊ", "ˈ"), ("´", "ˈ"), ("ʹ", "ˈ"), (",", "ˌ"), (".", "ˌ"), (":", "ː"),
                     ("ә", "ə"), ("є", "ɛ"), ("ε", "ɛ"), ("^", "ɡ"), ("|", "")):
        text = text.replace(old, new)
    return text if len(text) <= 40 else ""


def rank(text):
    return "" if text in ("", "0") else text


def exchange(text):
    """{"p": "ran", …}, with "0" the dictionary form of an inflected word."""
    pairs = (part.split(":", 1) for part in text.split("/") if ":" in part)
    return {kind: form.strip() for kind, form in pairs if form.strip()}


def entries(rows):
    """The rows worth keeping, as lists of the eight columns."""
    for row in rows:
        word = " ".join(row["word"].split())
        if not WORD.fullmatch(word) or len(word.split()) > MAX_WORDS or len(word) > 60:
            continue
        if not re.search("[A-Za-z]", word):
            continue
        chinese = field(row["translation"])
        kept = [line for line in chinese.split("\\n") if line and not NAMES.match(line)]
        if not kept:
            continue
        english = [line if len(line) <= 200 else line[:200].rsplit(" ", 1)[0] + "…"
                   for line in field(row["definition"]).split("\\n") if line][:MAX_ENGLISH]
        yield [word, sound(row["phonetic"]), "\\n".join(kept), "\\n".join(english),
               field(row["exchange"]), " ".join(row["tag"].split()), rank(row["frq"]), rank(row["bnc"])]


def table(rows):
    """The sorted lines of the file."""
    kept = {}
    for entry in entries(rows):
        kept.setdefault(entry[0], entry)
    lines = [(entry[0].lower(), "\t".join(entry)) for entry in kept.values()]
    known = {key for key, _ in lines}
    forms = {}
    for entry in kept.values():
        base = entry[0].lower()
        changes = exchange(entry[4])
        for kind in KINDS:
            form = changes.get(kind, "").lower()
            if form and form != base and WORD.fullmatch(form):
                forms.setdefault((form, base), set()).add(kind)
        # An inflected word names its dictionary form too, which often lacks it.
        lemma = changes.get("0", "").lower()
        if lemma and lemma != base and lemma in known:
            forms.setdefault((base, lemma), set()).update(set(changes.get("1", "")) & set(KINDS))
    for (form, base), kinds in forms.items():
        lines.append((form, f"{form}\t>{base}:{''.join(kind for kind in KINDS if kind in kinds)}"))
    # Entries come before forms of the same key, and both always in the same order.
    lines.sort(key=lambda line: (line[0].encode(), "\t>" in line[1][:len(line[0]) + 2], line[1]))
    return [line for _, line in lines], len(kept), len(forms)


def source(path):
    if not os.path.exists(path):
        print("Downloading ECDICT (66 MB)…", file=sys.stderr)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        part = path + ".part"
        # curl uses the Mac's own certificates; the Python from python.org does not.
        subprocess.run(["curl", "-fL", "--retry", "3", "-sS", "-o", part, URL], check=True)
        os.replace(part, path)
    with open(path, "rb") as file:
        digest = hashlib.sha256(file.read()).hexdigest()
    if digest != SHA256:
        sys.exit(f"{path} is not the ECDICT this was made for (SHA-256 {digest}). Delete it and run this again.")
    csv.field_size_limit(10 ** 9)
    return open(path, encoding="utf-8", newline="")


def main():
    parser = argparse.ArgumentParser(description="Builds Resources/Dictionary/ecdict.tsv")
    parser.add_argument("--if-missing", action="store_true")
    parser.add_argument("--csv", default=CACHE)
    parser.add_argument("--out", default=OUT)
    choices = parser.parse_args()
    if choices.if_missing and os.path.exists(choices.out):
        return
    with source(choices.csv) as file:
        lines, words, forms = table(csv.DictReader(file))
    os.makedirs(os.path.dirname(os.path.abspath(choices.out)), exist_ok=True)
    # Written beside it first, so a build that is stopped leaves no half dictionary.
    with tempfile.NamedTemporaryFile("w", encoding="utf-8", newline="\n", delete=False,
                                     dir=os.path.dirname(os.path.abspath(choices.out))) as file:
        file.write("\n".join(lines) + "\n")
    os.chmod(file.name, 0o644)
    os.replace(file.name, choices.out)
    print(f"{words} entries, {forms} forms, {os.path.getsize(choices.out) / 1e6:.0f} MB", file=sys.stderr)


if __name__ == "__main__":
    main()
