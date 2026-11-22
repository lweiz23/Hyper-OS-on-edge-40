#!/usr/bin/env bash
# ============================================================
#  ポート元 (Xiaomi) ROM の vendor / odm から、機能に関係する設定を抜き出す (調査用)
#
#  bash scripts/inspect_donor_vendor.sh <HyperOS ROM .zip> [正規表現]
#    正規表現の既定: 指紋関係 (fp|fod|finger|goodix|fpc|udfps|biometric)
#
#  表示するもの
#    - vendor / odm の *.prop にある、一致するプロパティ
#    - VINTF マニフェストにある、一致する HAL (Xiaomi 独自 HAL の有無が分かる)
#    - init の .rc にある、一致するサービスや setprop
#  root 不要。作業ファイルは .inspect/ に作られ、最後に消えます。
# ============================================================
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$PWD/bin:$PATH"
ROM="${1:?HyperOS ROM (.zip) を指定してください}"
PATTERN="${2:-fp|fod|finger|goodix|fpc|udfps|biometric}"
T="$PWD/.inspect"
rm -rf "$T"; mkdir -p "$T"
trap 'rm -rf "$T"' EXIT

echo "==> vendor / odm を取り出し中 (数分かかります)"
unzip -q -o "$ROM" payload.bin -d "$T"
LIST="$(payload-dumper-go -l "$T/payload.bin" 2>&1 || true)"
PARTS=""
for p in vendor odm; do
  grep -qE "(^|[^a-z_])${p}([^a-z_]|$)" <<<"$LIST" && PARTS+="${PARTS:+,}$p"
done
payload-dumper-go -p "$PARTS" -o "$T/img" "$T/payload.bin" >/dev/null
rm -f "$T/payload.bin"
for p in ${PARTS//,/ }; do
  fsck.erofs --extract="$T/$p" --no-preserve "$T/img/$p.img" >/dev/null 2>&1 \
    || echo "警告: $p を展開できませんでした (EROFS 以外?)" >&2
  rm -f "$T/img/$p.img"
done

for p in ${PARTS//,/ }; do
  [[ -d "$T/$p" ]] || continue
  echo
  echo "==================== $p ===================="
  echo "--- プロパティ (*.prop)"
  find "$T/$p" -name '*.prop' -type f -print0 \
    | xargs -0 -r grep -HiE "$PATTERN" 2>/dev/null \
    | grep -v '^\s*#' | sed "s|^$T/||; s/^/    /" || true

  echo "--- HAL (VINTF マニフェスト)"
  find "$T/$p" -path '*vintf*' -name '*.xml' -type f -print0 \
    | xargs -0 -r grep -hoE '<(name|fqname)>[^<]+</(name|fqname)>' 2>/dev/null \
    | sed -E 's/<[^>]+>//g' | grep -iE "$PATTERN|xiaomi" | sort -u | sed 's/^/    /' || true

  echo "--- init (.rc の service / setprop)"
  find "$T/$p" -name '*.rc' -type f -print0 \
    | xargs -0 -r grep -HiE "^\s*(service|setprop|on property).*($PATTERN)" 2>/dev/null \
    | sed "s|^$T/||; s/^/    /" | head -60 || true
done
