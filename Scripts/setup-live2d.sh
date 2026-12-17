#!/bin/bash
# Installs the Live2D companion prototype on this Mac.
#
#   Scripts/setup-live2d.sh <unzipped Cubism SDK for Web folder> [model …]
#
# Download "Cubism SDK for Web" from https://www.live2d.com/en/sdk/download/web/
# yourself and accept its license there. This script copies Cubism Core, the
# framework's shaders and the chosen sample models into DD Reader's Live2D
# folder, and bundles the companion page with the framework source. Nothing
# from the SDK is written into this repository.
#
# Models default to the three sample girls: Hiyori, Mao, Haru. Name others to
# copy them instead, or "all" for every sample model.
# Needs Node.js (for npx esbuild).
set -euo pipefail

if [ $# -lt 1 ]; then
  sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'
  exit 64
fi

sdk="$(cd "$1" && pwd)"
shift
repo="$(cd "$(dirname "$0")/.." && pwd)"
dest="${DDREADER_LIVE2D_DIR:-$HOME/Library/Application Support/DDReader/Live2D}"

core="$sdk/Core/live2dcubismcore.min.js"
framework="$sdk/Framework/src"
shaders="$sdk/Framework/Shaders/WebGL"
resources="$sdk/Samples/Resources"
for need in "$core" "$framework" "$shaders" "$resources"; do
  if [ ! -e "$need" ]; then
    echo "找不到 $need" >&2
    echo "请传入解压后的 Cubism SDK for Web 文件夹（里面应有 Core、Framework、Samples）。" >&2
    exit 66
  fi
done
if ! command -v npx >/dev/null 2>&1; then
  echo "需要 Node.js（npx）来打包网页部分：brew install node" >&2
  exit 69
fi

models=("$@")
if [ ${#models[@]} -eq 0 ]; then
  models=(Hiyori Mao Haru)
elif [ "${models[0]}" = "all" ]; then
  models=()
  for dir in "$resources"/*/; do
    name="$(basename "$dir")"
    if ls "$dir"*.model3.json >/dev/null 2>&1; then models+=("$name"); fi
  done
  if [ ${#models[@]} -eq 0 ]; then
    echo "SDK 的 Samples/Resources 里没有找到模型" >&2
    exit 66
  fi
fi

mkdir -p "$dest/runtime/shaders" "$dest/models"
cp "$core" "$dest/runtime/"
cp "$shaders"/* "$dest/runtime/shaders/"
cp "$repo/Scripts/live2d/index.html" "$dest/runtime/index.html"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cat > "$work/tsconfig.json" <<JSON
{ "compilerOptions": { "baseUrl": ".", "paths": { "@framework/*": ["$framework/*"] }, "target": "es2020" } }
JSON
npx --yes esbuild@0.25.10 "$repo/Scripts/live2d/companion.ts" \
  --bundle --format=iife --target=safari16 --minify \
  --tsconfig="$work/tsconfig.json" --outfile="$dest/runtime/companion.js"

for name in "${models[@]}"; do
  if [ ! -d "$resources/$name" ]; then
    echo "跳过 $name：SDK 里没有这个示例模型" >&2
    continue
  fi
  rm -rf "$dest/models/$name"
  cp -R "$resources/$name" "$dest/models/$name"
  echo "已复制模型 $name"
done

version="$(basename "$sdk")"
printf '{"sdk":"%s","installedAt":"%s"}\n' "$version" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$dest/runtime/install.json"
echo "装好了：$dest"
echo "在 DD Reader 的「精灵」菜单里选「显示或隐藏精灵（Live2D 原型）」（⌘⇧J）。"
