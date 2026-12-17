#!/bin/bash
# qiran-swap.sh：把 GPU 驅動換成 QiRanChenk vcn 分支（qiran-build.sh 編好的），先不開 VCN、不裝解碼器。
#   換的東西（全部先備份）：
#     ESP  EFI/OC/Kexts/PhxBringup.kext      → vcn build 47 + FW13 拓撲
#     ESP  config.plist boot-args             → 加 -phxscaleoff（它的縮放表是 2560×1600 面板的，不適用 2256×1504）
#     系統 /Library/Extensions/PhxAccel.kext  → vcn 分支，重建 Auxiliary KC（/Users/Shared/gpu/kinst.sh）
#     系統 PhxGPU/NVMTLDriver.bundle 的 NVMTLDriver → wujie-vcn 分支，重新簽章
#   不動：phxboot.sh、mesboot、phxctl、系統的 libvulkan_radeon.dylib、nvrm610.conf、其他 kext。CachyOS 不經過 OpenCore，不受影響。
#   另外在 ESP 放 config.plist.qiran-rescue（= 新 config + -phxbringupoff -phxacceloff，GPU 完全不碰），救援用，不會被載入。
#
# 用法：
#   sudo sh -c 'mkdir -p /tmp/int; diskutil mount -mountPoint /tmp/int disk0s1; bash /Users/kaoru/fw13-hackintosh/vcn/qiran-swap.sh'
#   sudo sh -c 'mkdir -p /tmp/int; diskutil mount -mountPoint /tmp/int disk0s1; bash /Users/kaoru/fw13-hackintosh/vcn/qiran-swap.sh --restore'
#   測試：DRYRUN=1 ESP=<假 ESP> SYS=<假根目錄> bash qiran-swap.sh
set -euo pipefail
ESP=${ESP:-/tmp/int}; SYS=${SYS:-}; DRYRUN=${DRYRUN:-0}
OC=$ESP/EFI/OC; P=$OC/config.plist
W=${W:-/Users/kaoru/vcn-build}
NB=$W/nullarc/src/phxbringup/build/PhxBringup.kext
NA=$W/nullarc/src/phxaccel/build/PhxAccel.kext
NP=$W/plugin/src/nmplugin/NVMTLDriver.new
KX=$OC/Kexts/PhxBringup.kext
AC=$SYS/Library/Extensions/PhxAccel.kext
H=$SYS/System/Library/CoreServices/CoreTypes.bundle/Contents/Library/PhxGPU/NVMTLDriver.bundle
BK=$SYS/Users/Shared/gpu/backup/pre-qiran
TAG=1217a
PB=${PB:-/usr/libexec/PlistBuddy}
KEY=":NVRAM:Add:7C436110-AB2A-4BBB-A880-FE41995C9F82:boot-args"
WANT_B=${WANT_B:-eb23869ff83c6033} WANT_A=${WANT_A:-466448e4521d8302} WANT_P=${WANT_P:-95a93feed33b8c48}
sha(){ shasum -a 256 "$1" | cut -c1-16; }

if [ "$DRYRUN" != 1 ]; then
  [ "$(id -u)" = 0 ] || { echo "請用 sudo 執行"; exit 1; }
  mount | grep -q "/dev/disk0s1 on /private/tmp/int" || { echo "ESP 沒有掛在 /tmp/int"; exit 1; }
fi
kc(){ if [ "$DRYRUN" = 1 ]; then echo "  (dry run：略過 Aux KC 重建)"; else BK=/Users/Shared/gpu/backup /Users/Shared/gpu/kinst.sh; fi; }
sign(){ if [ "$DRYRUN" = 1 ]; then echo "  (dry run：略過簽章)"; else codesign --force --sign - "$H" >/dev/null 2>&1; codesign --verify --strict "$H" && echo "  外掛簽章 ok"; fi; }

if [ "${1:-}" = "--restore" ]; then
  [ -f "$BK/manifest.txt" ] || { echo "找不到備份 $BK"; exit 1; }
  echo "== 還原（備份：${BK}）"
  rm -rf "$KX"; ditto "$BK/PhxBringup.kext" "$KX"
  cp "$OC/config.plist.bak-$TAG" "$P"
  rm -rf "$AC"; ditto "$BK/PhxAccel.kext" "$AC"; [ "$DRYRUN" = 1 ] || { chown -R root:wheel "$AC"; chmod -R go-w "$AC"; }
  cp "$BK/NVMTLDriver" "$H/Contents/MacOS/.n"; mv "$H/Contents/MacOS/.n" "$H/Contents/MacOS/NVMTLDriver"
  sign; kc
  echo "現在：PhxBringup $(sha "$KX/Contents/MacOS/PhxBringup")  PhxAccel $(sha "$AC/Contents/MacOS/PhxAccel")  NVMTLDriver $(sha "$H/Contents/MacOS/NVMTLDriver")"
  echo "備份時：$(tr '\n' ' ' < "$BK/manifest.txt")"
  echo "已還原，重開機生效。"; exit 0
fi

echo "== 0. 檢查"
[ "$(sha "$NB/Contents/MacOS/PhxBringup")" = $WANT_B ] || { echo "新 PhxBringup sha 不符，停止"; exit 1; }
[ "$(sha "$NA/Contents/MacOS/PhxAccel")" = $WANT_A ] || { echo "新 PhxAccel sha 不符，停止"; exit 1; }
[ "$(sha "$NP")" = $WANT_P ] || { echo "新 NVMTLDriver sha 不符，停止"; exit 1; }
for f in "$KX/Contents/MacOS/PhxBringup" "$AC/Contents/MacOS/PhxAccel" "$H/Contents/MacOS/NVMTLDriver" "$P"; do
  [ -f "$f" ] || { echo "找不到 ${f}，停止"; exit 1; }; done
OLD=$($PB -c "Print $KEY" "$P")
case " $OLD " in *" -phxscaleoff "*) echo "boot-args 已經有 -phxscaleoff，停止：$OLD"; exit 1;; esac
[ "$DRYRUN" = 1 ] || [ -x /Users/Shared/gpu/kinst.sh ] || { echo "找不到 /Users/Shared/gpu/kinst.sh，停止"; exit 1; }
RESUME=0
if [ "${1:-}" = "--resume" ]; then
  # 上次備份做完、還沒替換任何東西就停了：確認現況跟備份一模一樣，才跳過備份接著做
  M=$(printf 'PhxBringup %s\nPhxAccel %s\nNVMTLDriver %s\nboot-args %s\n' "$(sha "$KX/Contents/MacOS/PhxBringup")" \
    "$(sha "$AC/Contents/MacOS/PhxAccel")" "$(sha "$H/Contents/MacOS/NVMTLDriver")" "$OLD")
  [ "$M" = "$(cat "$BK/manifest.txt" 2>/dev/null)" ] || { echo "現況跟備份 manifest 不同（或沒有 manifest），不續跑，停止"; exit 1; }
  cmp -s "$P" "$P.bak-${TAG}" && cmp -s "$P" "$BK/config.plist.bak-${TAG}" || { echo "config.plist 跟備份不同，停止"; exit 1; }
  for f in "$BK/PhxBringup.kext/Contents/MacOS/PhxBringup" "$BK/PhxAccel.kext/Contents/MacOS/PhxAccel" "$BK/NVMTLDriver" "$OC/PhxBringup.kext.pre-qiran/Contents/MacOS/PhxBringup"; do
    [ -f "$f" ] || { echo "備份缺 ${f}，停止"; exit 1; }; done
  [ ! -e "$OC/config.plist.qiran-rescue" ] || { echo "已經有 config.plist.qiran-rescue，可能已經替換過，停止"; exit 1; }
  RESUME=1; echo "  備份完整且現況沒變，從第 2 步繼續"
else
  [ -e "$BK" ] && { echo "${BK} 已存在，停止（備份做完但中斷用 --resume；要還原用 --restore）"; exit 1; }
  [ -e "$P.bak-${TAG}" ] && { echo "config.plist.bak-${TAG} 已存在，停止"; exit 1; }
fi
echo "  新檔 sha 都對；目前 PhxBringup $(sha "$KX/Contents/MacOS/PhxBringup")、PhxAccel $(sha "$AC/Contents/MacOS/PhxAccel")、NVMTLDriver $(sha "$H/Contents/MacOS/NVMTLDriver")"

if [ $RESUME = 0 ]; then
echo "== 1. 備份 → ${BK}"
mkdir -p "$BK"
ditto "$KX" "$BK/PhxBringup.kext"
ditto "$AC" "$BK/PhxAccel.kext"
cp -p "$H/Contents/MacOS/NVMTLDriver" "$BK/NVMTLDriver"
cp -p "$P" "$P.bak-$TAG"; cp -p "$P" "$BK/config.plist.bak-$TAG"
ditto "$KX" "$OC/PhxBringup.kext.pre-qiran"
if [ "$DRYRUN" != 1 ] && [ -d /Users/kaoru/EFI-backup ]; then
  cp "$P" "/Users/kaoru/EFI-backup/config.plist.bak-$TAG"; chown kaoru:staff "/Users/kaoru/EFI-backup/config.plist.bak-$TAG"; fi
printf 'PhxBringup %s\nPhxAccel %s\nNVMTLDriver %s\nboot-args %s\n' "$(sha "$KX/Contents/MacOS/PhxBringup")" \
  "$(sha "$AC/Contents/MacOS/PhxAccel")" "$(sha "$H/Contents/MacOS/NVMTLDriver")" "$OLD" > "$BK/manifest.txt"
echo "  config.plist.bak-${TAG}（ESP、${BK}、~/EFI-backup）、EFI/OC/PhxBringup.kext.pre-qiran"
fi

echo "== 2. ESP：PhxBringup.kext、boot-args"
rm -rf "$KX"; ditto "$NB" "$KX"
$PB -c "Set $KEY $OLD -phxscaleoff" "$P"
plutil -lint "$P"
cp -p "$P" "$OC/config.plist.qiran-rescue"
$PB -c "Set $KEY $OLD -phxscaleoff -phxbringupoff -phxacceloff" "$OC/config.plist.qiran-rescue"
plutil -lint "$OC/config.plist.qiran-rescue"
echo "  boot-args：$($PB -c "Print $KEY" "$P")"
echo "  config 差異（應只有 boot-args 一行）："
diff <(plutil -convert xml1 -o - "$P.bak-$TAG") <(plutil -convert xml1 -o - "$P") || true

echo "== 3. PhxAccel → Aux KC"
rm -rf "$AC"; ditto "$NA" "$AC"; [ "$DRYRUN" = 1 ] || { chown -R root:wheel "$AC"; chmod -R go-w "$AC"; }
kc

echo "== 4. Metal 外掛"
cp "$NP" "$H/Contents/MacOS/.n"; [ "$DRYRUN" = 1 ] || { chown root:wheel "$H/Contents/MacOS/.n"; chmod 755 "$H/Contents/MacOS/.n"; }
mv "$H/Contents/MacOS/.n" "$H/Contents/MacOS/NVMTLDriver"
sign

echo ""
echo "完成：PhxBringup $(sha "$KX/Contents/MacOS/PhxBringup")  PhxAccel $(sha "$AC/Contents/MacOS/PhxAccel")  NVMTLDriver $(sha "$H/Contents/MacOS/NVMTLDriver")"
echo "VCN 還沒開、解碼器沒裝。卸載 ESP（sudo diskutil unmount /tmp/int）後重開機。"
