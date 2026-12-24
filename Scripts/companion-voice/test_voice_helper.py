"""python test_voice_helper.py  (needs mlx, numpy and scipy; no model is loaded)"""
import base64
import json
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from types import SimpleNamespace

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).parent))
import numpy as np
import voice_helper as v

BOOK = Path(__file__).parent / "voices.json"


class FakeModel:
    """Hums half a second of silence and then as much sound as the words need, in pieces."""
    def __init__(self, silent_times=0, pause=0.0):
        self.silent_times, self.pause, self.calls = silent_times, pause, []

    def generate(self, text, ref_audio, ref_text, lang_code, max_tokens, stream, streaming_interval):
        self.calls.append((text, ref_text, lang_code, max_tokens))
        if self.silent_times:
            self.silent_times -= 1
            yield SimpleNamespace(audio=np.zeros(4000, dtype=np.float32))
            return
        seconds = len(text) / (4.5 if lang_code == "chinese" else 7)
        t = np.arange(int(seconds * v.RATE)) / v.RATE
        x = np.concatenate([np.zeros(v.RATE // 2), 0.2 * np.sin(2 * np.pi * 180 * t)]).astype(np.float32)
        for start in range(0, len(x), 15360):
            time.sleep(self.pause)
            yield SimpleNamespace(audio=x[start:start + 15360])


class VoiceHelperTests(unittest.TestCase):
    def setUp(self):
        self.folder = Path(tempfile.mkdtemp())
        (self.folder / "voices.json").write_text(BOOK.read_text())
        (self.folder / "seeds").mkdir()
        tone = 0.1 * np.sin(2 * np.pi * 150 * np.arange(v.RATE * 3) / v.RATE)
        for languages in json.loads(BOOK.read_text()).values():
            for language in ("zh", "ja"):
                v.write_wav(self.folder / "seeds" / languages[language]["seed"], tone)

    def voices(self, **options):
        self.model = FakeModel(**options)
        return v.Voices(self.folder, load=lambda: self.model)

    def test_every_character_has_both_languages(self):
        book = json.loads(BOOK.read_text())
        self.assertEqual(set(book), {"cat", "dog", "ella", "ellie", "turing", "yuanbao", "doctor"})
        for languages in book.values():
            for language in ("zh", "ja"):
                self.assertTrue(languages[language]["text"])
                self.assertEqual(len(languages[language]["keep"]), 2)

    def test_marks_and_emoji_are_not_read(self):
        self.assertEqual(v.clean("**重点**：看`分母`喵🐱\n再看分子"), "重点：看分母喵。再看分子")

    def test_long_lines_are_split_where_sentences_end(self):
        line = "第一句话说完了。" * 20
        parts = v.pieces(line, "zh")
        self.assertEqual("".join(parts), line)
        self.assertGreater(len(parts), 1)
        self.assertTrue(all(len(p) <= 60 and p.endswith("。") for p in parts))
        self.assertEqual(v.pieces("……", "zh"), [])

    def test_a_line_loses_its_leading_silence_and_nothing_else(self):
        text = "模型学会了规律。"
        x = np.concatenate(list(self.voices().say("dog", "zh", text)))
        self.assertAlmostEqual(len(x) / v.RATE, len(text) / 4.5, delta=0.1)
        self.assertLessEqual(np.abs(x).max(), 1)

    def test_a_silent_try_is_made_again(self):
        x = np.concatenate(list(self.voices(silent_times=3).say("cat", "ja", "今日もいっしょに読もう。")))
        self.assertGreater(len(x), v.RATE)
        self.assertEqual(len(self.model.calls), 4)
        with self.assertRaises(RuntimeError):
            list(self.voices(silent_times=99).say("cat", "ja", "今日もいっしょに読もう。"))

    def test_the_robot_effect_is_the_same_in_pieces(self):
        rng = np.random.default_rng(1)
        t = np.arange(v.RATE * 2) / v.RATE
        x = (0.2 * np.sin(2 * np.pi * 120 * t) + 0.01 * rng.standard_normal(len(t))).astype(np.float32)
        whole = v.Robot(150, 0.6)
        a = whole.feed(x, last=True)
        parts, effect = [], v.Robot(150, 0.6)
        for start in range(0, len(x), 5000):
            parts.append(effect.feed(x[start:start + 5000]))
        parts.append(effect.feed(x[:0], last=True))
        b = np.concatenate(parts)
        self.assertEqual(len(a), len(b))
        self.assertGreater(np.corrcoef(a, b)[0, 1], 0.99)
        # No click where two pieces meet.
        self.assertLess(np.abs(np.diff(b)).max(), 1.3 * np.abs(np.diff(a)).max())

    def test_kept_lines_are_made_once(self):
        voices = self.voices()
        voices.prepare()
        made = len(self.model.calls)
        self.assertEqual(len(list((self.folder / "kept").glob("*.wav"))), 28)
        line = voices.entry("ella", "zh")["keep"][0]
        self.assertGreater(len(next(voices.say("ella", "zh", line))), v.RATE)
        self.assertEqual(len(self.model.calls), made)

    def serve(self, requests, voices, **options):
        answers = []
        v.serve(voices, requests, answers.append, **options)
        return answers

    def test_requests_are_answered_in_pieces(self):
        voices = self.voices()

        def requests():
            yield json.dumps({"warm": True})
            yield "not json"
            yield json.dumps({"id": 1, "voice": "turing", "language": "zh", "text": "哔，解析完成。这一页的要点有两个，都在第二段里。"})
            yield json.dumps({"id": 2, "voice": "nobody", "language": "zh", "text": "好"})
            yield json.dumps({"id": 3, "voice": "dog", "language": "ja", "text": "すごいわん！"})
            time.sleep(4)
        answers = self.serve(requests(), voices)
        self.assertEqual(answers[0], {"ready": True})
        of = lambda n: [a for a in answers if a.get("id") == n]
        self.assertGreater(len(base64.b64decode(of(1)[0]["pcm"])), 10000)
        self.assertTrue(of(1)[-1]["done"])
        self.assertIn("error", of(2)[0])
        self.assertTrue(of(3)[-1]["done"])

    def test_cancelling_stops_the_line(self):
        voices = self.voices(pause=0.05)

        def requests():
            yield json.dumps({"id": 1, "voice": "dog", "language": "zh", "text": "很长的一句话，" * 30})
            time.sleep(0.4)
            yield json.dumps({"cancel": 1})
            yield json.dumps({"id": 2, "voice": "dog", "language": "zh", "text": "好的，继续。"})
            time.sleep(1)
        answers = self.serve(requests(), voices)
        done = [a for a in answers if a.get("done")]
        self.assertEqual([a["id"] for a in done], [1, 2])
        self.assertLess(done[0]["seconds"], 20)

    def test_it_ends_when_nobody_asks(self):
        gate = threading.Event()

        def requests():
            gate.wait()
            yield ""
        begin = time.time()
        self.serve(requests(), self.voices(), idle=0.2)
        gate.set()
        self.assertLess(time.time() - begin, 2)


if __name__ == "__main__":
    unittest.main()
