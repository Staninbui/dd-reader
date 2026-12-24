#!/bin/bash
# Puts the characters' voices into DD Reader's folder on this Mac, out of the voice trial.
#
#   Scripts/companion-voice/install.sh [voice trial folder] [folder with the samples]
#
# Defaults: ~/dd-voice-trial (made for the listening samples: it holds the Python
# environment and the model) and ~/Downloads (精灵声音试听, 精灵声音试听2, 精灵声音试听3).
# Nothing is downloaded. The files are cloned, so on one APFS disk they take next to no
# extra room, and the trial folder can be deleted afterwards.
# To take the voices out again, delete ~/Library/Application Support/DDReader/Voices.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
trial="${1:-$HOME/dd-voice-trial}"
samples="${2:-$HOME/Downloads}"
dest="${DDREADER_VOICES_DIR:-$HOME/Library/Application Support/DDReader/Voices}"
name="Qwen3-TTS-12Hz-0.6B-Base-bf16"

if [ "$(uname -m)" != "arm64" ]; then
  echo "这些声音需要 Apple 芯片的 Mac。" >&2
  exit 69
fi
model=""
for snapshot in "$trial"/models/hub/models--mlx-community--"$name"/snapshots/*/; do
  if [ -e "$snapshot/config.json" ] && [ -d "$snapshot/speech_tokenizer" ]; then model="$snapshot"; fi
done
if [ -z "$model" ]; then
  echo "在 $trial/models 里没找到声音模型 $name。" >&2
  exit 66
fi
if [ ! -x "$trial/venv/bin/python" ]; then
  echo "在 $trial/venv 里没找到 Python 环境。" >&2
  exit 66
fi

mkdir -p "$(dirname "$dest")"
new="$(mktemp -d "$(dirname "$dest")/Voices.new.XXXXXX")"
trap 'rm -rf "$new"' EXIT
mkdir -p "$new/seeds" "$new/model"
cp "$here/voice_helper.py" "$here/voices.json" "$new/"

# Batch 1 holds seeds 1 to 8, batch 2 holds 9 to 24, batch 3 holds 25 to 40.
for file in $(grep -o '[0-9]*\.wav' "$new/voices.json" | sort -un); do
  number="${file%.wav}"
  if [ "$number" -le 8 ]; then folder="精灵声音试听"
  elif [ "$number" -le 24 ]; then folder="精灵声音试听2"
  else folder="精灵声音试听3"; fi
  if [ -f "$samples/$folder/seeds/$file" ]; then
    cp "$samples/$folder/seeds/$file" "$new/seeds/"
  elif [ -f "$dest/seeds/$file" ]; then
    cp "$dest/seeds/$file" "$new/seeds/"
  else
    echo "找不到 $number 号声音：$samples/$folder/seeds/$file" >&2
    exit 66
  fi
done

echo "复制模型和 Python 环境…"
cp -cRL "$model" "$new/model/$name"
cp -cR "$trial/venv" "$new/venv"
# Lines made earlier with the same voices are kept.
if [ -d "$dest/kept" ]; then cp -R "$dest/kept" "$new/kept"; fi

echo "提前生成常用的招呼…"
PYTHONDONTWRITEBYTECODE=1 "$new/venv/bin/python" "$new/voice_helper.py" --prepare

old=""
if [ -e "$dest" ]; then old="$dest.old.$$"; mv "$dest" "$old"; fi
mv "$new" "$dest"
trap - EXIT
if [ -n "$old" ]; then rm -rf "$old"; fi
echo "装好了：$dest"
du -sh "$dest" | cut -f1
