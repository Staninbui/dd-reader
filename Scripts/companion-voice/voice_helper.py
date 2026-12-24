#!/usr/bin/env python3
"""Speaks the pixel characters' lines in their own voices, on this Mac only.

DD Reader starts this program when a character is about to speak and talks to it over
stdin and stdout, one JSON object per line. It opens no port and no network connection.
It ends when DD Reader does, or after some minutes without a line, which frees its memory.

  in   {"warm": true}                                            load the model now
       {"id": 1, "voice": "cat", "language": "zh", "text": "…"}  say this
       {"cancel": 1}                                             stop saying it
  out  {"ready": true}                                           it is running
       {"id": 1, "pcm": "<16-bit mono, base64>", "rate": 24000}  the next piece of sound
       {"id": 1, "done": true, "first": …, "work": …, "seconds": …}
       {"id": 1, "error": "…"}

By hand, in the installed folder (see install.sh):
  venv/bin/python voice_helper.py --prepare        makes the lines that are kept ready
  venv/bin/python voice_helper.py --try FOLDER     says two lines per voice into FOLDER, with timings
"""
import argparse
import base64
import hashlib
import json
import os
import queue
import re
import sys
import threading
import time
import unicodedata
from pathlib import Path

HERE = Path(__file__).resolve().parent
MODEL = "Qwen3-TTS-12Hz-0.6B-Base-bf16"
RATE = 24000
LANGUAGE = {"zh": "chinese", "ja": "japanese"}
# Characters she says in a second, to know about how long a line will be.
PACE = {"zh": 4.5, "ja": 7.0}
# The model writes 12.5 steps of sound a second.
STEPS = 12.5
LOUDNESS = 0.1
IDLE = 300
LONGEST_PIECE = {"zh": 60, "ja": 90}


def clean(text):
    """The words to say: no Markdown marks and no emoji."""
    text = re.sub(r"[*_`#>|]+", "", text)
    text = re.sub(r"(?<![。！？!?…，、,；;：:])\s*\n+\s*", "。", text.strip())
    text = "".join(c for c in text if unicodedata.category(c) not in ("So", "Cs", "Co", "Cn") and c not in "\u200d\ufe0f")
    return re.sub(r"\s+", " ", text).strip()


def pieces(text, language):
    """A long line in parts that end where a sentence does, so the voice does not wander."""
    limit = LONGEST_PIECE[language]
    parts = re.findall(r"[^。！？!?…]+[。！？!?…]*[」』”’）)]*|[。！？!?…]+", text)
    result = []
    for part in parts:
        if result and len(result[-1]) + len(part) <= limit:
            result[-1] += part
        else:
            result.append(part)
    return [p for p in result if any(c.isalnum() for c in p)]


def expected(text, language):
    return max(1.0, len(text) / PACE[language])


class Robot:
    """The robot's effect, fed piece by piece. Every frame is rebuilt with its phases at zero,
    which holds the voice on one pitch; the untouched consonants stay in, so words stay clear."""
    SIZE = 1024

    def __init__(self, pitch, amount):
        self.hop = max(1, round(RATE / pitch))
        self.amount = amount
        self.x = None
        self.sent = 0
        self.gain = None

    def feed(self, piece, last=False):
        import numpy as np
        self.x = piece if self.x is None else np.concatenate([self.x, piece])
        if len(self.x) < self.SIZE * 4 and not last:
            return piece[:0]
        # What the frames still to come would change is held back.
        end = len(self.x) if last else len(self.x) - self.SIZE * 2
        if end <= self.sent:
            return piece[:0]
        y = self._apply(self.x, end)
        out, self.sent = y[self.sent:end], end
        return out

    def _apply(self, x, end):
        import numpy as np
        from scipy.signal import butter, sosfiltfilt
        size, amount = self.SIZE, self.amount
        if len(x) < 64:
            return x
        window = np.hanning(size)
        padded = np.concatenate([np.zeros(size), x, np.zeros(size * 2)])
        out, weight = np.zeros(len(padded)), np.zeros(len(padded))
        first = max(0, (self.sent - size) // self.hop) * self.hop
        for start in range(first, len(padded) - size, self.hop):
            spectrum = np.abs(np.fft.rfft(padded[start:start + size] * window))
            out[start:start + size] += np.fft.fftshift(np.fft.irfft(spectrum, size)) * window
            weight[start:start + size] += window ** 2
        wet = (out / np.maximum(weight, 0.1))[size:size + len(x)]
        fresh = slice(self.sent, end)
        gain = np.sqrt(np.mean(x[fresh] ** 2)) / max(1e-6, np.sqrt(np.mean(wet[fresh] ** 2)))
        # Follows the voice's loudness without a jump where two pieces meet.
        before = gain if self.gain is None else self.gain
        gain = before + 0.5 * (gain - before)
        ramp = np.full(len(x), before)
        ramp[fresh] = np.linspace(before, gain, end - self.sent)
        ramp[end:] = gain
        self.gain = gain
        crisp = sosfiltfilt(butter(4, 3000, "high", fs=RATE, output="sos"), x, padlen=min(27, len(x) - 1))
        mixed = amount * wet * ramp + (1 - amount) * x + amount * 0.8 * crisp
        # A very short echo gives it a metal case.
        delay = int(0.007 * RATE)
        dry = mixed.copy()
        mixed[delay:] += 0.3 * dry[:-delay] if len(x) > delay else 0
        return mixed.astype(np.float32)


class Voices:
    """The characters' voices and the model that speaks them."""

    def __init__(self, folder=HERE, load=None):
        self.folder = Path(folder)
        self.book = json.loads((self.folder / "voices.json").read_text())
        self.load = load or self._load
        self.model = None
        self.references = {}
        # Seconds of work for a second of sound, corrected after every line.
        self.slowness = 1.2

    def _load(self):
        os.environ["HF_HUB_OFFLINE"] = "1"
        os.environ["TRANSFORMERS_OFFLINE"] = "1"
        from mlx_audio.tts.utils import load_model
        return load_model(self.folder / "model" / MODEL)

    def warm(self):
        if self.model is None:
            self.model = self.load()

    def entry(self, voice, language):
        return self.book[voice][language]

    def reference(self, voice, language):
        """Her seed clip for the model, and how much louder her lines have to be made."""
        import mlx.core as mx
        import numpy as np
        name = self.entry(voice, language)["seed"]
        if name not in self.references:
            x = read_wav(self.folder / "seeds" / name)
            loud = np.flatnonzero(np.abs(x) > 0.01)
            heard = x[loud[0]:loud[-1] + 1] if loud.size else x
            gain = LOUDNESS / max(1e-3, float(np.sqrt(np.mean(heard ** 2))))
            self.references[name] = (mx.array(x), min(4.0, gain))
        return self.references[name]

    def kept_file(self, voice, language, text):
        key = json.dumps([voice, self.entry(voice, language), text], ensure_ascii=False, sort_keys=True)
        return self.folder / "kept" / f"{voice}-{language}-{hashlib.sha256(key.encode()).hexdigest()[:16]}.wav"

    def say(self, voice, language, text, stopped=lambda: False):
        """Yields the line as float samples. The first piece waits until the rest can keep up."""
        import numpy as np
        if text in self.entry(voice, language).get("keep", []):
            file = self.kept_file(voice, language, text)
            if file.exists():
                yield read_wav(file)
                return
        words = pieces(clean(text), language)
        total = sum(expected(p, language) for p in words)
        waiting, held, playing = [], 0.0, False
        begin, made = time.time(), 0.0
        for chunk in self._speak(voice, language, words, stopped):
            if stopped():
                return
            made += len(chunk) / RATE
            if playing:
                yield chunk
                continue
            waiting.append(chunk)
            held += len(chunk) / RATE
            if held >= min(total, 0.4 + total * max(0.0, self.slowness - 1)):
                playing = True
                yield np.concatenate(waiting)
        if not playing and waiting:
            yield np.concatenate(waiting)
        if made > 1:
            measured = (time.time() - begin) / made
            self.slowness = min(4.0, max(0.3, 0.5 * self.slowness + 0.5 * measured))

    def _speak(self, voice, language, words, stopped):
        import mlx.core as mx
        import numpy as np
        self.warm()
        entry = self.entry(voice, language)
        reference, gain = self.reference(voice, language)
        for text in words:
            effect = Robot(*entry["robot"]) if entry.get("robot") else None
            for attempt in range(6):
                mx.random.seed(time.time_ns() % (1 << 31))
                started = False
                result = self.model.generate(
                    text=text, ref_audio=reference, ref_text=entry["text"], lang_code=LANGUAGE[language],
                    max_tokens=int((expected(text, language) * 2.5 + 1) * STEPS), stream=True, streaming_interval=0.64)
                for part in result:
                    if stopped():
                        result.close()
                        return
                    x = np.array(part.audio, dtype=np.float32).reshape(-1) * gain
                    if not started:
                        # Silence before the first word only makes her slower to answer.
                        loud = np.flatnonzero(np.abs(x) > 0.01)
                        if loud.size == 0:
                            continue
                        x, started = x[max(0, loud[0] - 1200):], True
                    if effect:
                        x = effect.feed(x)
                    if len(x):
                        yield limit(x)
                if started:
                    break
            else:
                raise RuntimeError("no sound")
            if effect:
                x = effect.feed(np.zeros(0, dtype=np.float32), last=True)
                if len(x):
                    yield limit(x)
        mx.clear_cache()

    def prepare(self):
        """Makes every line that is kept ready and is not there yet."""
        import numpy as np
        (self.folder / "kept").mkdir(exist_ok=True)
        for voice, languages in self.book.items():
            for language in LANGUAGE:
                for text in self.entry(voice, language).get("keep", []):
                    file = self.kept_file(voice, language, text)
                    if not file.exists():
                        x = np.concatenate(list(self.say(voice, language, text)))
                        write_wav(file, x)
                        print(f"{file.name}: {len(x) / RATE:.1f} s", flush=True)


def limit(x):
    """Bends the few loudest peaks instead of cutting them off."""
    import numpy as np
    loud = np.abs(x) > 0.8
    if loud.any():
        x = x.copy()
        x[loud] = np.sign(x[loud]) * (0.8 + 0.19 * np.tanh((np.abs(x[loud]) - 0.8) / 0.19))
    return x


def read_wav(path):
    import numpy as np
    from scipy.io import wavfile
    rate, x = wavfile.read(path)
    if rate != RATE:
        raise ValueError(f"{path.name}: {rate} Hz")
    return (x / 32768).astype(np.float32) if x.dtype == np.int16 else x.astype(np.float32)


def write_wav(path, x):
    import numpy as np
    from scipy.io import wavfile
    temporary = path.with_name("." + path.name)
    wavfile.write(temporary, RATE, (np.clip(x, -1, 1) * 32767).astype(np.int16))
    temporary.replace(path)


def serve(voices, lines, write, idle=IDLE):
    """Answers requests until the input ends or nothing comes for `idle` seconds."""
    import numpy as np
    jobs, cancelled, ended = queue.Queue(), set(), threading.Event()

    def read():
        for line in lines:
            try:
                request = json.loads(line)
            except ValueError:
                continue
            if "cancel" in request:
                cancelled.add(request["cancel"])
            else:
                jobs.put(request)
        ended.set()
        jobs.put(None)

    threading.Thread(target=read, daemon=True).start()
    write({"ready": True})
    while True:
        try:
            job = jobs.get(timeout=idle)
        except queue.Empty:
            return
        if job is None:
            return
        number = job.get("id")
        try:
            if "warm" in job:
                voices.warm()
                continue
            if number in cancelled:
                continue
            begin, first, seconds = time.time(), None, 0.0
            stopped = lambda: number in cancelled or ended.is_set()
            for chunk in voices.say(job["voice"], job["language"], job["text"], stopped):
                if stopped():
                    break
                first = first if first is not None else time.time() - begin
                seconds += len(chunk) / RATE
                pcm = (np.clip(chunk, -1, 1) * 32767).astype("<i2").tobytes()
                write({"id": number, "pcm": base64.b64encode(pcm).decode(), "rate": RATE})
            if first is None and not stopped():
                write({"id": number, "error": "no sound"})
            else:
                write({"id": number, "done": True, "first": round(first or 0, 2),
                       "work": round(time.time() - begin, 2), "seconds": round(seconds, 2)})
        except Exception as error:  # One bad line must not end the voice.
            print(f"voice: {error!r}", file=sys.stderr, flush=True)
            write({"id": number, "error": type(error).__name__})
        finally:
            cancelled.discard(number)


TRY = {
    "zh": ["这一段其实在说：模型不是把答案背下来，而是学会了规律。",
           "你上次读到第十二页，那个公式还没弄懂。先看分母，再看分子，意思就出来了。读完这一节，我们把要点记到笔记里，再歇一会儿。"],
    "ja": ["ここはね、モデルが答えを丸暗記したのではなく、きまりを覚えた、という話です。",
           "前は十二ページまで読みましたね。まず分母を見て、それから分子を見ると、意味がわかります。この節が終わったら、要点をノートに書いて、少し休みましょう。"],
}


def try_out(voices, out):
    import mlx.core as mx
    import numpy as np
    out.mkdir(parents=True, exist_ok=True)
    begin = time.time()
    voices.warm()
    report = {"load": round(time.time() - begin, 2), "lines": {}}
    for voice in voices.book:
        for language, lines in TRY.items():
            for number, text in enumerate(lines, 1):
                begin, times, chunks = time.time(), [], []
                for chunk in voices.say(voice, language, text):
                    times.append(time.time() - begin)
                    chunks.append(chunk)
                # The longest she would fall silent because the next piece was not there yet.
                gap, clock = 0.0, times[0]
                for moment, chunk in zip(times, chunks):
                    gap = max(gap, moment - clock)
                    clock = max(clock, moment) + len(chunk) / RATE
                x = np.concatenate(chunks)
                name = f"{voice}-{language}-{number}"
                write_wav(out / f"{name}.wav", x)
                report["lines"][name] = {"first": round(times[0], 2), "work": round(times[-1], 2),
                                         "seconds": round(len(x) / RATE, 2), "gap": round(gap, 2)}
                print(name, report["lines"][name], flush=True)
    report["peak_memory_gb"] = round(mx.get_peak_memory() / 1e9, 1)
    report["memory_after_gb"] = round(mx.get_active_memory() / 1e9, 1)
    (out / "report.json").write_text(json.dumps(report, ensure_ascii=False, indent=2))


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--prepare", action="store_true")
    parser.add_argument("--try", dest="folder", type=Path)
    args = parser.parse_args()
    if args.prepare:
        return Voices().prepare()
    if args.folder:
        return try_out(Voices(), args.folder)
    # Libraries print to stdout; only answers may go where DD Reader listens.
    answers = os.fdopen(os.dup(1), "w", encoding="utf-8")
    os.dup2(2, 1)

    def write(answer):
        answers.write(json.dumps(answer) + "\n")
        answers.flush()

    try:
        serve(Voices(), sys.stdin, write)
    except BrokenPipeError:
        pass
    # Leaves at once, without waiting for the thread that reads stdin.
    os._exit(0)


if __name__ == "__main__":
    main()
