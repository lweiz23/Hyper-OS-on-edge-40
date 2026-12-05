#!/usr/bin/env bash
# ============================================================
#  HyperOS ROM の SystemUI と、SystemUI 向けオーバーレイ、device_features から
#  名前が一致するリソース (寸法・数値など) とその値を探す (調査用)
#
#  bash scripts/find_res.sh <HyperOS ROM .zip> [リソース名の正規表現]
#    既定: island|cutout|notch|status_bar_height|statusbar.*padding
#
#  例: スーパーアイランド (Dynamic Island 風の表示) の位置・大きさの設定を探す
#      bash scripts/find_res.sh input/chagall_eea*.zip 'island'
#  root 不要。作業ファイルは .inspect/ に作られ、最後に消えます。
# ============================================================
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$PWD/bin:$PATH"
ROM="${1:?HyperOS ROM (.zip) を指定してください}"
PATTERN="${2:-island|cutout|notch|status_bar_height|statusbar.*padding}"
T="$PWD/.inspect"
rm -rf "$T"; mkdir -p "$T"
trap 'rm -rf "$T"' EXIT

echo "==> product / system_ext を取り出し中 (数分かかります)"
unzip -q -o "$ROM" payload.bin -d "$T"
payload-dumper-go -p product,system_ext -o "$T/img" "$T/payload.bin" >/dev/null
rm -f "$T/payload.bin"
for p in product system_ext; do
  fsck.erofs --extract="$T/$p" --no-preserve "$T/img/$p.img" >/dev/null 2>&1 || true
  rm -f "$T/img/$p.img"
done

# SystemUI 本体と、SystemUI / framework 向けのオーバーレイ
mapfile -t APKS < <(
  find "$T/system_ext" "$T/product" -path '*priv-app*' -iname '*SystemUI*.apk' 2>/dev/null
  for apk in $(find "$T/product" "$T/system_ext" -path '*overlay*' -name '*.apk' 2>/dev/null); do
    tgt="$( { aapt dump xmltree "$apk" AndroidManifest.xml 2>/dev/null || true; } \
            | grep -m1 -oE 'targetPackage\([^)]*\)="[^"]+"' | sed -E 's/.*="([^"]+)"/\1/' || true)"
    [[ "$tgt" == com.android.systemui || "$tgt" == android ]] && echo "$apk"
  done
)

echo "==> リソース名が /$PATTERN/ に一致するもの"
for apk in "${APKS[@]}"; do
  out="$( { aapt dump --values resources "$apk" 2>/dev/null || true; } | awk -v pat="$PATTERN" '
      /^ *config / { cfg = $0; sub(/^ *config /, "", cfg); sub(/:$/, "", cfg); next }
      /^ *resource 0x[0-9a-f]+ .* t=0x/ {
        name = $3; sub(/:$/, "", name); sub(/^[^:]+:/, "", name)
        want = (tolower(name) ~ tolower(pat)) && (name ~ /^(dimen|integer|bool|string|array)\//)
        next
      }
      want { v = $0; sub(/^ +/, "", v); printf "  %-55s %-12s %s\n", name, "[" cfg "]", v; want = 0 }
    ' | sort -u | head -120)"
  [[ -n "$out" ]] || continue
  echo "--- ${apk#"$T"/}"
  echo "$out"
done

echo "==> device_features (product/etc/device_features/*.xml) の一致"
grep -hiE "name=\"[^\"]*($PATTERN)[^\"]*\"" "$T"/product/etc/device_features/*.xml 2>/dev/null | sed 's/^ */    /' || echo "    なし"
