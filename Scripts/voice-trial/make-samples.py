#!/usr/bin/env python3
"""Makes the voice samples for choosing the companion's voice, on an Apple silicon Mac.

Each voice is designed from a written description, so nobody's voice is copied:
  1. Qwen3-TTS VoiceDesign (Apache-2.0) speaks one short line per voice: the seed.
  2. Qwen3-TTS 0.6B Base, the small model the app could ship with, repeats that voice
     for every other line. What the page plays is step 2, so it is what the app would sound like.

Usage: python make-samples.py OUTPUT_FOLDER [--batch 1|2|3]
Batch 1 has the cat, the dog and Ella; batch 2 has Ellie, Turing, Yuanbao and the elephant
doctor, two voices each. In batch 1 a voice designed in Japanese could not be understood in
Chinese, so from batch 2 on each voice speaks only the language it was designed in.
Batch 3 replaces the cat, the dog, Turing and Yuanbao; Turing also gets a robot effect.
Models go where HF_HOME points (about 6.5 GB). Finished clips are kept, so it can be run again.
"""
import argparse
import gc
import html
import json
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

# Batch 2: (character, what sets this one apart, its language, description).
CAST = [
    ("艾莉", "清亮", "chinese", "二次元动画里的元气班长，明亮清脆的少女声线，音调偏高，语速轻快，咬字利落，讲到重点时语气会加强，总是带着笑意给人鼓劲。"),
    ("艾莉", "清亮", "japanese", "アニメに出てくる元気な学級委員長。明るく澄んだ少女の声で、少し高め。テンポがよく、はきはきと聞き取りやすい。大事なところは力をこめて話し、いつも笑顔で応援してくれる。"),
    ("艾莉", "活泼", "chinese", "二次元动画里活泼爽朗的校园女孩，声音有弹性，略带一点沙沙的质感，音调中等偏高，语速快，情绪饱满，咬字清楚，像在课间招呼朋友。"),
    ("艾莉", "活泼", "japanese", "アニメに出てくる、快活でさっぱりした学校の女の子。弾むような声で、ほんの少しハスキー。高さはやや高め、テンポは速く、感情豊か。はっきり聞き取りやすく、休み時間に友だちに話しかけるような感じ。"),
    ("图灵", "认真", "chinese", "动画里的小机器人，中性的童声，音调中等，语气平稳认真，一字一顿，节奏均匀，像在汇报结果，带一点可爱的机械感，咬字非常清楚。"),
    ("图灵", "认真", "japanese", "アニメに出てくる小さなロボット。中性的な子どもの声で、高さは中くらい。落ち着いてまじめな口調で、一語ずつ均等なリズムで結果を報告するように話す。かわいらしい機械っぽさがあり、とても聞き取りやすい。"),
    ("图灵", "好奇", "chinese", "动画里充满好奇心的小机器人，中性声线，音调略高，声音干净明亮，语调有些平直，句尾偶尔轻轻上扬，像在认真观察人类，咬字清楚。"),
    ("图灵", "好奇", "japanese", "アニメに出てくる好奇心いっぱいの小さなロボット。中性的な声で少し高め。クリアで明るく、抑揚はやや平ら。文の終わりがときどき軽く上がり、人間を熱心に観察しているような話し方。聞き取りやすい。"),
    ("元宝", "软绵绵", "chinese", "动画里慢悠悠的熊猫，圆润柔软的声线，音调中等，语速很慢，懒洋洋的，像刚睡醒，带着憨憨的笑意，让人放松，咬字清楚。"),
    ("元宝", "软绵绵", "japanese", "アニメに出てくるのんびり屋のパンダ。丸くてやわらかい声で、高さは中くらい。とてもゆっくり、寝起きのようにおっとりと話し、ほんわかした笑みがある。聞いているとほっとして、聞き取りやすい。"),
    ("元宝", "憨厚", "chinese", "动画里憨厚的胖熊猫，声音偏低，厚实温暖，语速慢，不慌不忙，说话像在嚼东西一样满足，亲切踏实，咬字清楚。"),
    ("元宝", "憨厚", "japanese", "アニメに出てくる、おおらかなふっくらパンダ。やや低めで厚みのある温かい声。ゆっくりあわてず、おいしいものを食べた後のように満足そうに話す。親しみやすく安心でき、聞き取りやすい。"),
    ("大象博士", "慈祥", "chinese", "动画里慈祥的老教授，年长的男性声线，声音低沉温厚，略带沙哑，语速偏慢，娓娓道来，偶尔带着笑意，像爷爷给孩子讲道理，咬字清楚。"),
    ("大象博士", "慈祥", "japanese", "アニメに出てくる優しい老教授。年配の男性の声で、低く温かみがあり、少ししゃがれている。ゆっくりと語り聞かせるように話し、ときどき笑みがこぼれる。おじいさんが孫に教えるような感じで、聞き取りやすい。"),
    ("大象博士", "风趣", "chinese", "动画里风趣的老学者，年长的男性声线，音调中等，精神矍铄，抑扬顿挫，讲到得意处会放慢，带一点俏皮，咬字清楚有力。"),
    ("大象博士", "风趣", "japanese", "アニメに出てくる、ユーモアのある老学者。年配の男性の声で、高さは中くらい。元気で抑揚に富み、得意な話になると少しもったいぶってゆっくりになる。茶目っ気があり、はっきり力強く聞き取りやすい。"),
]
CAST_SEEDS = {
    "艾莉": {"chinese": "早上好！我是艾莉。今天的阅读计划已经写好啦，我们先看目录，再一章一章地读下去，加油！",
           "japanese": "おはよう！エリーだよ。今日の読書計画はもうできてるんだ。まず目次を見て、一章ずつ進めていこうね！"},
    "图灵": {"chinese": "你好，我是图灵。阅读模式已经打开。今天的目标是读完这一章，我会一直在旁边记录进度。",
           "japanese": "こんにちは、チューリングです。読書モードを開始しました。今日の目標はこの章を読み終えること。となりで進み具合を記録します。"},
    "元宝": {"chinese": "你来啦。我是元宝，刚刚吃饱。今天不用着急，我们找个舒服的地方坐下，慢慢地看书吧。",
           "japanese": "やあ、来たねぇ。ユアンバオだよぉ。おなかもいっぱいだし、今日はあわてないで、のんびり本を読もうねぇ。"},
    "大象博士": {"chinese": "欢迎欢迎，老夫是大象博士。读书就像走远路，一步一步走稳了，再难的地方也能走过去。",
             "japanese": "よく来たのう。わしがゾウ博士じゃ。読書は長い旅のようなもの。一歩ずつ進めば、難しいところも越えられるのじゃよ。"},
}
CAST_LINES = {
    "艾莉": [("打招呼", "zh-hello", "chinese", "你来啦！昨天读到第十二页，今天的任务是把第三章看完。准备好了吗？冲呀！"),
           ("讲解", "zh-explain", "chinese", "划重点！这一段其实在说：模型不是把答案背下来，而是学会了规律。记到笔记里吧。"),
           ("打招呼", "ja-hello", "japanese", "来たねっ！昨日は十二ページまで読んだから、今日は第三章を読みきっちゃおう。準備はいい？"),
           ("讲解", "ja-explain", "japanese", "ここ重要だよっ！モデルは答えを丸暗記したんじゃなくて、きまりを覚えたってこと。メモしよっ！")],
    "图灵": [("打招呼", "zh-hello", "chinese", "哔，欢迎回来。上次读到第十二页。今天预计还有八页，建议每二十分钟休息一次。"),
           ("讲解", "zh-explain", "chinese", "哔，解析完成。这一段的意思是：模型不是把答案背下来，而是学会了规律。要点只有一个。"),
           ("打招呼", "ja-hello", "japanese", "ピピッ、おかえりなさい。前回は十二ページまで。残りは八ページデス。二十分ごとの休憩がおすすめデス。"),
           ("讲解", "ja-explain", "japanese", "ピピッ、解析完了。モデルは答えを丸暗記したのではなく、きまりを覚えた、という意味デス。")],
    "元宝": [("打招呼", "zh-hello", "chinese", "嗯，你回来啦。上次读到第十二页，对吧。不急嘛，先喝口水，我们慢慢看。"),
           ("讲解", "zh-explain", "chinese", "嗯，这一段其实在说：模型不是把答案背下来，而是学会了规律。就像会啃竹子，换一根也会啃。"),
           ("打招呼", "ja-hello", "japanese", "んー、おかえりぃ。前は十二ページまで読んだんだよねぇ。あわてなくていいよぉ、お水を飲んで、ゆっくり読もうねぇ。"),
           ("讲解", "ja-explain", "japanese", "んー、モデルは答えを丸暗記したんじゃなくて、きまりを覚えたんだよぉ。竹が変わっても、ちゃんと食べられるのと同じだねぇ。")],
    "大象博士": [("打招呼", "zh-hello", "chinese", "咳咳，你来啦。老夫记得，上次我们读到第十二页，那个公式还没弄懂。来，今天接着讲。"),
             ("讲解", "zh-explain", "chinese", "咳咳，依老夫看，这一段是说：模型不是把答案背下来，而是学会了规律。背书易，明理难哪。"),
             ("打招呼", "ja-hello", "japanese", "おっほん、よく来たのう。前は十二ページまで読んで、あの式がまだじゃったな。どれ、今日は続きを話そう。"),
             ("讲解", "ja-explain", "japanese", "おっほん。つまりじゃな、モデルは答えを丸暗記したのではなく、きまりを覚えたのじゃ。覚えるより、わかるほうが大切なのじゃよ。")],
}
FIRST_OF_BATCH_2 = 9

# Batch 3: the four voices to make again. All are original; none imitates a known character or actor.
CAST_3 = [
    ("味增", "圆润憨厚", "chinese", "动画里圆滚滚的猫型小伙伴，中性的声线，不分男女，声音圆润厚实，带一点沙沙的鼻音，音调中等，不甜不嗲。语气憨厚可靠，有点滑稽，像总能想出办法的老朋友，咬字清楚。"),
    ("味增", "圆润憨厚", "japanese", "アニメに出てくる、まんまるな猫の相棒。男女どちらともいえない中性的な声で、丸く厚みがあり、少しだけハスキーで鼻にかかっている。高さは中くらいで、甘ったるくない。おおらかで頼もしく、どこかコミカル。困ったときに必ず助けてくれる古い友だちのようで、聞き取りやすい。"),
    ("味增", "开朗沙哑", "chinese", "动画里爽朗的胖猫，中性偏低的声线，明显有些沙哑，声音有弹性，语速中等，情绪起伏大，爱逗人笑又很讲义气，绝对不是可爱的小女孩声音，咬字清楚。"),
    ("味增", "开朗沙哑", "japanese", "アニメに出てくる、ほがらかでふっくらした猫。中性的でやや低め、はっきりとハスキーな声。弾力があり、テンポは中くらい、抑揚が大きい。冗談好きで義理堅い。かわいい女の子の声ではない。聞き取りやすい。"),
    ("旺财", "稳重青年", "chinese", "成年男性的声音，二十多岁，音调中等偏低，声音干净厚实，语速不快不慢，语气诚恳老实，稳重可靠，像一直守在身边的忠诚伙伴，咬字清楚。"),
    ("旺财", "稳重青年", "japanese", "成人男性の声、二十代後半。やや低めで、澄んだ厚みのある声。落ち着いたテンポで、誠実でまじめ。いつもそばで守ってくれる忠実な相棒のように頼もしく、聞き取りやすい。"),
    ("旺财", "憨厚大叔", "chinese", "成年男性的声音，四十岁左右，低沉温暖，胸腔共鸣明显，语速稍慢，话不多但句句实在，憨厚忠诚，让人安心，咬字清楚。"),
    ("旺财", "憨厚大叔", "japanese", "成人男性の声、四十歳くらい。低く温かく、胸に響く声。ややゆっくりで、口数は少ないが一言一言に実がある。朴訥で忠義に厚く、安心感があり、聞き取りやすい。"),
    ("图灵", "少年机器人", "chinese", "年轻男性的声音，音调中等，声音干净，情绪很少，语调平直，每个字时长均匀，一字一顿，像机器在朗读报告，咬字极其清楚，不撒娇，不带笑意。"),
    ("图灵", "少年机器人", "japanese", "若い男性の声。高さは中くらいで、クリア。感情は少なく、抑揚は平ら。一音ずつ均等な長さで、機械が報告書を読み上げるように話す。非常に聞き取りやすく、甘えた感じや笑いは含まない。"),
    ("图灵", "低沉机器人", "chinese", "成年男性的声音，低沉平稳，几乎没有情绪起伏，语速均匀偏慢，停顿规整，像大型计算机的语音播报，咬字极其清楚。"),
    ("图灵", "低沉机器人", "japanese", "成人男性の声。低く安定していて、感情の起伏はほとんどない。均一でややゆっくりしたテンポ、規則正しい間。大型コンピューターの音声案内のようで、非常に聞き取りやすい。"),
    ("元宝", "慵懒扎实", "chinese", "成年男性的声音，三十岁左右，低沉厚实，懒洋洋的，语速很慢，尾音松松地拖一点，但底气很足，听着踏实，像吃饱了靠着树晒太阳，咬字清楚。"),
    ("元宝", "慵懒扎实", "japanese", "成人男性の声、三十歳くらい。低く厚みがあり、けだるげ。とてもゆっくりで、語尾が少しだけゆるく伸びるが、声の芯はしっかりしている。お腹いっぱいで木にもたれて日なたぼっこしているような安心感。聞き取りやすい。"),
    ("元宝", "松弛温厚", "chinese", "成年男性的声音，中低音，松弛温厚，带一点刚睡醒的沙哑，不慌不忙，偶尔轻轻笑一下，像什么都见过的老实朋友，沉得住气，咬字清楚。"),
    ("元宝", "松弛温厚", "japanese", "成人男性の声、中低音。力が抜けていて温厚、寝起きのような少しかすれた響き。あわてず騒がず、ときどきふっと笑う。何でも見てきた実直な友人のようにどっしりしている。聞き取りやすい。"),
]
FIRST_OF_BATCH_3 = 25
CAST_SEEDS["味增"] = {
    "chinese": "哟，你来啦！我是味增。别担心，有不懂的地方就交给我，我们一起想办法，总能弄明白的。",
    "japanese": "やあ、来たね。ぼくはみそ。わからないところがあっても大丈夫。いっしょに考えれば、きっと何とかなるよ。"}
CAST_SEEDS["旺财"] = {
    "chinese": "你好，我是旺财。你安心看书，我就在旁边守着。哪里累了就歇一会儿，我一直都在。",
    "japanese": "こんにちは、ワンツァイです。安心して本を読んでください。ぼくはずっとそばにいます。疲れたら、少し休みましょう。"}
CAST_LINES["味增"] = [
    ("打招呼", "zh-hello", "chinese", "哟，你回来啦！上次读到第十二页，那个公式还没弄懂吧？别急，我来帮你想办法喵。"),
    ("讲解", "zh-explain", "chinese", "这一段其实在说：模型不是把答案背下来，而是学会了规律。就像你会骑车以后，换一辆车也能骑喵。"),
    ("打招呼", "ja-hello", "japanese", "やあ、おかえり！前は十二ページまで読んだよね。あの式、まだ難しい？大丈夫、ぼくが手伝うにゃ。"),
    ("讲解", "ja-explain", "japanese", "つまりね、モデルは答えを丸暗記したんじゃなくて、きまりを覚えたんだ。自転車に乗れたら、別の自転車にも乗れるのと同じにゃ。")]
CAST_LINES["旺财"] = [
    ("打招呼", "zh-hello", "chinese", "你回来了。上次读到第十二页，我都记着呢。今天也不用赶，我陪你一页一页看完汪。"),
    ("讲解", "zh-explain", "chinese", "这一段是说：模型不是把答案背下来，而是学会了规律。你刚才已经想到这一步了，很扎实汪。"),
    ("打招呼", "ja-hello", "japanese", "おかえり。前は十二ページまで読んだね、ちゃんと覚えているよ。今日もあわてずに、一ページずつ読んでいこうわん。"),
    ("讲解", "ja-explain", "japanese", "ここは、モデルが答えを丸暗記したのではなく、きまりを覚えた、という話だ。君はもうそこまで考えられている。立派だわん。")]
# Turing's effect: (pitch of the machine voice in Hz, how much of it is mixed in).
ROBOT = {"少年机器人": (150, 0.6), "低沉机器人": (95, 0.75)}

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


def robot(x, rate, pitch, amount):
    """A machine voice: every frame is rebuilt with its phases at zero, which holds the voice
    on one pitch. The untouched consonants above 3 kHz stay in, so words remain clear."""
    import numpy as np
    from scipy.signal import butter, sosfiltfilt
    size, hop = 1024, max(1, round(rate / pitch))
    window = np.hanning(size)
    padded = np.concatenate([np.zeros(size), x, np.zeros(size * 2)])
    out, weight = np.zeros(len(padded)), np.zeros(len(padded))
    for start in range(0, len(padded) - size, hop):
        spectrum = np.abs(np.fft.rfft(padded[start:start + size] * window))
        out[start:start + size] += np.fft.fftshift(np.fft.irfft(spectrum, size)) * window
        weight[start:start + size] += window ** 2
    wet = (out / np.maximum(weight, 0.1))[size:size + len(x)]
    wet *= np.sqrt(np.mean(x ** 2)) / max(1e-6, np.sqrt(np.mean(wet ** 2)))
    crisp = sosfiltfilt(butter(4, 3000, "high", fs=rate, output="sos"), x)
    mixed = amount * wet + (1 - amount) * x + amount * 0.8 * crisp
    # A very short echo gives it a metal case.
    delay = int(0.007 * rate)
    mixed[delay:] += 0.3 * mixed[:-delay].copy()
    return mixed.astype(np.float32)


def speak(run, text, language, path, seed, effect=None):
    """Runs the model until a clip has a plausible length: four times, or more if it gives no sound."""
    import mlx.core as mx
    import numpy as np
    from scipy.io import wavfile
    note = path.with_suffix(".json")
    if path.exists() and note.exists():
        return json.loads(note.read_text())
    best = None
    for attempt in range(16):
        if attempt >= 4 and best is not None:
            break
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
    if effect:
        dry = path.parent.parent / "dry"
        dry.mkdir(exist_ok=True)
        wavfile.write(dry / path.name, rate, (x * 32767).astype(np.int16))
        x = tidy(robot(x, rate, *effect))
    wavfile.write(path, rate, (x * 32767).astype(np.int16))
    result = {"seconds": round(seconds, 2), "took": round(took, 2), "attempts": attempts, "length_ok": bool(ok)}
    note.write_text(json.dumps(result))
    print(f"{path.name}: {seconds:.1f} s of sound in {took:.1f} s", flush=True)
    return result


def takes(batch):
    """Every voice: number, title, a word on it, its language, description, seed text, lines."""
    if batch > 1:
        cast, first = (CAST, FIRST_OF_BATCH_2) if batch == 2 else (CAST_3, FIRST_OF_BATCH_3)
        for number, (name, kind, language, description) in enumerate(cast, first):
            spoken = "中文" if language == "chinese" else "日语"
            yield (number, name, f"{spoken} · {kind}", language, description, CAST_SEEDS[name][language],
                   [line for line in CAST_LINES[name] if line[2] == language])
        return
    number = 0
    for title, descriptions in VOICES:
        for language, description in descriptions.items():
            number += 1
            yield number, title, "中文设计" if language == "chinese" else "日语设计", language, description, SEEDS[language], LINES


INTRO = {
    1: "共 8 个原创声音，台词都一样。先听「打招呼」，留下两三个，再听「讲解」。记住喜欢的号码就行，中文和日语可以选不同的号码。",
    2: "四个新角色，每个有两种中文声音和两种日语声音，都是原创的。每个角色记下一个中文号码、一个日语号码就行。",
    3: "重做的四个角色，每个有两种中文声音和两种日语声音，都是原创的。单数是中文，双数是日语。图灵加了机器人效果。",
}


def page(out, results, batch):
    cards = []
    for number, title, note, _, _, _, lines in takes(batch):
        rows = "".join(
            f'<div class="row"><b>{html.escape(name)}</b><audio controls preload="none" src="clips/{number}-{key}.wav"></audio>'
            f'<p lang="{"zh" if lang == "chinese" else "ja"}">{html.escape(text)}</p></div>'
            for name, key, lang, text in lines if f"{number}-{key}" in results)
        cards.append(f'<section><h2>{number} 号 · {html.escape(title)}<small>{html.escape(note)}</small></h2>{rows}</section>')
    (out / "试听.html").write_text(f"""<!doctype html><html lang="zh"><meta charset="utf-8">
<meta name="viewport" content="width=device-width"><title>精灵声音试听</title><style>
:root{{color-scheme:light dark}}body{{font:16px/1.6 -apple-system,sans-serif;max-width:860px;margin:32px auto;padding:0 20px}}
section{{border:1px solid #8885;border-radius:14px;padding:8px 20px 14px;margin:18px 0}}h2{{font-size:20px;margin:10px 0}}
small{{font-size:13px;font-weight:400;opacity:.65;margin-left:10px}}.row{{margin:12px 0}}.row b{{font-size:14px;display:block}}
audio{{width:100%;height:36px;margin:4px 0}}p{{margin:0;font-size:14px;opacity:.75}}</style>
<h1>精灵声音试听</h1><p>{INTRO[batch]}</p>
{''.join(cards)}<script>const a=[...document.querySelectorAll('audio')];
a.forEach(x=>x.onplay=()=>a.forEach(y=>y!==x&&y.pause()))</script></html>""", encoding="utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("output")
    parser.add_argument("--batch", type=int, choices=(1, 2, 3), default=1)
    args = parser.parse_args()
    import mlx.core as mx
    from mlx_audio.tts.utils import load_model
    out = Path(args.output).expanduser()
    clips, seeds = out / "clips", out / "seeds"
    clips.mkdir(parents=True, exist_ok=True)
    seeds.mkdir(parents=True, exist_ok=True)

    model = load_model(DESIGN)
    for number, _, _, language, description, seed, _ in takes(args.batch):
        speak(lambda: model.generate_voice_design(text=seed, instruct=description, language=language),
              seed, language, seeds / f"{number}.wav", 100 + number)
    del model
    gc.collect()
    mx.clear_cache()

    results = {}
    model = load_model(CLONE)
    for number, _, note, language, _, seed, lines in takes(args.batch):
        effect = ROBOT.get(note.split(" · ")[-1])
        for position, (_, key, spoken, text) in enumerate(lines):
            results[f"{number}-{key}"] = speak(
                lambda: model.generate(text=text, ref_audio=str(seeds / f"{number}.wav"),
                                       ref_text=seed, lang_code=spoken),
                text, spoken, clips / f"{number}-{key}.wav", 200 + number * 10 + position, effect)
    page(out, results, args.batch)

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
