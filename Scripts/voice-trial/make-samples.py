#!/usr/bin/env python3
"""Makes the voice samples for choosing the companion's voice, on an Apple silicon Mac.

Each voice is designed from a written description, so nobody's voice is copied:
  1. Qwen3-TTS VoiceDesign (Apache-2.0) speaks one short line per voice: the seed.
  2. Qwen3-TTS 0.6B Base, the small model the app could ship with, repeats that voice
     for every other line. What the page plays is step 2, so it is what the app would sound like.

Usage: python make-samples.py OUTPUT_FOLDER
Models go where HF_HOME points (about 6.5 GB). Finished clips are kept, so it can be run again.
"""
import gc
import html
import json
import sys
import time
from pathlib import Path

DESIGN = "mlx-community/Qwen3-TTS-12Hz-1.7B-VoiceDesign-bf16"
CLONE = "mlx-community/Qwen3-TTS-12Hz-0.6B-Base-bf16"

# What each voice is like, once for a Chinese seed and once for a Japanese one.
VOICES = [
    ("软糯小猫", {
        "chinese": "二次元动画里的小猫精灵，稚嫩的女孩声线，音调偏高，软糯清甜，带一点鼻音，语速稍慢，咬字清楚，语气天真亲切，句尾轻轻上扬。",
        "japanese": "アニメに出てくる子猫の妖精。幼さの残る高めの女の子の声で、ふんわり甘く、少し鼻にかかっている。話し方はややゆっくりで、はっきり聞き取りやすく、無邪気で親しみやすい。語尾が軽く上がる。",
    }),
    ("神气小猫", {
        "chinese": "二次元动画里有点小骄傲的小猫精灵，清亮的少女声线，音调偏高，干净利落，语速轻快，嘴上不服气，其实很关心人，情绪起伏明显，咬字清楚。",
        "japanese": "アニメに出てくる、ちょっと得意げな子猫の妖精。澄んだ高めの少女の声で、歯切れがよく、テンポは軽快。強がっているけれど本当は優しい。抑揚がはっきりしていて聞き取りやすい。",
    }),
    ("元气小狗", {
        "chinese": "二次元动画里活力满满的小狗精灵，明亮的女孩声线，音调偏高，声音有弹性，语速轻快，总是很开心，笑意明显，咬字清楚，充满鼓励。",
        "japanese": "アニメに出てくる元気いっぱいの子犬の妖精。明るく弾む高めの女の子の声で、テンポは軽快。いつも楽しそうで笑顔が伝わり、はきはきと聞き取りやすく、応援してくれる感じ。",
    }),
    ("温柔小精灵", {
        "chinese": "二次元动画里安静温柔的小精灵，轻柔的少女声线，音调中等偏高，气息柔和，语速舒缓，像睡前讲故事，让人安心，咬字清楚。",
        "japanese": "アニメに出てくる、もの静かで優しい小さな妖精。やわらかな少女の声で、高さは少し高め。息づかいが穏やかで、ゆったりとした話し方。寝る前に絵本を読んでくれるように安心でき、聞き取りやすい。",
    }),
]

SEEDS = {
    "chinese": "你好呀，我是住在书里的小精灵。今天的天气真好，我们找个舒服的地方，一起把这一章读完吧！",
    "japanese": "こんにちは、わたしは本の中に住んでいる小さな妖精だよ。今日はいい天気だね。気持ちのいい場所で、いっしょにこの章を読もう！",
}

LINES = [
    ("中文 · 打招呼", "zh-hello", "chinese", "诶嘿，你回来啦！上次我们读到第十二页，那个公式还没弄懂呢。今天慢慢来，我陪你一起看，好不好？"),
    ("日语 · 打招呼", "ja-hello", "japanese", "おかえり！前は十二ページまで読んだよね。あの式、まだちょっと難しかったかな。今日もゆっくり、いっしょに読もうね！"),
    ("中文 · 讲解", "zh-explain", "chinese", "这一段其实在说：模型不是把答案背下来，而是学会了规律。就像你会骑车以后，换一辆车也能骑。"),
    ("日语 · 讲解", "ja-explain", "japanese", "ここはね、モデルが答えを丸暗記したんじゃなくて、きまりを覚えたって話だよ。自転車に乗れるようになったら、別の自転車にも乗れるのと同じだね。"),
]

# Characters per second of ordinary speech, to notice a clip that stopped early or ran on.
PACE = {"chinese": 4.5, "japanese": 7.0}


def expected(text, language):
    return max(2.0, len(text) / PACE[language])


def tidy(samples):
    """Cuts silence at both ends and brings every clip to the same loudness."""
    import numpy as np
    x = np.asarray(samples, dtype=np.float32).reshape(-1)
    loud = np.flatnonzero(np.abs(x) > 0.01)
    if loud.size == 0:
        return x[:0]
    x = x[max(0, loud[0] - 1200): loud[-1] + 3600]
    x = x * (0.1 / max(1e-6, float(np.sqrt(np.mean(x ** 2)))))
    return x * min(1.0, 0.95 / max(1e-6, float(np.max(np.abs(x)))))


def speak(run, text, language, path, seed):
    """Runs the model until a clip has a plausible length, at most four times."""
    import mlx.core as mx
    import numpy as np
    from scipy.io import wavfile
    note = path.with_suffix(".json")
    if path.exists() and note.exists():
        return json.loads(note.read_text())
    best = None
    for attempt in range(4):
        mx.random.seed(seed + attempt * 1000)
        begin = time.time()
        parts = list(run())
        took = time.time() - begin
        if not parts:
            continue
        rate = parts[0].sample_rate
        x = tidy(np.concatenate([np.array(p.audio, dtype=np.float32).reshape(-1) for p in parts]))
        seconds = len(x) / rate
        off = seconds / expected(text, language)
        distance = abs(np.log(max(off, 1e-3)))
        if seconds > 0 and (best is None or distance < best[0]):
            best = (distance, x, rate, seconds, took, attempt + 1, 0.5 <= off <= 2.0)
        if 0.5 <= off <= 2.0:
            break
    if best is None:
        raise RuntimeError(f"no sound for {path.name}")
    _, x, rate, seconds, took, attempts, ok = best
    wavfile.write(path, rate, (x * 32767).astype(np.int16))
    result = {"seconds": round(seconds, 2), "took": round(took, 2), "attempts": attempts, "length_ok": bool(ok)}
    note.write_text(json.dumps(result))
    print(f"{path.name}: {seconds:.1f} s of sound in {took:.1f} s", flush=True)
    return result


def takes():
    number = 0
    for title, descriptions in VOICES:
        for language, description in descriptions.items():
            number += 1
            yield number, title, language, description


def page(out, results):
    cards = []
    for number, title, language, _ in takes():
        born = "中文设计" if language == "chinese" else "日语设计"
        rows = "".join(
            f'<div class="row"><b>{html.escape(name)}</b><audio controls preload="none" src="clips/{number}-{key}.wav"></audio>'
            f'<p lang="{"zh" if lang == "chinese" else "ja"}">{html.escape(text)}</p></div>'
            for name, key, lang, text in LINES if f"{number}-{key}" in results)
        cards.append(f'<section><h2>{number} 号 · {html.escape(title)}<small>{born}</small></h2>{rows}</section>')
    (out / "试听.html").write_text(f"""<!doctype html><html lang="zh"><meta charset="utf-8">
<meta name="viewport" content="width=device-width"><title>精灵声音试听</title><style>
:root{{color-scheme:light dark}}body{{font:16px/1.6 -apple-system,sans-serif;max-width:860px;margin:32px auto;padding:0 20px}}
section{{border:1px solid #8885;border-radius:14px;padding:8px 20px 14px;margin:18px 0}}h2{{font-size:20px;margin:10px 0}}
small{{font-size:13px;font-weight:400;opacity:.65;margin-left:10px}}.row{{margin:12px 0}}.row b{{font-size:14px;display:block}}
audio{{width:100%;height:36px;margin:4px 0}}p{{margin:0;font-size:14px;opacity:.75}}</style>
<h1>精灵声音试听</h1><p>共 8 个原创声音，台词都一样。先听「打招呼」，留下两三个，再听「讲解」。记住喜欢的号码就行，中文和日语可以选不同的号码。</p>
{''.join(cards)}<script>const a=[...document.querySelectorAll('audio')];
a.forEach(x=>x.onplay=()=>a.forEach(y=>y!==x&&y.pause()))</script></html>""", encoding="utf-8")


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    import mlx.core as mx
    from mlx_audio.tts.utils import load_model
    out = Path(sys.argv[1]).expanduser()
    clips, seeds = out / "clips", out / "seeds"
    clips.mkdir(parents=True, exist_ok=True)
    seeds.mkdir(parents=True, exist_ok=True)

    model = load_model(DESIGN)
    for number, title, language, description in takes():
        speak(lambda: model.generate_voice_design(text=SEEDS[language], instruct=description, language=language),
              SEEDS[language], language, seeds / f"{number}.wav", 100 + number)
    del model
    gc.collect()
    mx.clear_cache()

    results = {}
    model = load_model(CLONE)
    for number, title, language, _ in takes():
        for position, (_, key, spoken, text) in enumerate(LINES):
            results[f"{number}-{key}"] = speak(
                lambda: model.generate(text=text, ref_audio=str(seeds / f"{number}.wav"),
                                       ref_text=SEEDS[language], lang_code=spoken),
                text, spoken, clips / f"{number}-{key}.wav", 200 + number * 10 + position)
    page(out, results)

    sound = sum(r["seconds"] for r in results.values())
    work = sum(r["took"] for r in results.values())
    summary = {
        "clips": len(results), "seconds_of_sound": round(sound, 1),
        "work_per_second_of_sound": round(work / sound, 2),
        "peak_memory_gb": round(mx.get_peak_memory() / 1e9, 1),
        "odd_length": sorted(k for k, r in results.items() if not r["length_ok"]),
    }
    (out / "summary.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2))
    print(json.dumps(summary, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
