#!/usr/bin/env python3
"""Measures how fast DD Reader opens files, turns pages and looks up words, and compares versions.

    python3 Scripts/speed/speed.py build base origin/main      # one or more versions, by name
    python3 Scripts/speed/speed.py build fixed my-branch
    python3 Scripts/speed/speed.py samples                     # makes and downloads the PDFs
    python3 Scripts/speed/speed.py run base fixed              # measures them in turns
    python3 Scripts/speed/speed.py report base fixed           # tables, also written to report.md
    python3 Scripts/speed/speed.py clean                       # removes everything this made

Only on a Mac. Nothing here goes into the released app and the installed app is not touched: each
version is built from its own copy of the source, with SpeedTrial.swift added, under another
identifier, and every start gets its own empty data folder, settings and keychain names. All of it lies
in one folder (--work, /private/tmp/ddreader-speed by default). `run --quick` tries everything once.

What is measured, in milliseconds:
  held   the app answers nothing at all          first  the new page begins to show
  done   the page stands still, or the word is explained
  stall  the longest wait after that, while the app is tidying up
  wait   the longer of held and stall; compare versions by this one, as one may do later what another does at once

"cold" means that the file was thrown out of memory before the start, so it is read from the disk, and
the app was just started. The frameworks of macOS stay in memory, so a start right after switching the
Mac on is slower still. "first" is cold too, with a file the library has never seen. "warm" opens the
file again in a running app. The windows come to the front while this runs: leave the Mac alone.
"""
import argparse
import collections
import ctypes
import glob
import hashlib
import json
import os
import platform
import shutil
import statistics
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
# A real book with 501 pages, many links and a table of contents. Pro Git, CC BY-NC-SA 3.0.
BOOK = ("pro-git.pdf", "https://github.com/progit/progit2/releases/download/2.1.450/progit.pdf",
        "403f4051cdca2c585361d85f6e87d5dd87d8c544fc91dced007711babe81e8ef")
FILES = ["paper-12.pdf", "pro-git.pdf", "book-300.pdf", "book-1500.pdf", "scan-250.pdf", "form-40.pdf"]
# Two pages of the app's own welcome file stand between two openings of the same file.
OTHER = os.path.join(ROOT, "Resources", "Sample", "welcome.pdf")


def say(text):
    print(text, flush=True)


def sh(*args, **kwargs):
    return subprocess.run(args, check=True, text=True, **kwargs)


def out(*args):
    done = subprocess.run(args, text=True, capture_output=True)
    return done.stdout.strip()


# Building

def build(work, name, ref):
    folder = os.path.join(work, name)
    source = os.path.join(folder, "src")
    if os.path.exists(source):
        sh("git", "-C", ROOT, "worktree", "remove", "--force", source)
    shutil.rmtree(folder, ignore_errors=True)
    os.makedirs(folder)
    # Settings are kept under the identifier, so an earlier trial could have left some.
    subprocess.run(["defaults", "delete", identifier(name)], capture_output=True)
    commit = out("git", "-C", ROOT, "rev-parse", "--verify", ref + "^{commit}")
    if not commit:
        sys.exit(f"{ref}: no such version here; fetch it first")
    sh("git", "-C", ROOT, "worktree", "add", "--detach", source, commit)
    for file in ("SpeedTrial.swift", "SpeedSamples.swift"):
        shutil.copy(os.path.join(HERE, file), os.path.join(source, "Sources", "DDReader", file))
    main = os.path.join(source, "Sources", "DDReader", "main.swift")
    with open(main, encoding="utf-8") as file:
        text = file.read()
    if text.count("\napp.run()") != 1:
        sys.exit("main.swift no longer ends with app.run(); look at speed.py")
    with open(main, "w", encoding="utf-8") as file:
        file.write(text.replace("\napp.run()", "\nSpeedTrial.start()\napp.run()"))

    dictionary = os.path.join(source, "Resources", "Dictionary", "ecdict.tsv")
    kept = os.path.join(work, "ecdict.tsv")
    if not os.path.exists(kept):
        sh(sys.executable, os.path.join(source, "Scripts", "build-dictionary.py"))
        shutil.copy(dictionary, kept)
    shutil.copy(kept, dictionary)
    sh("swift", "build", "-c", "release", "--product", "DDReader", cwd=source)
    binary = os.path.join(out("swift", "build", "-c", "release", "--package-path", source, "--show-bin-path"), "DDReader")

    app = os.path.join(folder, "DD Reader Speed.app", "Contents")
    os.makedirs(os.path.join(app, "MacOS"))
    os.makedirs(os.path.join(app, "Resources", "Dictionary"))
    shutil.copy(binary, os.path.join(app, "MacOS", "DDReader"))
    shutil.copy(kept, os.path.join(app, "Resources", "Dictionary", "ecdict.tsv"))
    shutil.copy(os.path.join(source, "Resources", "AppIcon.icns"), os.path.join(app, "Resources"))
    plist = os.path.join(app, "Info.plist")
    sh("sh", os.path.join(source, "Scripts", "write-info-plist.sh"), plist, "0.0.0", "1")
    for key, value in (("CFBundleIdentifier", identifier(name)), ("CFBundleName", "DD Reader Speed"),
                       ("CFBundleDisplayName", "DD Reader Speed")):
        sh("/usr/libexec/PlistBuddy", "-c", f"Set :{key} {value}", plist)
    # Files are opened by path here; Finder must never offer this copy for PDFs.
    sh("/usr/libexec/PlistBuddy", "-c", "Delete :CFBundleDocumentTypes", plist)
    sh("codesign", "--force", "--sign", "-", os.path.dirname(app))
    with open(os.path.join(folder, "build.json"), "w") as file:
        json.dump({"ref": ref, "commit": commit}, file)
    say(f"{name}: {ref} {commit[:7]} built")


def identifier(name):
    return "local.ddreader.speed." + "".join(c for c in name if c.isalnum())


def app_of(work, name):
    return os.path.join(work, name, "DD Reader Speed.app", "Contents", "MacOS", "DDReader")


# Throwing files out of memory

libc = ctypes.CDLL(None, use_errno=True)
libc.mmap.restype = ctypes.c_void_p
libc.mmap.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_longlong]
libc.munmap.argtypes = [ctypes.c_void_p, ctypes.c_size_t]
libc.msync.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_int]
libc.mincore.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_char_p]
PROT_READ, MAP_SHARED, MS_INVALIDATE, F_NOCACHE = 1, 1, 2, 48


def resident(path, evict=False):
    """The share of a file that is in memory now, after throwing it out if asked."""
    size = os.path.getsize(path)
    if size == 0:
        return 0.0
    handle = os.open(path, os.O_RDONLY)
    try:
        address = libc.mmap(None, size, PROT_READ, MAP_SHARED, handle, 0)
        if address in (None, ctypes.c_void_p(-1).value):
            raise OSError(ctypes.get_errno(), "mmap")
        try:
            if evict:
                libc.msync(address, size, MS_INVALIDATE)
            page = os.sysconf("SC_PAGE_SIZE")
            found = ctypes.create_string_buffer(size // page + 1)
            if libc.mincore(address, size, found) != 0:
                raise OSError(ctypes.get_errno(), "mincore")
            pages = (size + page - 1) // page
            return sum(byte & 1 for byte in found.raw[:pages]) / pages
        finally:
            libc.munmap(address, size)
    finally:
        os.close(handle)


def rewrite(path):
    """A copy written past the cache takes the file's place: nothing of it is in memory."""
    import fcntl
    draft = path + ".cold"
    with open(path, "rb", buffering=0) as old, open(draft, "wb", buffering=0) as new:
        fcntl.fcntl(old, F_NOCACHE, 1)
        fcntl.fcntl(new, F_NOCACHE, 1)
        while chunk := old.read(1 << 20):
            new.write(chunk)
        os.fsync(new.fileno())
    shutil.copymode(path, draft)
    os.replace(draft, path)


def make_cold(path):
    left = resident(path, evict=True)
    if left > 0.02 and platform.system() == "Darwin":
        rewrite(path)
        left = resident(path)
    return left


# Running

def environment(data, **extra):
    env = {key: value for key, value in os.environ.items() if not key.startswith("DDREADER_")}
    files = {"HISTORY_PATH": "reading-history.json", "NOTES_PATH": "notes.json", "LIBRARY_PATH": "library.json", "COVERS_PATH": "covers",
             "VOCABULARY_PATH": "vocabulary.json", "NOTION_CONFIG_PATH": "notion-config.json",
             "NOTION_QUEUE_PATH": "notion-queue.json", "ONLINE_ACCESS_PATH": "online.json",
             "TRANSLATION_LANGUAGES_PATH": "languages.json", "USER_MEMORY_PATH": "memory.json",
             "OBSIDIAN_CONFIG_PATH": "obsidian.json", "ANKI_CONFIG_PATH": "anki.json", "AI_CONFIG_PATH": "ai.json",
             "ASSISTANT_MODEL_PATH": "assistant-models.json", "ASSISTANT_PATH": "assistant",
             "LOOKUP_GESTURES_PATH": "gestures.json", "COMPANION_VOICES_PATH": "voices.json",
             "VOICES_DIR": "voices", "LIVE2D_DIR": "live2d", "PIXEL_DIR": "pixel"}
    env.update({"DDREADER_" + key: os.path.join(data, value) for key, value in files.items()})
    env.update({"DDREADER_KEYCHAIN_SERVICE": "local.ddreader.speed.notion", "DDREADER_AI_KEYCHAIN_SERVICE": "local.ddreader.speed.ai",
                "DDREADER_SKIP_QUICK_START": "1"})
    env.update({"DDREADER_SPEED_" + key: str(value) for key, value in extra.items()})
    return env


class Session:
    def __init__(self, work, name, number):
        self.work, self.name, self.number = work, name, number
        self.results = os.path.join(work, name, "results.jsonl")
        self.data = os.path.join(work, name, "data")
        self.app = app_of(work, name)

    def fresh(self):
        shutil.rmtree(self.data, ignore_errors=True)
        os.makedirs(self.data)

    def start(self, task, pdf=None, timeout=300, sample=None, **extra):
        lines = os.path.join(self.work, self.name, "last.jsonl")
        if os.path.exists(lines):
            os.remove(lines)
        if pdf:
            extra["PDF"] = pdf
        env = environment(self.data, TASK=task, OUT=lines, FILES=os.path.join(self.work, "files"), SPAWNED=repr(time.time()), **extra)
        problem = None
        with open(os.path.join(self.work, self.name, "app.log"), "ab") as log:
            process = subprocess.Popen([self.app], env=env, stdout=log, stderr=log)
            watcher = None
            if sample:
                watcher = subprocess.Popen(["sample", str(process.pid), "12", "1", "-file", sample], stdout=log, stderr=log)
            try:
                code = process.wait(timeout)
                if code != 0:
                    problem = f"ended with {code}"
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
                problem = f"still running after {timeout} s"
            if watcher:
                watcher.wait()
        found = []
        if os.path.exists(lines):
            with open(lines, encoding="utf-8") as file:
                found = [json.loads(line) for line in file if line.strip()]
        if not found and task != "seed" and task != "samples":
            problem = problem or "wrote nothing"
        for line in found:
            if "error" in line or line.get("ok") is False:
                say(f"  ! {self.name} {task} {os.path.basename(pdf or '')}: {line}")
        if problem:
            say(f"  ! {self.name} {task} {os.path.basename(pdf or '')}: {problem}")
            found.append({"what": task, "error": problem})
        return found

    def keep(self, lines, **more):
        with open(self.results, "a", encoding="utf-8") as file:
            for line in lines:
                file.write(json.dumps({**line, **more, "round": self.number}, ensure_ascii=False, sort_keys=True) + "\n")


def files_of(work, only):
    folder = os.path.join(work, "files")
    names = [name for name in FILES if os.path.exists(os.path.join(folder, name))]
    names += sorted(n for n in os.listdir(folder) if n.endswith(".pdf") and n not in FILES)
    return [os.path.join(folder, name) for name in names if not only or name in only]


def run(work, names, rounds, only, quick):
    for name in names:
        if not os.path.exists(app_of(work, name)):
            sys.exit(f"{name} is not built yet")
        results = os.path.join(work, name, "results.jsonl")
        if os.path.exists(results):
            os.replace(results, results + ".before")
    pdfs = files_of(work, only)
    if not pdfs:
        sys.exit("no PDFs; run speed.py samples first")
    with open(os.path.join(work, "machine.json"), "w") as file:
        json.dump(machine(), file, ensure_ascii=False, indent=1)
    awake = subprocess.Popen(["caffeinate", "-di", "-w", str(os.getpid())])
    try:
        for number in range(1, rounds + 1):
            # Taking turns, and starting with another one each time, spreads heat and other work evenly.
            turn = names[(number - 1) % len(names):] + names[:(number - 1) % len(names)]
            for name in turn:
                one_round(Session(work, name, number), pdfs, number, quick)
    finally:
        awake.terminate()


def one_round(session, pdfs, number, quick):
    say(f"round {number}, {session.name}, load {os.getloadavg()[0]:.1f}")
    app = session.app
    dictionary = os.path.join(os.path.dirname(os.path.dirname(app)), "Resources", "Dictionary", "ecdict.tsv")
    session.fresh()
    left = max(make_cold(app), make_cold(dictionary))
    session.keep(session.start("launch"), kind="cold", left=left)
    session.keep(session.start("launch"), kind="warm")
    for pdf in pdfs:
        name = os.path.basename(pdf)
        session.fresh()
        left = make_cold(pdf)
        session.keep(session.start("open", pdf, KIND="first"), pdf=name, left=left)
        left = make_cold(pdf)
        lines = session.start("open", pdf, KIND="cold", OTHER=OTHER, TIMES=1 if quick else 3)
        session.keep(lines, pdf=name, left=left)
        left = make_cold(pdf)
        session.keep(session.start("parts", pdf), pdf=name, left=left)
        if number > 2:
            continue
        session.keep(session.start("pages", pdf), pdf=name)
        if name not in ("scan-250.pdf", "form-40.pdf"):
            session.fresh()
            session.keep(session.start("lookup", pdf), pdf=name)
    if number <= 2 and pdfs:
        # The same words with a word book of 3,000 entries.
        session.fresh()
        session.start("seed")
        book = next((pdf for pdf in pdfs if pdf.endswith("pro-git.pdf")), pdfs[0])
        lines = session.start("lookup", book, KIND="3000 words")
        session.keep(lines, pdf=os.path.basename(book))
        session.keep(session.start("pages", book, KIND="3000 words"), pdf=os.path.basename(book))
    session.fresh()


def profile(work, name, only):
    """Where the time goes: macOS looks at the app a thousand times a second while it opens a file."""
    for pdf in files_of(work, only):
        session = Session(work, name, 0)
        session.fresh()
        make_cold(pdf)
        path = os.path.join(work, name, "sample-" + os.path.basename(pdf) + ".txt")
        session.start("open", pdf, sample=path, KIND="cold", OTHER=OTHER, TIMES=3)
        say(path)


def machine():
    return {"mac": out("sysctl", "-n", "hw.model"), "chip": out("sysctl", "-n", "machdep.cpu.brand_string"),
            "memory": f"{int(out('sysctl', '-n', 'hw.memsize') or 0) >> 30} GB", "macOS": out("sw_vers", "-productVersion"),
            "power": out("pmset", "-g", "batt").split("\n")[0], "low power mode": "lowpowermode 1" in " ".join(out("pmset", "-g").split()),
            "load": os.getloadavg(), "at": time.strftime("%Y-%m-%d %H:%M")}


# Samples

def samples(work, names):
    folder = os.path.join(work, "files")
    os.makedirs(folder, exist_ok=True)
    free = shutil.disk_usage(work).free
    if free < 5 << 30:
        sys.exit(f"only {free >> 30} GB free; the files need about 1 GB and the rest should stay free")
    built = [name for name in names or sorted(os.listdir(work)) if os.path.exists(app_of(work, name))]
    if not built:
        sys.exit("build a version first: it draws the files")
    session = Session(work, built[0], 0)
    session.fresh()
    session.start("samples", timeout=1800)
    name, url, wanted = BOOK
    path = os.path.join(folder, name)
    if not os.path.exists(path):
        # curl's own exit code tells a page from a file; the hash tells the file.
        got = subprocess.run(["curl", "-fsSL", "-o", path + ".part", url])
        if got.returncode == 0 and digest(path + ".part") == wanted:
            os.replace(path + ".part", path)
        else:
            say(f"  ! {name} was not downloaded or is another file; the trial goes on without it")
            if os.path.exists(path + ".part"):
                os.remove(path + ".part")
    for pdf in sorted(glob.glob(os.path.join(folder, "*"))):
        say(f"{os.path.basename(pdf):16} {os.path.getsize(pdf) / 1e6:8.1f} MB")


def digest(path):
    found = hashlib.sha256()
    with open(path, "rb") as file:
        while chunk := file.read(1 << 20):
            found.update(chunk)
    return found.hexdigest()


# Reporting

def collect(work, name):
    groups = collections.defaultdict(lambda: collections.defaultdict(list))
    path = os.path.join(work, name, "results.jsonl")
    left_out = collections.Counter()
    if not os.path.exists(path):
        return groups, left_out
    with open(path, encoding="utf-8") as file:
        for line in map(json.loads, file):
            if "error" in line or line.get("ok") is False:
                left_out[f"{line.get('what')} {line.get('pdf', '')} failed"] += 1
                continue
            # A cold start that was not cold is no cold start.
            if line.get("kind") in ("cold", "first") and line.get("left", 0) > 0.05:
                left_out[f"{line.get('what')} {line.get('pdf', '')} was not cold"] += 1
                continue
            what = line["what"] + (", 3000 words kept" if line.get("book") == "3000 words" else "")
            key = (what, line.get("pdf", ""), line.get("kind", ""))
            for value in ("wait", "held", "first", "done", "stall", "longest", "late", "blank", "work"):
                if isinstance(line.get(value), (int, float)):
                    groups[key][value].append(line[value])
    return groups, left_out


ORDER = ["launch", "open", "part", "jump", "next", "scroll", "show contents", "lookup", "word book"]


def report(work, names):
    read = {name: collect(work, name) for name in names}
    found = {name: groups for name, (groups, _) in read.items()}
    keys = {key for groups in found.values() for key in groups}

    def place(key):
        what, pdf, kind = key
        first = next((i for i, word in enumerate(ORDER) if what.startswith(word)), len(ORDER))
        return (first, what, FILES.index(pdf) if pdf in FILES else len(FILES), pdf, ["cold", "first", "warm"].index(kind) if kind in ("cold", "first", "warm") else 3)

    lines = ["Median / slowest, in milliseconds (late and blank in percent). n = how often.", ""]
    for name in names:
        about = os.path.join(work, name, "build.json")
        if os.path.exists(about):
            with open(about) as file:
                lines.append(f"- {name}: {json.load(file)}")
        if read[name][1]:
            lines.append(f"- {name}, left out: {dict(read[name][1])}")
    path = os.path.join(work, "machine.json")
    if os.path.exists(path):
        with open(path) as file:
            lines.append(f"- {json.dumps(json.load(file), ensure_ascii=False)}")
    lines += ["", "| what | file | kind | value | " + " | ".join(names) + " |", "|---|---|---|---|" + "---|" * len(names)]
    for key in sorted(keys, key=place):
        for value in ("wait", "held", "first", "done", "stall", "longest", "late", "blank", "work"):
            cells = []
            for name in names:
                numbers = found[name].get(key, {}).get(value, [])
                cells.append(f"{statistics.median(numbers):.1f} / {max(numbers):.1f} (n={len(numbers)})" if numbers else "")
            if any(cells):
                lines.append(f"| {key[0]} | {key[1]} | {key[2]} | {value} | " + " | ".join(cells) + " |")
    text = "\n".join(lines) + "\n"
    with open(os.path.join(work, "report.md"), "w", encoding="utf-8") as file:
        file.write(text)
    print(text)


def clean(work):
    for source in glob.glob(os.path.join(work, "*", "src")):
        name = os.path.basename(os.path.dirname(source))
        subprocess.run(["git", "-C", ROOT, "worktree", "remove", "--force", source])
        subprocess.run(["defaults", "delete", identifier(name)], capture_output=True)
    shutil.rmtree(work, ignore_errors=True)
    subprocess.run(["git", "-C", ROOT, "worktree", "prune"])


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--work", default="/private/tmp/ddreader-speed")
    commands = parser.add_subparsers(dest="command", required=True)
    one = commands.add_parser("build")
    one.add_argument("name")
    one.add_argument("ref")
    commands.add_parser("samples").add_argument("names", nargs="*")
    one = commands.add_parser("run")
    one.add_argument("names", nargs="+")
    one.add_argument("--rounds", type=int, default=5)
    one.add_argument("--only", action="append", help="one file by name; may be given again")
    one.add_argument("--quick", action="store_true", help="one short round, to see that everything works")
    one = commands.add_parser("profile")
    one.add_argument("name")
    one.add_argument("--only", action="append")
    commands.add_parser("report").add_argument("names", nargs="+")
    commands.add_parser("clean")
    given = parser.parse_args()
    if platform.system() != "Darwin":
        sys.exit("This measures the Mac app and needs a Mac.")
    os.makedirs(given.work, exist_ok=True)
    if given.command == "build":
        build(given.work, given.name, given.ref)
    elif given.command == "samples":
        samples(given.work, given.names)
    elif given.command == "run":
        run(given.work, given.names, 1 if given.quick else given.rounds, given.only, given.quick)
    elif given.command == "profile":
        profile(given.work, given.name, given.only)
    elif given.command == "report":
        report(given.work, given.names)
    else:
        clean(given.work)


if __name__ == "__main__":
    main()
