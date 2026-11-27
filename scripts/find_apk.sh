#!/usr/bin/env bash
# ============================================================
#  HyperOS ROM の system / system_ext / product / mi_ext から APK を探す (調査用)
#
#  bash scripts/find_apk.sh <HyperOS ROM .zip> <フォルダ名やパッケージ名の一部>
#    例: bash scripts/find_apk.sh input/chagall_global-*.zip Telephony
#
#  一致する APK の場所・パッケージ名・バージョンを表示します。
#  mi_ext と他のパーティションに同じアプリがある (mi_ext の統合で置き換わる) ものは
#  「★」を付けて表示します。root 不要。作業ファイルは .inspect/ に作られ、最後に消えます。
# ============================================================
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$PWD/bin:$PATH"
ROM="${1:?HyperOS ROM (.zip) を指定してください}"
PATTERN="${2:?探す名前を指定してください (例: Telephony)}"
T="$PWD/.inspect"
rm -rf "$T"; mkdir -p "$T"
trap 'rm -rf "$T"' EXIT

echo "==> system / system_ext / product / mi_ext を取り出し中 (数分かかります)"
unzip -q -o "$ROM" payload.bin -d "$T"
LIST="$(payload-dumper-go -l "$T/payload.bin" 2>&1 || true)"
PARTS=""
for p in system system_ext product mi_ext; do
  grep -qE "(^|[^a-z_])${p}([^a-z_]|$)" <<<"$LIST" && PARTS+="${PARTS:+,}$p"
done
payload-dumper-go -p "$PARTS" -o "$T/img" "$T/payload.bin" >/dev/null
rm -f "$T/payload.bin"
for p in ${PARTS//,/ }; do
  fsck.erofs --extract="$T/$p" --no-preserve "$T/img/$p.img" >/dev/null 2>&1 || true
  rm -f "$T/img/$p.img"
done

info_of() {  # パッケージ名とバージョン
  { aapt dump badging "$1" 2>/dev/null || true; } | grep -m1 '^package:' \
    | sed -E "s/package: name='([^']*)' versionCode='([^']*)' versionName='([^']*)'.*/\1  v\3 (\2)/" || true
}

echo "==> \"$PATTERN\" に一致する APK"
mapfile -t APKS < <(find "$T" -name '*.apk' -ipath "*$PATTERN*" | sort)
[[ ${#APKS[@]} -gt 0 ]] || { echo "    見つかりませんでした"; exit 0; }

# mi_ext と他のパーティションで同じ場所のものに印を付ける (port.sh の統合と同じ対応)
#   mi_ext/product/X -> product/X, mi_ext/system_ext/X -> system_ext/X, mi_ext/system/X -> system/system/X
for apk in "${APKS[@]}"; do
  rel="${apk#"$T"/}"
  mark=" "
  case "$rel" in
    mi_ext/product/*)    dest="product/${rel#mi_ext/product/}" ;;
    mi_ext/system_ext/*) dest="system_ext/${rel#mi_ext/system_ext/}" ;;
    mi_ext/system/*)     dest="system/system/${rel#mi_ext/system/}" ;;
    *)                   dest="" ;;
  esac
  [[ -n "$dest" ]] && mark="→"
  [[ -n "$dest" && -f "$T/$dest" ]] && mark="★"
  printf '  %s %-70s %s\n' "$mark" "$rel" "$(info_of "$apk")"
  [[ -n "$dest" ]] && printf '      (統合先: %s)\n' "$dest"
done
echo
echo "  ★ = 統合先に同じファイルがあり、port.sh の mi_ext 統合で上書きされるもの"
echo "  → = mi_ext にだけあり、統合で追加されるもの"
