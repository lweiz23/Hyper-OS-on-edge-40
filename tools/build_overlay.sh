#!/usr/bin/env bash
# ============================================================
#  静的 RRO (Runtime Resource Overlay) APK を作って署名する
#
#  tools/build_overlay.sh <res フォルダ> <オーバーレイのパッケージ名> <対象パッケージ> <出力 .apk> <keystore>
#
#  必要: aapt, zipalign, apksigner, android-sdk-platform-23 (android.jar)
#  android.jar は属性 ID (targetPackage など) の解決だけに使います。公開属性 ID は全 Android で共通。
#  isStatic は API 23 に無いため、有効化は product/overlay/config/config.xml で行います (port.sh)。
# ============================================================
set -euo pipefail
RES="$1"; PKG="$2"; TARGET="$3"; OUT="$4"; KS="$5"
ANDROID_JAR="${ANDROID_JAR:-/usr/lib/android-sdk/platforms/android-23/android.jar}"
[[ -f "$ANDROID_JAR" ]] || { echo "android.jar がありません: $ANDROID_JAR (bash scripts/setup_wsl.sh を実行)" >&2; exit 1; }
[[ -f "$KS" ]] || { echo "署名鍵がありません: $KS (bash scripts/setup_wsl.sh を実行)" >&2; exit 1; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
cat > "$T/AndroidManifest.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="$PKG">
    <overlay android:targetPackage="$TARGET" android:priority="999" />
    <application android:hasCode="false" />
</manifest>
XML
aapt package -f -M "$T/AndroidManifest.xml" -S "$RES" -I "$ANDROID_JAR" \
     --min-sdk-version 29 --target-sdk-version 34 --version-code 1 --version-name 1.0 \
     -F "$T/unsigned.apk"
zipalign -p -f 4 "$T/unsigned.apk" "$T/aligned.apk"
apksigner sign --v4-signing-enabled false --ks "$KS" --ks-pass pass:android --key-pass pass:android --ks-key-alias overlay \
     --out "$OUT" "$T/aligned.apk" 2>/dev/null
apksigner verify "$OUT" 2>/dev/null
