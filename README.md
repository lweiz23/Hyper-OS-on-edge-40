# HyperOS on Motorola Edge 40

Xiaomi の HyperOS を **Motorola Edge 40 (コードネーム `lyriq`)** に移植するためのツール一式です。
作業は **Windows + WSL2 (Ubuntu)** で行い、端末への書き込みは Windows から行います。

> ⚠️ 非公式な改造です。文鎮化・データ消失・保証対象外になるリスクがあります。自己責任で行ってください。

## 仕組み

```
 Edge 40 純正ファーム (Android 15)          HyperOS ROM (Xiaomi の MediaTek 機)
 ├ vendor / odm / vendor_dlkm ... ──┐   ┌── system / system_ext / product / mi_ext
 ├ boot / init_boot / vendor_boot ──┤   │      ↓ 展開 → Edge 40 向けに書き換え → 再パック
 └ vbmeta                           ↓   ↓
                          out/<日付>/images/*.img + flash_all.bat
```

- **ハードウェアに依存する部分 (vendor・カーネル)** は Edge 40 純正をそのまま使います
- **OS 本体 (system 側)** を HyperOS に差し替えます (Project Treble の仕組み)
- mi_ext パーティションは Edge 40 の fstab では mount されないため、product などに統合します

## 「なるべく最新」にするための選び方

| 項目 | おすすめ | 理由 |
|---|---|---|
| ベース (Edge 40 純正) | **最新の Android 15 ファーム** | vendor が新しいほど新しい HyperOS が動きやすい。先に端末を最新までアップデートしておく |
| ポート元 HyperOS | **最新の安定版 HyperOS (3.x 系 / Android 16)** | |
| ポート元の端末 | **MediaTek Dimensity 搭載の Xiaomi 機**<br>例: Dimensity 8400-Ultra 機 (POCO X7 Pro / Redmi Turbo 4)、Dimensity 8300-Ultra 機 (Xiaomi 14T / POCO X6 Pro) | Edge 40 と同じ MediaTek 系なので、GPU ドライバやメディア周りの相性が良い |
| ツール | erofs-utils / payload-dumper-go の最新リリース | `setup_wsl.sh` が自動で最新版を取得 |

このリポジトリでは **ポート元に Xiaomi 17T の HyperOS ROM** を使う前提で進めます
(リカバリ ROM `.zip` / fastboot ROM `.tgz` のどちらでも可)。

ポート元のバージョンを上げたいときは、新しい ROM をダウンロードして `port.sh` を実行し直すだけです。

`port.sh` は、HyperOS の system に「Edge 40 の vendor の SELinux バージョン用のマッピング」が含まれているかを自動でチェックします。
「マッピングがありません」と出たら、その組み合わせは起動しない可能性が高いです。

## 必要なもの

- Windows 10/11 + **WSL2 (Ubuntu 24.04)** … WSL の空き容量 **40GB 以上**
- [Android SDK Platform-Tools](https://developer.android.com/tools/releases/platform-tools) (Windows 版、最新)
- Motorola USB ドライバ (Motorola Device Manager)
- **ブートローダーをアンロック済み**の Edge 40 (Motorola 公式サイトでアンロックコードを取得)
- Edge 40 純正ファーム (fastboot 用 zip)
  - Lenovo 公式の **Rescue and Smart Assistant** でダウンロードできます
    (`C:\ProgramData\RSA\Download\RomFiles\` に保存されます)
- HyperOS ROM (ポート元端末のリカバリ ROM `.zip` または fastboot ROM `.tgz`)

## 手順

### 0. 事前準備 (端末)

1. 端末を純正の最新版までアップデート
2. ブートローダーをアンロック
3. **純正ファームを必ず手元に保存** (戻すときに必要)

### 1. WSL にツールを入れる

WSL の Ubuntu を開き、**Linux 側のホーム (`~`) に** clone します。
`/mnt/c/...` (Windows のドライブ) では SELinux ラベルが保存できず、起動しない ROM になります。

```bash
cd ~
git clone https://github.com/lweiz23/Hyper-OS-on-edge-40.git
cd Hyper-OS-on-edge-40
bash scripts/setup_wsl.sh
```

### 2. ROM を置く

```bash
mkdir -p input
cp /mnt/c/ProgramData/RSA/Download/RomFiles/<純正ファーム>.zip input/
cp /mnt/c/Users/<ユーザー名>/Downloads/<HyperOS ROM>.zip input/
```

### 3. 設定を確認

`config/` の中身を必要に応じて編集します。

| ファイル | 内容 |
|---|---|
| `lyriq.conf` | 画面密度、使うパーティション、デバッグ ADB など |
| `lyriq_features.rules` | HyperOS の device_features (リフレッシュレート等) の書き換え |
| `lyriq_props.prop` | build.prop に追加するプロパティ |
| `debloat.list` | 削除するアプリ (動かない Xiaomi カメラなど) |
| `overlay_android/res/values/config.xml` | Android 本体の設定の上書き (自動で静的オーバーレイ APK になる)。HyperOS のホームを「最近使ったアプリ」の担当にする設定など |

初回は `lyriq.conf` の `DEBUG_ADB=1` にしておくと、起動しなかったときにログを取れます
(**普段使いでは必ず 0 に戻して作り直してください**。認証なしで ADB が使える状態になります)。

### 4. 移植を実行

```bash
sudo bash scripts/port.sh input/<純正ファーム>.zip input/<HyperOS ROM>.zip
```

`out/<日付>/` に `images/` と `flash_all.bat` ができます。

### 5. Windows にコピーして書き込む

```bash
cp -r out/<日付> /mnt/c/Users/<ユーザー名>/Desktop/hyperos-lyriq
```

1. Platform-Tools をコピーしたフォルダの中に `platform-tools` という名前で置く
2. Edge 40 を **電源 + 音量下** で bootloader に入れて USB 接続
3. `flash_all.bat` を実行 (yes と入力すると書き込み開始。**データは全消去**)

## 中国版 HyperOS に Google サービスを入れる

中国版の ROM には Google Play ストアなどが入っていません。グローバル版の ROM を一緒に指定すると、
Google 関連のアプリと権限設定を抜き出して追加します (`tools/add_gapps.sh`)。

```bash
sudo GAPPS_ROM=input/<グローバル版 ROM>.zip bash scripts/port.sh input/<純正ファーム>.zip input/<中国版 ROM>.zip
# Gmail・マップなども全部入れる場合 (super の容量に注意)
sudo GAPPS_ROM=input/<グローバル版 ROM>.zip GAPPS_MODE=full bash scripts/port.sh ...
```

- `minimal` (既定) で入るものは `config/gapps_minimal.list` で変更できます
- アプリはパッケージ名で判定し、中国版に同じものがあれば置き換えます
- Google のセットアップウィザードは HyperOS のセットアップとぶつかるので入れません
- 移植端末は Google の端末認証 (Play Integrity) に通らないことがあり、一部のアプリが使えない場合があります

## 起動しないとき

1. `DEBUG_ADB=1` で作り直して書き込み、ロゴ表示中に PC で:
   ```
   adb logcat -b all > logcat.txt
   ```
   `FATAL EXCEPTION`、`avc: denied`、`init: ... failed` などを探します
2. よくある原因
   - **SELinux のマッピング不足** → `port.sh` の警告を確認。ベースの純正ファームを最新にする / ポート元を変える
   - **super の容量不足** → `debloat.list` でアプリを削る
   - **ブートループ** → `adb logcat` で落ちているプロセスを特定
   - **ホームがセーフモードになる / ジェスチャーナビで落ちる** → `ro.miui.product.home=com.miui.home`
     (config/lyriq_props.prop に設定済み) が無いと `MiuiHomeLauncherResOverlay` が無効になり、
     「最近使ったアプリ」の担当 (config_recentsComponentName) が未設定になる。
     `port.sh` の「条件付きオーバーレイの確認」で無効になるオーバーレイを確認できる
   - **電波をつかめない (au など 3G 終了済みの回線)** → `ro.telephony.default_network=33,33`
     (config/lyriq_props.prop に設定済み) が効くのはデータ消去後の初回起動のみ。データを残した場合は
     `adb shell settings put global preferred_network_mode 33,33` と `preferred_network_mode1 33` を設定して再起動
   - **SMS が受信できない** (`no such column: sub_id` のログ) → 以前の OS の SMS データベースが残っている。
     `adb shell am start -a android.settings.APPLICATION_DETAILS_SETTINGS -d package:com.android.providers.telephony`
     で開いた画面から「データを消去」して再起動 (`pm clear` は HyperOS の制限で使えない)
   - **開発者向けオプションが落ちる** → `ro.debuggable=1` が原因だったため DEBUG_ADB では設定しない
   - OS の種類・バージョンを切り替えるときは書き込み時にデータ消去 (`yes`) を推奨
   - 自作の framework オーバーレイ (`BUILD_ANDROID_OVERLAY=1`) を入れたビルドは起動しなかったため既定で無効

## 既知の制限

- **カメラ**: Xiaomi 純正カメラは動きません (削除済み)。GCam 等を別途導入してください
- **画面内指紋**: Xiaomi 独自の FOD 演出は無効。指紋自体が動くかは要検証
- **Xiaomi 固有機能**: 赤外線、一部の省電力・パフォーマンス機能などは動作しません
- **OTA アップデート**: できません。新しい HyperOS は `port.sh` で作り直して書き込みます

## 純正に戻す

Rescue and Smart Assistant の「レスキュー」機能で純正ファームを書き込みます。

## ディレクトリ構成

```
config/            端末ごとの設定
scripts/setup_wsl.sh   WSL にツールを導入
scripts/port.sh        移植本体
tools/lpunpack.py      super.img の展開
tools/props.py         build.prop の編集
tools/features.py      device_features XML の編集
flash/                 Windows 用書き込みスクリプトのテンプレート
tests/                 ツールのテスト (python3 -m unittest discover -s tests)
```
