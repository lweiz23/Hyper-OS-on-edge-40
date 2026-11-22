#!/usr/bin/env bash
# ============================================================
#  グローバル版 HyperOS の ROM から Google 関連を抜き出して、展開済みの
#  ポート元 (中国版など) の product / system_ext に追加する。port.sh から呼ばれる。
#
#  tools/add_gapps.sh <グローバル版 ROM .zip> <展開先 FS> <作業フォルダ> <minimal|full> <リスト>
#
#  追加するもの (パーティションごとに、グローバル版と同じ場所へ)
#    - app/ priv-app/ のアプリ (パッケージ名で判定。同じパッケージが既にあれば置き換え)
#    - overlay/ の Google 用オーバーレイ (com.google.android.overlay.*)
#    - etc/permissions, etc/sysconfig, etc/default-permissions の Google 用 XML
#      (同名ファイルが既にあれば中国版のものを残し、gapps-global-<名前> として追加)
#    - framework/ の com.google.android.*.jar (無い場合のみ)
#  Google のセットアップウィザードは HyperOS のセットアップとぶつかるので入れない。
#  root で実行すること (所有者と SELinux ラベルを保つため)。
# ============================================================
set -euo pipefail
ROM="$1"; FS="$2"; WORK="$3"; MODE="$4"; LIST="$5"
SRC="$WORK/gapps"
info() { printf '    %s\n' "$*"; }

EXCLUDE_RE='^com\.google\.android\.(setupwizard|pixel\.setupwizard)$'
declare -A WANT=()
if [[ "$MODE" == minimal ]]; then
  while read -r line; do
    line="${line%%#*}"; line="$(echo "$line" | xargs)"
    [[ -n "$line" ]] && WANT["$line"]=1
  done < "$LIST"
fi

want() {  # $1 = パッケージ名
  local pkg="$1"
  [[ "$pkg" =~ $EXCLUDE_RE ]] && return 1
  [[ "$pkg" == com.google.android.overlay.* ]] && return 0
  if [[ "$MODE" == full ]]; then
    [[ "$pkg" == com.google.* || "$pkg" == com.android.vending ]]
  else
    [[ -n "${WANT[$pkg]:-}" ]]
  fi
}

pkg_of() {  # APK のパッケージ名 (読めなければ空)
  { aapt dump xmltree "$1" AndroidManifest.xml 2>/dev/null || true; } \
    | grep -m1 -oE '^ *A: package="[^"]+"' | sed -E 's/.*package="([^"]+)"/\1/' || true
}

first_apk() { find "$1" -maxdepth 1 -name '*.apk' -print -quit; }

# ---- グローバル版から product / system_ext を取り出す -------------------
# GAPPS_SRC_DIR に展開済みフォルダ (product/ system_ext/ を含む) を指定すると取り出しを省略
CLEANUP=1
if [[ -n "${GAPPS_SRC_DIR:-}" ]]; then
  SRC="$GAPPS_SRC_DIR"; CLEANUP=0
else
  rm -rf "$SRC"; mkdir -p "$SRC/img"
  info "グローバル版 ROM から product / system_ext を取り出し中"
  unzip -q -o "$ROM" payload.bin -d "$SRC"
  payload-dumper-go -p product,system_ext -o "$SRC/img" "$SRC/payload.bin" >/dev/null
  rm -f "$SRC/payload.bin"
  for p in product system_ext; do
    [[ -f "$SRC/img/$p.img" ]] || continue
    fsck.erofs --extract="$SRC/$p" --xattrs --preserve "$SRC/img/$p.img" >/dev/null
    rm -f "$SRC/img/$p.img"
  done
fi

ADDED=0
for part in product system_ext; do
  S="$SRC/$part"; D="$FS/$part"
  [[ -d "$S" && -d "$D" ]] || continue

  # 追加先に既にあるアプリ: パッケージ名 -> フォルダ
  declare -A HAVE=()
  for dir in "$D"/app/* "$D"/priv-app/*; do
    [[ -d "$dir" ]] || continue
    apk="$(first_apk "$dir")"; [[ -n "$apk" ]] || continue
    pkg="$(pkg_of "$apk")"; [[ -n "$pkg" ]] && HAVE["$pkg"]="$dir"
  done

  # アプリ
  for kind in app priv-app; do
    for dir in "$S/$kind"/*; do
      [[ -d "$dir" ]] || continue
      apk="$(first_apk "$dir")"; [[ -n "$apk" ]] || continue
      pkg="$(pkg_of "$apk")"
      [[ -n "$pkg" ]] && want "$pkg" || continue
      if [[ -n "${HAVE[$pkg]:-}" ]]; then
        rm -rf "${HAVE[$pkg]}"
        info "置き換え: $part/$kind/$(basename "$dir")  ($pkg)"
      else
        info "追加:     $part/$kind/$(basename "$dir")  ($pkg)"
      fi
      mkdir -p "$D/$kind"
      rsync -aAXH --delete "$dir/" "$D/$kind/$(basename "$dir")/"
      ADDED=$((ADDED + 1))
    done
  done

  # Google 用オーバーレイ
  for apk in "$S"/overlay/*.apk; do
    [[ -f "$apk" ]] || continue
    pkg="$(pkg_of "$apk")"
    [[ -n "$pkg" ]] && want "$pkg" || continue
    [[ -e "$D/overlay/$(basename "$apk")" ]] && continue
    mkdir -p "$D/overlay"
    rsync -aAXH "$apk" "$D/overlay/"
    info "追加:     $part/overlay/$(basename "$apk")"
  done

  # 権限・システム設定の XML
  for sub in etc/permissions etc/sysconfig etc/default-permissions; do
    for f in "$S/$sub"/*.xml; do
      [[ -f "$f" ]] || continue
      grep -qE 'com\.google\.android|com\.android\.vending' "$f" || continue
      name="$(basename "$f")"
      # 同名ファイルがあれば中国版のものは残し、グローバル版は別名で並べる (内容は足し合わされる)
      [[ -e "$D/$sub/$name" ]] && name="gapps-global-$name"
      [[ -e "$D/$sub/$name" ]] && continue
      mkdir -p "$D/$sub"
      rsync -aAXH "$f" "$D/$sub/$name"
      info "追加:     $part/$sub/$name"
    done
  done

  # Google のフレームワークライブラリ (マップ用など)
  for jar in "$S"/framework/com.google.android.*.jar; do
    [[ -f "$jar" ]] || continue
    [[ -e "$D/framework/$(basename "$jar")" ]] && continue
    mkdir -p "$D/framework"
    rsync -aAXH "$jar" "$D/framework/"
    info "追加:     $part/framework/$(basename "$jar")"
  done
  unset HAVE
done

[[ $CLEANUP -eq 1 ]] && rm -rf "$SRC"
info "Google アプリ: $ADDED 個を追加/置き換え ($MODE)"
[[ $ADDED -gt 0 ]] || { echo "警告: Google アプリが 1 つも見つかりませんでした。GAPPS_ROM がグローバル版か確認してください" >&2; }
