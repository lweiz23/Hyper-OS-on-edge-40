#!/usr/bin/env bash
# ============================================================
#  WSL (Ubuntu 24.04 推奨) に移植用ツールを入れるスクリプト
#    bash scripts/setup_wsl.sh
#  - apt で基本ツールを導入
#  - erofs-utils を最新リリースからビルド (xattr/SELinux ラベル付き展開に 1.9 以降が必要)
#  - payload-dumper-go を最新リリースから導入
#  ツールは ./bin に入ります (システムは汚しません)。
# ============================================================
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
BIN="$ROOT/bin"
BUILD="$ROOT/.build"
mkdir -p "$BIN" "$BUILD"

# 固定したい場合は環境変数で指定: EROFS_UTILS_TAG=v1.9.4 bash scripts/setup_wsl.sh
EROFS_UTILS_TAG="${EROFS_UTILS_TAG:-}"
PAYLOAD_DUMPER_TAG="${PAYLOAD_DUMPER_TAG:-}"

if [[ "$ROOT" == /mnt/* ]]; then
  echo "エラー: Windows 側のドライブ ($ROOT) では作業できません。" >&2
  echo "  ext4 上でないと SELinux ラベル (xattr) が保存できず、起動しない ROM になります。" >&2
  echo "  例: cd ~ && git clone <このリポジトリ> && cd Hyper-OS-on-edge-40" >&2
  exit 1
fi

echo "==> apt パッケージを導入"
sudo apt-get update
sudo apt-get install -y \
  git curl wget unzip zip p7zip-full zstd lz4 brotli xz-utils python3 \
  android-sdk-libsparse-utils attr rsync file jq \
  aapt apksigner zipalign default-jre-headless android-sdk-platform-23 \
  build-essential autoconf automake libtool pkg-config \
  liblz4-dev liblzma-dev zlib1g-dev uuid-dev libzstd-dev libdeflate-dev libselinux1-dev

latest_tag() {  # $1 = git URL, $2 = タグの正規表現
  git ls-remote --tags --refs "$1" | awk -F/ '{print $3}' | grep -E "$2" | sort -V | tail -1
}

echo "==> erofs-utils"
[[ -n "$EROFS_UTILS_TAG" ]] || EROFS_UTILS_TAG="$(latest_tag https://github.com/erofs/erofs-utils.git '^v[0-9]+\.[0-9]+(\.[0-9]+)?$')"
echo "    バージョン: $EROFS_UTILS_TAG"
rm -rf "$BUILD/erofs-utils"
git clone -q --depth 1 --branch "$EROFS_UTILS_TAG" https://github.com/erofs/erofs-utils.git "$BUILD/erofs-utils"
(
  cd "$BUILD/erofs-utils"
  ./autogen.sh >/dev/null
  ./configure --prefix="$BUILD/erofs-install" --enable-lzma --with-selinux \
      --with-libzstd --with-libdeflate >/dev/null
  make -j"$(nproc)" >/dev/null
  make install >/dev/null
)
cp "$BUILD/erofs-install/bin/"{mkfs.erofs,fsck.erofs,dump.erofs} "$BIN/"
"$BIN/fsck.erofs" --help 2>&1 | grep -q -- '--\[no-\]xattrs' || {
  echo "エラー: この erofs-utils は --xattrs 展開に未対応です。1.9 以降を指定してください。" >&2; exit 1; }

echo "==> payload-dumper-go"
[[ -n "$PAYLOAD_DUMPER_TAG" ]] || PAYLOAD_DUMPER_TAG="$(latest_tag https://github.com/ssut/payload-dumper-go.git '^[0-9]+\.[0-9]+\.[0-9]+$')"
echo "    バージョン: $PAYLOAD_DUMPER_TAG"
case "$(uname -m)" in
  x86_64) ARCH=amd64 ;;
  aarch64) ARCH=arm64 ;;
  *) echo "未対応のアーキテクチャ: $(uname -m)" >&2; exit 1 ;;
esac
URL="https://github.com/ssut/payload-dumper-go/releases/download/${PAYLOAD_DUMPER_TAG}/payload-dumper-go_${PAYLOAD_DUMPER_TAG}_linux_${ARCH}.tar.gz"
curl -fL --retry 3 -o "$BUILD/pdg.tar.gz" "$URL"
tar -xzf "$BUILD/pdg.tar.gz" -C "$BUILD" payload-dumper-go
install -m 755 "$BUILD/payload-dumper-go" "$BIN/payload-dumper-go"

echo "==> オーバーレイ署名用の鍵"
mkdir -p "$ROOT/keys"
if [[ ! -f "$ROOT/keys/overlay.jks" ]]; then
  keytool -genkeypair -noprompt -keystore "$ROOT/keys/overlay.jks" -storepass android -keypass android \
    -alias overlay -keyalg RSA -keysize 2048 -validity 10000 -dname "CN=HyperOS port overlay" >/dev/null 2>&1
  echo "    keys/overlay.jks を作成"
else
  echo "    既存の keys/overlay.jks を使用"
fi

echo "==> 動作確認"
"$BIN/mkfs.erofs" --version 2>&1 | head -1 || true
"$BIN/payload-dumper-go" -h >/dev/null 2>&1 && echo "payload-dumper-go OK"
command -v simg2img >/dev/null && echo "simg2img OK"

# xattr が保存できるか (sudo で security.* を付けられるか) を確認
T="$(mktemp -d "$ROOT/.build/xattr.XXXX")"; touch "$T/f"
if sudo setfattr -n security.selinux -v "u:object_r:system_file:s0" "$T/f" 2>/dev/null \
   && sudo getfattr -n security.selinux "$T/f" >/dev/null 2>&1; then
  echo "xattr (SELinux ラベル) の保存 OK"
else
  echo "警告: このファイルシステムでは SELinux ラベルを保存できません。port.sh は file_contexts から付け直すモードで動きます。"
fi
sudo rm -rf "$T"

cat <<'MSG'

セットアップ完了。次の手順:
  1. 純正ファームと HyperOS ROM を input/ に置く (README 参照)
  2. sudo bash scripts/port.sh input/<純正ファーム>.zip input/<HyperOS ROM>.zip
MSG
