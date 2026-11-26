#!/usr/bin/env bash
# ============================================================
#  HyperOS -> Motorola Edge 40 (lyriq) 移植スクリプト
#
#  sudo bash scripts/port.sh <純正ファーム> <HyperOS ROM> [設定ファイル]
#
#  <純正ファーム> : Edge 40 の fastboot 用ファーム (.zip または展開済みフォルダ)
#                   super.img_sparsechunk.* / boot.img / vbmeta.img などを含むもの
#  <HyperOS ROM>  : Xiaomi 端末の HyperOS ROM
#                   - リカバリ ROM (.zip, payload.bin 入り)
#                   - fastboot ROM (.tgz, images/super.img(.zst) 入り)
#                   - 展開済みフォルダ (system.img などが入ったもの)
#  [設定ファイル] : 省略時 config/lyriq.conf
#
#  出力: out/<日付>/ (images/ と flash_all.bat)
# ============================================================
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
export PATH="$ROOT/bin:$PATH"

log()  { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
info() { printf '    %s\n' "$*"; }
warn() { printf '\033[1;33m警告: %s\033[0m\n' "$*" >&2; }
die()  { printf '\033[1;31mエラー: %s\033[0m\n' "$*" >&2; exit 1; }

[[ $# -ge 2 ]] || { sed -n '2,17p' "$0"; exit 2; }
[[ -e "$1" ]] || die "純正ファームが見つかりません: $1 (ls で場所を確認し、正しいパスを指定してください)"
[[ -e "$2" ]] || die "HyperOS ROM が見つかりません: $2 (ls で場所を確認し、正しいパスを指定してください)"
BASE_SRC="$(realpath "$1")"
PORT_SRC="$(realpath "$2")"
CONFIG="${3:-config/lyriq.conf}"

[[ $EUID -eq 0 ]] || die "root 権限が必要です (ファイルの所有者と SELinux ラベルを保つため)。sudo bash scripts/port.sh ... で実行してください"
[[ "$ROOT" != /mnt/* ]] || die "Windows 側のドライブでは作業できません。WSL のホーム (~/) に clone してください"
[[ -f "$CONFIG" ]] || die "設定ファイルがありません: $CONFIG"
# shellcheck source=../config/lyriq.conf
source "$CONFIG"
# 自分用の上書き設定 (git の管理外。git pull とぶつからない)
#   例: echo 'DEBUG_ADB=1' > config/local.conf
if [[ -f config/local.conf ]]; then
  # shellcheck disable=SC1091
  source config/local.conf
  echo "    config/local.conf の設定を適用"
fi

for t in fsck.erofs mkfs.erofs dump.erofs payload-dumper-go simg2img python3 jq zstd rsync aapt zipalign apksigner keytool; do
  command -v "$t" >/dev/null || die "$t が見つかりません。先に bash scripts/setup_wsl.sh を実行してください"
done
fsck.erofs --help 2>&1 | grep -q -- '--\[no-\]xattrs' || die "erofs-utils が古いです (1.9 以降が必要)。scripts/setup_wsl.sh で導入した bin/ を使ってください"

[[ -f "$ROOT/scripts/port.sh" && -f "$ROOT/tools/lpunpack.py" && -f "$ROOT/flash/flash_all.bat.in" ]] \
  || die "リポジトリのフォルダ構成が不完全です: $ROOT"

WORK="$ROOT/work"
OUT="$ROOT/out/$(date +%Y%m%d-%H%M)"
MARKER=".hyperos-port-work"
# 自分が作った作業フォルダ以外は絶対に消さない
if [[ -e "$WORK" && ! -f "$WORK/$MARKER" ]]; then
  die "$WORK は port.sh が作ったものではないので削除しません。リポジトリ専用のフォルダで実行してください"
fi
rm -rf "$WORK"
mkdir -p "$WORK"
touch "$WORK/$MARKER"
mkdir -p "$WORK"/{base_fw,base_img,port_src,port_img,fs} "$OUT/images"

# ------------------------------------------------------------
# 共通関数
# ------------------------------------------------------------
is_sparse() { [[ "$(od -An -tx4 -N4 "$1" | tr -d ' ')" == "ed26ff3a" ]]; }
is_erofs()  { [[ "$(od -An -tx4 -j1024 -N4 "$1" | tr -d ' ')" == "e0f5e1e2" ]]; }
is_ext4()   { [[ "$(od -An -tx2 -j1080 -N2 "$1" | tr -d ' ')" == "ef53" ]]; }

# イメージ内の 1 ファイルを標準出力へ (EROFS / ext4 両対応、展開不要)
# $1 = イメージ, $2 = イメージ内の絶対パス
img_cat() {
  if is_erofs "$1"; then
    dump.erofs --cat --path="$2" "$1" 2>/dev/null
  elif is_ext4 "$1"; then
    debugfs -R "cat $2" "$1" 2>/dev/null
  else
    return 1
  fi
}

to_raw() {  # $1 = sparse/raw イメージ, $2 = 出力 raw
  if is_sparse "$1"; then simg2img "$1" "$2"; rm -f "$1"; else mv "$1" "$2"; fi
}

# super.img から指定パーティション (スロット付き/無しを自動判定) を取り出す
# $1 = raw super.img, $2 = 出力先, 残り = パーティション名 (スロット無し)
unpack_super() {
  local super="$1" dest="$2"; shift 2
  python3 tools/lpunpack.py "$super" --info > "$dest/super_info.json"
  local p name
  for p in "$@"; do
    name=""
    for cand in "${p}_a" "$p"; do
      if jq -e --arg n "$cand" '.partitions[] | select(.name == $n and .size > 0)' "$dest/super_info.json" >/dev/null; then
        name="$cand"; break
      fi
    done
    if [[ -z "$name" ]]; then info "$p: super に無いのでスキップ"; continue; fi
    python3 tools/lpunpack.py "$super" "$dest" -p "$name" >/dev/null
    [[ "$name" == "$p" ]] || mv "$dest/$name.img" "$dest/$p.img"
    info "$p ($name) を取り出しました"
  done
}

# ------------------------------------------------------------
# 1. 純正ファーム (ベース) の展開
# ------------------------------------------------------------
log "1/7 Edge 40 純正ファームを展開"
if [[ -d "$BASE_SRC" ]]; then
  FW="$BASE_SRC"
else
  unzip -q -o "$BASE_SRC" -d "$WORK/base_fw"
  FW="$WORK/base_fw"
  # zip の中にフォルダが 1 段ある場合
  [[ -f "$FW/flashfile.xml" ]] || FW="$(dirname "$(find "$WORK/base_fw" -name flashfile.xml -print -quit)")"
fi
[[ -n "$FW" && -d "$FW" ]] || die "純正ファームの中身を見つけられません"

mapfile -t CHUNKS < <(find "$FW" -maxdepth 1 -name 'super.img_sparsechunk.*' | sort -V)
if [[ ${#CHUNKS[@]} -gt 0 ]]; then
  info "super.img_sparsechunk x${#CHUNKS[@]} を結合"
  simg2img "${CHUNKS[@]}" "$WORK/base_super.img"
elif [[ -f "$FW/super.img" ]]; then
  cp "$FW/super.img" "$WORK/base_super.tmp"; to_raw "$WORK/base_super.tmp" "$WORK/base_super.img"
else
  die "純正ファームに super.img / super.img_sparsechunk.* がありません"
fi
# shellcheck disable=SC2086
unpack_super "$WORK/base_super.img" "$WORK/base_img" $BASE_PARTITIONS
SUPER_INFO="$WORK/base_img/super_info.json"
rm -f "$WORK/base_super.img"

# 純正の flashfile.xml に書かれた手順 (パーティション名) どおりに書き込む
FIRMWARE_BAT="$WORK/firmware_flash.bat"
: > "$FIRMWARE_BAT"
STEPS=""
if [[ -f "$FW/flashfile.xml" ]]; then
  STEPS="$(python3 tools/flashfile.py "$FW/flashfile.xml")"
else
  warn "flashfile.xml がありません。パーティション名をイメージ名と同じとみなします"
fi
for img in $BASE_FIRMWARE_IMAGES; do
  [[ -f "$FW/$img.img" ]] || { info "$img.img は純正ファームに無いのでスキップ"; continue; }
  if [[ -n "$STEPS" ]]; then
    PARTS="$(awk -v f="$img.img" '$2 == f {print $1}' <<<"$STEPS")"
  else
    PARTS="$img"
  fi
  [[ -n "$PARTS" ]] || { info "$img.img は純正の書き込み手順に含まれないのでスキップ"; continue; }
  cp "$FW/$img.img" "$OUT/images/"
  for part in $PARTS; do
    if [[ "$img" == vbmeta* ]]; then
      echo "call \"%FB%\" --disable-verity --disable-verification flash $part \"images\\$img.img\" || goto :fail" >> "$FIRMWARE_BAT"
    else
      echo "call \"%FB%\" flash $part \"images\\$img.img\" || goto :fail" >> "$FIRMWARE_BAT"
    fi
    info "$img.img -> $part"
  done
done
grep -q vbmeta "$FIRMWARE_BAT" || warn "vbmeta の書き込み手順が見つかりません。AVB を無効化できず起動しない可能性があります"

# 純正の端末か簡易確認
if [[ -f "$WORK/base_img/vendor.img" ]]; then
  VENDOR_DEVICE="$(img_cat "$WORK/base_img/vendor.img" /build.prop \
                   | grep -m1 '^ro.product.vendor.device=' | cut -d= -f2 || true)"
  info "vendor のデバイス名: ${VENDOR_DEVICE:-不明}"
  [[ -z "$VENDOR_DEVICE" || "$VENDOR_DEVICE" == "$TARGET_CODENAME"* ]] \
    || warn "vendor のデバイス名 ($VENDOR_DEVICE) が $TARGET_CODENAME と一致しません。別機種のファームではありませんか?"
else
  die "純正ファームから vendor を取り出せませんでした"
fi

# ------------------------------------------------------------
# 2. HyperOS ROM (ポート元) の展開
# ------------------------------------------------------------
log "2/7 HyperOS ROM を展開"
if [[ -d "$PORT_SRC" ]]; then
  for p in $PORT_PARTITIONS; do
    for cand in "$PORT_SRC/$p.img" "$PORT_SRC/images/$p.img"; do
      [[ -f "$cand" ]] && { cp "$cand" "$WORK/port_img/$p.tmp"; to_raw "$WORK/port_img/$p.tmp" "$WORK/port_img/$p.img"; break; }
    done
  done
elif unzip -l "$PORT_SRC" 2>/dev/null | grep -q ' payload.bin$'; then
  info "リカバリ ROM (payload.bin) を検出"
  unzip -q -o "$PORT_SRC" payload.bin META-INF/com/android/metadata -d "$WORK/port_src" 2>/dev/null || true
  [[ -f "$WORK/port_src/payload.bin" ]] || die "payload.bin を取り出せませんでした"
  AVAILABLE="$(payload-dumper-go -l "$WORK/port_src/payload.bin" 2>&1 || true)"
  PORT_LIST=""
  for p in $PORT_PARTITIONS; do
    if grep -qE "(^|[^a-z_])${p}([^a-z_]|$)" <<<"$AVAILABLE"; then PORT_LIST+="${PORT_LIST:+,}$p"
    else info "$p: payload.bin に無いのでスキップ"; fi
  done
  payload-dumper-go -c "$(nproc)" -p "$PORT_LIST" -o "$WORK/port_img" "$WORK/port_src/payload.bin" \
    || die "payload.bin の展開に失敗しました"
  rm -f "$WORK/port_src/payload.bin"
elif [[ "$PORT_SRC" == *.tgz || "$PORT_SRC" == *.tar.gz || "$PORT_SRC" == *.tar ]]; then
  info "fastboot ROM を検出"
  tar -xf "$PORT_SRC" -C "$WORK/port_src" --wildcards '*images/super*' \
    || die "fastboot ROM から images/super* を取り出せませんでした"
  S="$(find "$WORK/port_src" -path '*/images/super*' -type f -print -quit)"
  [[ -n "$S" ]] || die "fastboot ROM に images/super.img がありません"
  if [[ "$S" == *.zst ]]; then zstd -d --rm -q "$S" -o "$WORK/port_src/super.tmp"; else mv "$S" "$WORK/port_src/super.tmp"; fi
  to_raw "$WORK/port_src/super.tmp" "$WORK/port_src/super.img"
  # shellcheck disable=SC2086
  unpack_super "$WORK/port_src/super.img" "$WORK/port_img" $PORT_PARTITIONS
  rm -f "$WORK/port_src/super.img"
else
  die "HyperOS ROM の形式が判別できません: $PORT_SRC"
fi
for p in system system_ext product; do
  [[ -f "$WORK/port_img/$p.img" ]] || die "HyperOS ROM から $p.img を取り出せませんでした"
done

# ------------------------------------------------------------
# 3. EROFS イメージを展開 (所有者・パーミッション・SELinux ラベル付き)
# ------------------------------------------------------------
log "3/7 HyperOS のパーティションを展開"
XATTR_OK=1
for p in $PORT_PARTITIONS; do
  img="$WORK/port_img/$p.img"
  [[ -f "$img" ]] || continue
  is_erofs "$img" || die "$p.img が EROFS ではありません (ext4 等は未対応)"
  info "$p"
  fsck.erofs --extract="$WORK/fs/$p" --xattrs --preserve "$img" >/dev/null
  rm -f "$img"
done
if ! getfattr -n security.selinux "$WORK/fs/system/system/bin/init" >/dev/null 2>&1; then
  XATTR_OK=0
  warn "SELinux ラベルが保存されていません。file_contexts から付け直します (ファイル capability は失われます)"
fi

PORT_DEVICE="$(python3 tools/props.py "$WORK/fs/product/etc/build.prop" get ro.product.product.device 2>/dev/null || echo '?')"
PORT_VERSION="$(python3 tools/props.py "$WORK/fs/product/etc/build.prop" get ro.mi.os.version.incremental 2>/dev/null \
  || python3 tools/props.py "$WORK/fs/system/system/build.prop" get ro.build.version.incremental 2>/dev/null || echo '?')"
PORT_SDK="$(python3 tools/props.py "$WORK/fs/system/system/build.prop" get ro.build.version.sdk 2>/dev/null || echo '?')"
info "ポート元: $PORT_DEVICE / $PORT_VERSION / SDK $PORT_SDK"

# ------------------------------------------------------------
# 4. 互換性チェック
# ------------------------------------------------------------
log "4/7 互換性チェック"
VENDOR_SEPOLICY="$({ img_cat "$WORK/base_img/vendor.img" /etc/selinux/plat_sepolicy_vers.txt || true; } | tr -d '[:space:]')"
if [[ -n "$VENDOR_SEPOLICY" ]]; then
  if [[ -f "$WORK/fs/system/system/etc/selinux/mapping/$VENDOR_SEPOLICY.cil" ]]; then
    info "SELinux: vendor ($VENDOR_SEPOLICY) 用のマッピングが HyperOS の system にあります OK"
  else
    warn "SELinux: HyperOS の system に vendor ($VENDOR_SEPOLICY) 用のマッピングがありません。起動しない可能性が高いです。"
    warn "  Edge 40 を最新の純正 (Android 15) に上げたファームをベースにしてください。"
    ls "$WORK/fs/system/system/etc/selinux/mapping/" | grep -E '^[0-9.]+\.cil$' | sed 's/^/    system 側の対応バージョン: /' >&2 || true
  fi
else
  warn "vendor の SELinux バージョンを読み取れませんでした"
fi

# ------------------------------------------------------------
# 5. 書き換え
# ------------------------------------------------------------
log "5/7 Edge 40 向けに書き換え"
FS="$WORK/fs"

# 5-1 mi_ext を統合
if [[ -d "$FS/mi_ext" && "$MI_EXT_MODE" == "merge" ]]; then
  info "mi_ext を product / system_ext / system に統合"
  [[ -d "$FS/mi_ext/product" ]]    && rsync -aAXH "$FS/mi_ext/product/"    "$FS/product/"
  [[ -d "$FS/mi_ext/system_ext" ]] && rsync -aAXH "$FS/mi_ext/system_ext/" "$FS/system_ext/"
  [[ -d "$FS/mi_ext/system" ]]     && rsync -aAXH "$FS/mi_ext/system/"     "$FS/system/system/"
  [[ -f "$FS/mi_ext/etc/build.prop" ]] && python3 tools/props.py "$FS/product/etc/build.prop" merge "$FS/mi_ext/etc/build.prop"
  rm -rf "$FS/mi_ext"
  PORT_PARTITIONS="${PORT_PARTITIONS//mi_ext/}"
fi

# 5-1b Google サービスを追加 (中国版 HyperOS など、GMS が無い ROM 用)
if [[ -n "${GAPPS_ROM:-}" ]]; then
  [[ -f "$GAPPS_ROM" ]] || die "GAPPS_ROM が見つかりません: $GAPPS_ROM"
  info "Google サービスを追加 ($(basename "$GAPPS_ROM"), ${GAPPS_MODE:-minimal})"
  bash tools/add_gapps.sh "$(realpath "$GAPPS_ROM")" "$FS" "$WORK" "${GAPPS_MODE:-minimal}" config/gapps_minimal.list
fi

# 5-2 不要アプリ削除
if [[ -f "$DEBLOAT_LIST" ]]; then
  while read -r path; do
    path="${path%%#*}"; path="$(echo "$path" | xargs)"
    [[ -z "$path" ]] && continue
    [[ "$path" != *..* && "$path" != /* ]] || { warn "debloat: 不正なパスは無視: $path"; continue; }
    # * などのワイルドカードを展開 (一致しなければ何もしない)
    shopt -s nullglob
    matches=("$FS"/$path)
    shopt -u nullglob
    for m in "${matches[@]}"; do
      [[ -e "$m" ]] || continue
      size="$(du -sm "$m" | cut -f1)"
      rm -rf "$m"
      info "削除: ${m#"$FS"/} (${size} MiB)"
    done
  done < "$DEBLOAT_LIST"
fi
info "サイズの大きいアプリ (容量が足りないときは debloat.list に追加):"
find "$FS/product" "$FS/system_ext" "$FS/system/system" -mindepth 2 -maxdepth 2 -type d \
     \( -path '*/app/*' -o -path '*/priv-app/*' -o -path '*/data-app/*' \) -print0 2>/dev/null \
  | xargs -0 -r du -sm | sort -rn | head -20 \
  | while read -r mb dir; do printf '      %5d MiB  %s\n' "$mb" "${dir#"$FS"/}"; done

# 5-3 build.prop
PRODUCT_PROP="$FS/product/etc/build.prop"
python3 tools/props.py "$PRODUCT_PROP" del ro.sf.lcd_density persist.miui.density_v2
python3 tools/props.py "$PRODUCT_PROP" set "ro.sf.lcd_density=$TARGET_DENSITY" "persist.miui.density_v2=$TARGET_DENSITY"
[[ -f "$EXTRA_PROPS_FILE" ]] && python3 tools/props.py "$PRODUCT_PROP" merge "$EXTRA_PROPS_FILE"
if [[ "${DEBUG_ADB:-0}" == 1 ]]; then
  warn "DEBUG_ADB=1: 認証なし ADB を有効化しています (普段使いでは 0 にして作り直してください)"
  # ro.debuggable=1 は入れない: 開発用の項目が増えて HyperOS の開発者向けオプションが落ちるため。
  # ブートローダーがアンロック済みなら ro.adb.secure=0 だけで認証なしの adb になる。
  python3 tools/props.py "$PRODUCT_PROP" set ro.adb.secure=0 persist.sys.usb.config=mtp,adb
  # データ消去後は USB デバッグが初期値 (オフ) に戻され、セットアップ中に adb が使えないため、
  # 起動のたびに adb を有効にする init スクリプトを入れる
  DBG_RC_DIR="$FS/system_ext/etc/init"
  DBG_RC="$DBG_RC_DIR/lyriq-debug-adb.rc"
  mkdir -p "$DBG_RC_DIR"
  cat > "$DBG_RC" <<'RC'
# HyperOS port (DEBUG_ADB=1): force USB debugging on, even before setup is complete
on boot
    setprop persist.sys.usb.config mtp,adb

on property:sys.boot_completed=1
    setprop persist.sys.usb.config mtp,adb
    setprop sys.usb.config mtp,adb
    start adbd

on property:sys.usb.config=mtp && property:sys.boot_completed=1
    setprop sys.usb.config mtp,adb
RC
  chown 0:0 "$DBG_RC"; chmod 0644 "$DBG_RC"
  if [[ $XATTR_OK -eq 1 ]]; then
    CTX="$(getfattr --only-values -n security.selinux "$DBG_RC_DIR" 2>/dev/null | tr -d '\0')"
    setfattr -n security.selinux -v "${CTX:-u:object_r:system_file:s0}" "$DBG_RC"
  fi
fi
info "product/etc/build.prop を更新"

# 5-4 device_features
mapfile -t FEATURE_XMLS < <(find "$FS/product/etc/device_features" -maxdepth 1 -name '*.xml' 2>/dev/null)
if [[ ${#FEATURE_XMLS[@]} -eq 0 ]]; then
  warn "product/etc/device_features/*.xml が見つかりません"
elif [[ -f "$FEATURES_RULES" ]]; then
  for x in "${FEATURE_XMLS[@]}"; do
    info "device_features: $(basename "$x")"
    python3 tools/features.py "$x" "$FEATURES_RULES"
  done
fi

# 5-5 Android 本体 (framework-res) の設定を上書きするオーバーレイ
#     ポート元の端末固有オーバーレイを消した代わりに、必要な値だけを入れる
OVERLAY_RES="${OVERLAY_ANDROID_RES:-config/overlay_android/res}"
if [[ "${BUILD_ANDROID_OVERLAY:-0}" == 1 && -d "$OVERLAY_RES" ]]; then
  OV_PKG="org.lyriqport.overlay.android"
  OV_DIR="$FS/product/overlay"
  OV_APK="$OV_DIR/LyriqPortAndroidOverlay.apk"
  KS="$ROOT/keys/overlay.jks"
  if [[ ! -f "$KS" ]]; then
    mkdir -p "$ROOT/keys"
    keytool -genkeypair -noprompt -keystore "$KS" -storepass android -keypass android -alias overlay \
      -keyalg RSA -keysize 2048 -validity 10000 -dname "CN=HyperOS port overlay" >/dev/null 2>&1
  fi
  mkdir -p "$OV_DIR/config"
  tools/build_overlay.sh "$OVERLAY_RES" "$OV_PKG" android "$OV_APK" "$KS" >/dev/null 2>&1 \
    || die "オーバーレイの作成に失敗しました (tools/build_overlay.sh を直接実行するとエラー内容が見られます)"
  chown 0:0 "$OV_APK"; chmod 0644 "$OV_APK"

  # isStatic の代わりに overlay/config/config.xml で「常に有効・変更不可」にする
  CFG="$OV_DIR/config/config.xml"
  ENTRY="    <overlay package=\"$OV_PKG\" enabled=\"true\" mutable=\"false\" />"
  if [[ -f "$CFG" ]]; then
    grep -q "$OV_PKG" "$CFG" || sed -i "s#</config>#$ENTRY\n</config>#" "$CFG"
  else
    printf '<?xml version="1.0" encoding="utf-8"?>\n<config>\n%s\n</config>\n' "$ENTRY" > "$CFG"
  fi
  chown -R 0:0 "$OV_DIR/config"; chmod 0755 "$OV_DIR/config"; chmod 0644 "$CFG"

  # 新しく作ったファイルにも product の SELinux ラベルを付ける
  if [[ $XATTR_OK -eq 1 ]]; then
    CTX="$(getfattr --only-values -n security.selinux "$OV_DIR" 2>/dev/null | tr -d '\0')"
    [[ -n "$CTX" ]] || CTX="u:object_r:system_file:s0"
    for f in "$OV_APK" "$OV_DIR/config" "$CFG"; do setfattr -n security.selinux -v "$CTX" "$f"; done
  fi
  info "オーバーレイ: LyriqPortAndroidOverlay.apk ($OVERLAY_RES の値を適用)"
fi

# 5-6 条件付きオーバーレイの確認
#     requiredSystemPropertyName/Value が付いたオーバーレイは、その値のプロパティが無いと無効になる
info "条件付きオーバーレイの確認"
ALL_PROPS="$WORK/all_props.txt"
{
  cat "$FS/system/system/build.prop" "$FS/system_ext/etc/build.prop" "$FS/product/etc/build.prop" 2>/dev/null
  for bp in /build.prop /etc/build.prop; do
    for img in vendor odm; do
      [[ -f "$WORK/base_img/$img.img" ]] && { img_cat "$WORK/base_img/$img.img" "$bp" || true; }
    done
  done
} | grep -v '^#' | grep '=' > "$ALL_PROPS" || true
prop_value() { { grep -F "$1=" "$ALL_PROPS" || true; } | awk -v k="$1" 'index($0, k "=") == 1' | tail -1 | cut -d= -f2-; }
MISSING_OV=0
while IFS= read -r -d '' apk; do
  # 読めない APK があっても止まらない (古い aapt が新しい形式に未対応の場合など)
  tree="$( { aapt dump xmltree "$apk" AndroidManifest.xml 2>/dev/null || true; } | awk '/E: overlay/{f=1; next} f && /E: /{f=0} f')"
  name="$(grep -o 'requiredSystemPropertyName([^)]*)="[^"]*"' <<<"$tree" | sed 's/.*="\(.*\)"/\1/' || true)"
  [[ -n "$name" ]] || continue
  want="$(grep -o 'requiredSystemPropertyValue([^)]*)="[^"]*"' <<<"$tree" | sed 's/.*="\(.*\)"/\1/' || true)"
  have="$(prop_value "$name")"
  if [[ "$have" != "$want" ]]; then
    MISSING_OV=1
    info "  無効になる: ${apk#"$FS"/}  (必要: $name=$want / 現在: ${have:-未設定})"
  fi
done < <(find "$FS/product" "$FS/system_ext" "$FS/system/system" -path '*overlay*' -name '*.apk' -print0 2>/dev/null)
[[ $MISSING_OV -eq 1 ]] && info "  必要なものは config/lyriq_props.prop にプロパティを追加すると有効になります" \
  || info "  すべて条件を満たしています"

# ------------------------------------------------------------
# 6. EROFS イメージを作り直す
# ------------------------------------------------------------
log "6/7 イメージを作成"
FC_ARGS=()
if [[ $XATTR_OK -eq 0 ]]; then
  cat "$FS/system/system/etc/selinux/plat_file_contexts" \
      "$FS/system_ext/etc/selinux/system_ext_file_contexts" \
      "$FS/product/etc/selinux/product_file_contexts" > "$WORK/file_contexts" 2>/dev/null || true
  FC_ARGS=(--file-contexts="$WORK/file_contexts")
fi
for p in $PORT_PARTITIONS; do
  [[ -d "$FS/$p" ]] || continue
  mp="/$p"; [[ "$p" == system ]] && mp="/"
  info "$p.img"
  mkfs.erofs --quiet -z"$EROFS_COMPRESS" -T 1230768000 --mount-point="$mp" "${FC_ARGS[@]}" \
    "$OUT/images/$p.img" "$FS/$p"
done
for p in $BASE_PARTITIONS; do
  [[ -f "$WORK/base_img/$p.img" ]] && mv "$WORK/base_img/$p.img" "$OUT/images/$p.img"
done

# ------------------------------------------------------------
# 7. 書き込みスクリプト
# ------------------------------------------------------------
log "7/7 書き込みスクリプトを作成"
LOGICAL=""
for p in $PORT_PARTITIONS $BASE_PARTITIONS; do
  [[ -f "$OUT/images/$p.img" ]] && LOGICAL+="$p "
done
LOGICAL="${LOGICAL% }"

# super の空き容量チェック (A スロットのグループ上限と比較)
TOTAL=0
for p in $LOGICAL; do
  sz=$(stat -c %s "$OUT/images/$p.img")
  TOTAL=$((TOTAL + sz))
  info "$(printf '%-12s %6d MiB' "$p" $((sz / 1048576)))"
done
GROUP="$(jq -r '.partitions[] | select(.name=="vendor_a" or .name=="vendor") | .group' "$SUPER_INFO" | head -1)"
GROUP_MAX="$(jq -r --arg g "$GROUP" '.groups[] | select(.name==$g) | .maximum_size' "$SUPER_INFO")"
GROUP_MAX="${GROUP_MAX:-0}"
SUPER_SIZE="$(jq -r '.block_devices[0].size' "$SUPER_INFO")"
SUPER_DATA_START="$(jq -r '.block_devices[0].first_logical_sector * 512' "$SUPER_INFO")"
LIMIT=$((SUPER_SIZE - SUPER_DATA_START))
LIMIT_NAME="super 全体"
if [[ "$GROUP_MAX" -gt 0 && "$GROUP_MAX" -lt "$LIMIT" ]]; then LIMIT="$GROUP_MAX"; LIMIT_NAME="グループ $GROUP の上限"; fi
info "合計: $((TOTAL / 1048576)) MiB / ${LIMIT_NAME}: $((LIMIT / 1048576)) MiB (super: $((SUPER_SIZE / 1048576)) MiB)"
jq -r '.groups[] | "    グループ \(.name): 上限 \(.maximum_size / 1048576 | floor) MiB"' "$SUPER_INFO"
if [[ "$TOTAL" -gt "$LIMIT" ]]; then
  warn "super に $(((TOTAL - LIMIT) / 1048576)) MiB 入りきりません。このままでは書き込みに失敗します"
  warn "  config/debloat.list で削除するアプリを増やしてから作り直してください"
fi

sed -e "s|@LOGICAL@|$LOGICAL|" -e "s|@CODENAME@|$TARGET_CODENAME|" \
    -e "s|@PORT_INFO@|$PORT_DEVICE $PORT_VERSION|" \
    flash/flash_all.bat.in \
  | awk -v f="$FIRMWARE_BAT" '$0 == "@FIRMWARE_FLASH@" { while ((getline l < f) > 0) print l; next } { print }' \
  | sed 's/$/\r/' > "$OUT/flash_all.bat"
cp flash/README_FLASH.txt "$OUT/" 2>/dev/null || true
cat > "$OUT/build_info.txt" <<EOF
target   : $TARGET_CODENAME ($TARGET_MODEL)
port     : $PORT_DEVICE $PORT_VERSION (SDK $PORT_SDK)
vendor   : sepolicy $VENDOR_SEPOLICY
logical  : $LOGICAL
built    : $(date -Iseconds)
EOF
chown -R "${SUDO_UID:-0}:${SUDO_GID:-0}" "$OUT"
rm -rf "$WORK"

log "完了: $OUT"
cat <<EOF
    Windows にコピーして書き込みます:
      cp -r "$OUT" /mnt/c/Users/<ユーザー名>/Desktop/
    その後、コピーしたフォルダの flash_all.bat を実行してください。
EOF
