#!/usr/bin/env bash
# 下载不入 git 的 3 个 Release 大文件，按 checksums.sha256 校验后放到约定位置。
# 用法: ./fetch-assets.sh [--force]
# 可覆盖环境变量: WD_REPO / WD_TAG / WD_RELEASE_BASE
set -euo pipefail

REPO="${WD_REPO:-Bryce-queen/steamdeck-wetype-voice-kit}"
TAG="${WD_TAG:-v1.0}"
BASE="${WD_RELEASE_BASE:-https://github.com/$REPO/releases/download/$TAG}"
KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

FORCE=0
case "${1:-}" in
  --force|-f) FORCE=1 ;;
  "" ) ;;
  -h|--help) sed -n '2,6p' "$0"; exit 0 ;;
  *) echo "未知参数: $1（用法: ./fetch-assets.sh [--force]）" >&2; exit 2 ;;
esac

cd "$KIT_DIR"
[ -f checksums.sha256 ] || { echo "缺 checksums.sha256，是否在仓库根目录运行？" >&2; exit 1; }
command -v curl >/dev/null 2>&1 || { echo "缺 curl" >&2; exit 1; }

# "Release 资产名|仓库内落盘位置"
ASSETS=(
  "payload.tar.gz|payload.tar.gz"
  "vinput-model-x-asr-zh-en-punct-int8.tar.gz|assets/vinput-model-x-asr-zh-en-punct-int8.tar.gz"
  "waterdrop-installer.tar.gz|assets/waterdrop-installer.tar.gz"
)

sha_of() { sha256sum -- "$1" | awk '{print $1}'; }
expected_of() { awk -v p="$1" '$2 == p { print $1 }' checksums.sha256; }

for item in "${ASSETS[@]}"; do
  name="${item%%|*}"
  dest="${item#*|}"
  want="$(expected_of "$dest")"
  [ -n "$want" ] || { echo "checksums.sha256 里没有 $dest 的记录，停止" >&2; exit 1; }

  if [ -f "$dest" ] && [ "$FORCE" -eq 0 ]; then
    have="$(sha_of "$dest")"
    if [ "$have" = "$want" ]; then
      echo "已就位，跳过: $dest"
      continue
    fi
    echo "现有 $dest 校验不符，重新下载…"
  fi

  mkdir -p "$(dirname -- "$dest")"
  tmp="$dest.part"
  echo "下载 $name → $dest"
  curl -fL --retry 3 --retry-delay 2 --connect-timeout 20 -o "$tmp" "$BASE/$name"
  got="$(sha_of "$tmp")"
  if [ "$got" != "$want" ]; then
    rm -f -- "$tmp"
    echo "校验失败: $dest（期望 $want，实际 $got）" >&2
    exit 1
  fi
  mv -f -- "$tmp" "$dest"
  echo "  OK sha256 $got"
done

echo
echo "校验仓库内全部文件（含仓库自带的 assets）…"
sha256sum -c checksums.sha256
echo "大文件就位。下一步: bash restore.sh --check"
