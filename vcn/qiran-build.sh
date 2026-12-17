#!/bin/bash
# qiran-build.sh：只編譯、不安裝。QiRanChenk/nullarc 的 VCN 硬解堆疊，加上 FW13 760M 拓撲。
#
#   kext（vcn 分支 96b2f8f）：PhxBringup（build 47 起，含 FW13 拓撲）、PhxAccel
#   Metal 外掛（wujie-vcn 分支 db8127c）：NVMTLDriver（會註冊 VideoToolbox 解碼器）
#   video/（vcn 分支）：libphxdec_hevc.dylib、FFmpeg、解碼用 RADV。約 2 GB、15–30 分鐘，會下載 Mesa／FFmpeg 等
#
# 輸出全部在 /Users/kaoru/vcn-build，系統、ESP、/Library 一律不碰；不需要 sudo。
# 用法：bash qiran-build.sh [MacKernelSDK 路徑，預設 ~/.mksdk]
set -euo pipefail
MKSDK=${1:-$HOME/.mksdk}
W=/Users/kaoru/vcn-build
VCN=96b2f8fffa3c80ad2e9bb926635c147d5c322174
PLUG=db8127cf7fd9cab1c655d362ca7a3464bca1b328
step(){ echo; echo "== $(date '+%T') $*"; }

[ "$(id -u)" != 0 ] || { echo "不要用 sudo 跑"; exit 1; }
[ -f "$MKSDK/Headers/IOKit/IOService.h" ] || { echo "找不到 MacKernelSDK：$MKSDK"; exit 1; }
mkdir -p "$W"

step "原始碼（固定 commit）"
if [ ! -d "$W/nullarc/.git" ]; then
  git clone -q https://github.com/QiRanChenk/nullarc "$W/nullarc"
fi
git -C "$W/nullarc" fetch -q origin vcn wujie-vcn
git -C "$W/nullarc" checkout -q --detach -f $VCN
git -C "$W/nullarc" clean -qfdx -e video/work -e video/out
[ -d "$W/plugin" ] || git -C "$W/nullarc" worktree add -q --detach "$W/plugin" $PLUG
git -C "$W/plugin" checkout -q --detach -f $PLUG
echo "vcn       $(git -C "$W/nullarc" rev-parse --short HEAD)"
echo "wujie-vcn $(git -C "$W/plugin" rev-parse --short HEAD)"

step "FW13 760M 拓撲（src/amd/phx_topology.h）"
# 值來自 CachyOS amdgpu 實測（gpu-topology/fw13-760m.json）：1002:15bf rev cb，f111:0006，
# 1 SE、2 SA、每 SA 6 CU、RB 4 條（遮罩 0x5）、8 CU（bitmap 0x3c / 0x33）
/usr/bin/python3 -I - "$W/nullarc/src/amd/phx_topology.h" <<'PY'
import sys
p = sys.argv[1]; s = open(p).read()
if "g_phx_fw13_760m" in s:
    print("已經加過"); sys.exit(0)
table = """static const struct phx_topology g_phx_fw13_760m = {
    PHX_TOPOLOGY_VERSION, PHX_TOPOLOGY_CAPTURED | PHX_TOPOLOGY_RUNTIME_READY,
    0x1002u, 0x15bfu, 0xcbu, 0xf111u, 0x0006u,
    1u, 2u, 6u, 4u, 0x5u, 8u,
    {
        {0x3cu, 0x33u, 0x0u, 0x0u},
        {0x0u, 0x0u, 0x0u, 0x0u},
        {0x0u, 0x0u, 0x0u, 0x0u},
        {0x0u, 0x0u, 0x0u, 0x0u}
    },
    {0, 0, 0}
};

static inline const struct phx_topology *phx_find_topology("""
match = "    if (subvendor == 0x103c && subdevice == 0x8c6a) return &g_phx_760m_default;\n"
anchor = "static inline const struct phx_topology *phx_find_topology("
assert s.count(anchor) == 1 and s.count(match) == 1, "phx_topology.h 跟預期不同，停止"
s = s.replace(anchor, table).replace(
    match, match + "    if (subvendor == 0xf111 && subdevice == 0x0006) return &g_phx_fw13_760m; /* Framework 13 AMD 760M */\n")
open(p, "w").write(s)
print("已加入 g_phx_fw13_760m")
PY

step "PhxBringup"
sh "$W/nullarc/src/phxbringup/build.sh" "$MKSDK"
step "PhxAccel"
sh "$W/nullarc/src/phxaccel/build.sh" "$MKSDK"

step "video/（Mesa、FFmpeg、解碼器）"
bash "$W/nullarc/video/build.sh"

step "Metal 外掛（wujie-vcn）"
sh "$W/plugin/src/nmplugin/build.sh" "$W/nullarc/video/work/Vulkan-Headers/include"

step "結果"
B=$W/nullarc/src/phxbringup/build/PhxBringup.kext/Contents/MacOS/PhxBringup
A=$W/nullarc/src/phxaccel/build/PhxAccel.kext/Contents/MacOS/PhxAccel
N=$W/plugin/src/nmplugin/NVMTLDriver.new
for f in "$B" "$A" "$N" "$W"/nullarc/video/out/libvulkan_radeon_vcn.dylib "$W"/nullarc/video/out/decoder/*.dylib; do
  printf '%s  %s\n' "$(shasum -a 256 "$f" | cut -c1-16)" "$f"
done
echo "PhxBringup build：$(grep -rhm1 -E 'define PHX_KEXT_BUILD' "$W/nullarc/src/phxbringup" || echo '?')"
echo "FW13 拓撲表在 binary 裡：$(python3 -c "import sys,struct;d=open(sys.argv[1],'rb').read();print('有' if struct.pack('<7I',1,3,0x1002,0x15bf,0xcb,0xf111,6) in d else '沒有')" "$B")"
echo "外掛會註冊解碼器：$(strings "$N" | grep -c 'phxdec: ') 處 phxdec 字串（應 > 0）"
echo "完成，什麼都沒安裝。"
