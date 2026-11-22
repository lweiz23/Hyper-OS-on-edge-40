#!/usr/bin/env bash
# ============================================================
#  HyperOS ROM の product/overlay にある APK から文字列を探す (調査用)
#
#  bash scripts/find_in_overlays.sh <HyperOS ROM .zip> [検索文字列]
#    検索文字列の既定: com.miui.home/
#
#  例: 最近使ったアプリ画面の担当 (config_recentsComponentName) の値を調べる
#      bash scripts/find_in_overlays.sh input/chagall_global-ota_full-*.zip
#  root 不要。作業ファイルは .inspect/ に作られ、最後に消えます。
# ============================================================
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$PWD/bin:$PATH"
ROM="${1:?HyperOS ROM (.zip) を指定してください}"
PATTERN="${2:-com.miui.home/}"
T="$PWD/.inspect"
rm -rf "$T"; mkdir -p "$T"
trap 'rm -rf "$T"' EXIT

echo "==> product を取り出し中 (数分かかります)"
unzip -q -o "$ROM" payload.bin -d "$T"
payload-dumper-go -p product -o "$T/img" "$T/payload.bin" >/dev/null
rm -f "$T/payload.bin"
fsck.erofs --extract="$T/product" --no-preserve "$T/img/product.img" >/dev/null 2>&1 || true
rm -f "$T/img/product.img"

echo "==> \"$PATTERN\" を含むオーバーレイ"
found=0
while IFS= read -r -d '' apk; do
  # resources.arsc の文字列は UTF-8 / UTF-16 のどちらもあり得るので両方調べる
  hits="$( { unzip -p "$apk" resources.arsc 2>/dev/null | strings -n 6; \
             unzip -p "$apk" resources.arsc 2>/dev/null | strings -n 6 -e l; } \
           | grep -F -- "$PATTERN" | sort -u || true)"
  if [[ -n "$hits" ]]; then
    found=1
    echo "--- ${apk#"$T"/}"
    sed 's/^/    /' <<<"$hits"
    # 有効化の条件 (requiredSystemPropertyName/Value など) を表示
    if command -v aapt >/dev/null; then
      echo "    [manifest の overlay 要素]"
      aapt dump xmltree "$apk" AndroidManifest.xml 2>/dev/null \
        | awk '/E: overlay/{f=1; print; next} f && /E: /{f=0} f' | sed 's/^/      /'
    fi
  fi
done < <(find "$T/product" -name '*.apk' -path '*overlay*' -print0)
[[ $found -eq 1 ]] || echo "    見つかりませんでした"
