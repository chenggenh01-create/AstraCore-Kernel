#!/bin/bash
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${OUT:-$ROOT/out}"
[[ "$OUT" == /* ]] || OUT="$PWD/$OUT"
K="$ROOT"; DM="$ROOT/kernel_device_modules-6.6"
TC="${CLANG_BIN:?set CLANG_BIN (see build.sh)}"
MKBOOTIMG="${MKBOOTIMG:-$(command -v mkbootimg)}"
UNPACK="${UNPACK_BOOTIMG:-$(dirname "$MKBOOTIMG")/unpack_bootimg}"
STOCK_BOOT="${STOCK_BOOT:?set STOCK_BOOT to the original boot.img or Camellia Astra 7.3.0 #10}"
astra10=0
export CAMELLIA_WDT_FASTBOOT="${CAMELLIA_WDT_FASTBOOT:-0}"
export CAMELLIA_WDT_RECOVERY="${CAMELLIA_WDT_RECOVERY:-0}"
if [[ ${COMMON_SPLIT:-0} == 1 && $(sha256sum "$STOCK_BOOT" | cut -d' ' -f1) == 80ab9b5e38193d1172b2de84e684afd7338abf1b804037ba21ff8b3e79d4ed8b ]]; then
    astra10=1
else
    STOCK_VENDOR="${STOCK_VENDOR:?set STOCK_VENDOR to the raw ext4 vendor image}"
fi
[ -x "$MKBOOTIMG" ] || { echo "mkbootimg not found: set MKBOOTIMG" >&2; exit 1; }
DIST="$OUT/kernel"
IMAGE="$DIST/arch/arm64/boot/Image"
stage_args=()
W="$OUT/bootimg"
if [[ -n "${GKI_DIST:-}" ]]; then
    DIST="$(realpath "$GKI_DIST")"
    IMAGE="$DIST/Image"
    stage_args+=(--gki-dist "$DIST")
    W="$OUT/bootimg-gki"
    [[ ${COMMON_SPLIT:-0} == 1 ]] && stage_args+=(--split)
fi
REL="$(cat "$OUT/kernel/include/config/kernel.release")"
mkdir -p "$OUT"
W=$(mktemp -d "$W.XXXXXXXX")

"$UNPACK" --boot_img "$STOCK_BOOT" --out "$W/stock" > /dev/null

DTS="$DM/arch/arm64/boot/dts"; CPP=(cpp -nostdinc -undef -D__DTS__ -x assembler-with-cpp -I "$DM/include" -I "$K/include" -I "$K/scripts/dtc/include-prefixes" -I "$DTS" -I "$DTS/mediatek")
"${CPP[@]}" "$DTS/mediatek/mt6833.dts" -o "$W/mt6833.pre.dts"; dtc -q -@ -I dts -O dtb -o "$W/mt6833.dtb" "$W/mt6833.pre.dts"
"${CPP[@]}" "$DTS/mediatek/camellia.dts" -o "$W/camellia.pre.dts"; dtc -q -@ -I dts -O dtb -o "$W/camellia.dtbo" "$W/camellia.pre.dts"
fdtoverlay -i "$W/mt6833.dtb" -o "$W/camellia73.dtb" "$W/camellia.dtbo"

M="$W/stage/lib/modules/$REL"; mkdir -p "$M"
python3 "$ROOT/camellia/stage_modules.py" --kernel-out "$OUT/kernel" \
	--manifest "$ROOT/camellia/ramdisk-modules.txt" --stage "$M" \
	--strip "$TC/llvm-strip" "${stage_args[@]}"

if [[ ${COMMON_SPLIT:-0} == 1 ]]; then
    cp "$OUT/kernel"/modules.builtin{,.modinfo} "$M/"
    (cd "$M" && printf '%s\n' *.ko > modules.order)
    python3 "$ROOT/camellia/common-7.3/audit.py" "$M" "$DIST/Module.symvers"
fi
for table in System.map Module.symvers; do
    flag=-F
    [[ "$table" == Module.symvers ]] && flag=-E
    report="$W/depmod-$table.log"
    if ! depmod -e "$flag" "$DIST/$table" -b "$W/stage" "$REL" >"$report" 2>&1; then
        cat "$report" >&2
        exit 1
    fi
    if grep -Ei 'unknown symbol|disagrees about version|needs unknown|ERROR:' "$report" >&2; then
        exit 1
    fi
done
for ko in "$M"/*.ko; do
	if "$TC/llvm-readelf" -r "$ko" | grep -q -E 'R_AARCH64_(ADR_GOT_PAGE|LD64_GOT)'; then echo "GOT relocation in $(basename "$ko")" >&2; exit 1; fi
done
python3 - "$M" <<'PY'
import sys, os
d=sys.argv[1]; dep={}
for l in open(d+'/modules.dep'):
    k,v=l.split(':',1); dep[k.strip()]=v.split()
def norm(word):
    return word.removesuffix('.ko').replace('-', '_')
byname={norm(m.rsplit('/',1)[-1]):m for m in dep}
pre={}
for l in open(d+'/modules.softdep'):
    w=l.split()
    if len(w)<4 or w[0]!='softdep': continue
    owner=norm(w[1])
    mode=None
    for item in w[2:]:
        if item in ('pre:', 'post:'):
            mode=item
            continue
        other=norm(item)
        if other not in byname:
            print(f'Optional softdep absent: {owner} {mode} {other}')
            continue
        first,last=(other,owner) if mode=='pre:' else (owner,other)
        pre.setdefault(last,[]).append(first)
for m in dep:
    n=m.rsplit('/',1)[-1][:-3]
    if n.startswith('panel-') or n.startswith('camellia-'):
        pre.setdefault('mediatek_drm',[]).append(n.replace('-','_'))
pre.setdefault('timer_mediatek',[]).append('mtk_lpm_plat_v1_legacy')
order=[]; seen=set(); active=set()
def visit(m):
    if m in seen: return
    if m in active: raise ValueError(f"module dependency cycle at {m}")
    if m not in dep: raise ValueError(f"missing dependency {m}")
    active.add(m)
    for x in pre.get(m.rsplit('/',1)[-1][:-3].replace('-','_'),[]):
        if x in byname: visit(byname[x])
    for x in dep.get(m,[]): visit(x)
    active.remove(m)
    seen.add(m)
    order.append(m)
EARLY='''clk-common clk-mt6833 clk-fmeter-mt6833 clk-mt6833-bus clk-mt6833-i2c clk-mt6833-mmsys clk-mt6833-img
clk-mt6833-cam clk-mt6833-vcodec clk-mt6833-mfgcfg clk-mt6833-audiosys pinctrl-mtk-v2 pinctrl-mt6833 gpio-shared-proxy reset-ti-syscon
mtk-scpsys-mt6833 mtk_wdt mtk-pmic-wrap spmi-mtk-pmif mtk-spmi-pmic mt6397
mt6359p-regulator mt6315-regulator i2c-mt65xx mt6360-core mt6360-regulator mt635x-auxadc
nvmem_mtk-devinfo mtk_tinysys_ipi mtk-mbox mcupm sspm mtk-dvfsrc mtk-dvfsrc-start
ufs-mediatek-mod mtk-mmc'''.split()
if '1' in (os.environ['CAMELLIA_WDT_RECOVERY'], os.environ['CAMELLIA_WDT_FASTBOOT']):
    for name in ('mtk_wdt', 'reboot_mode', 'syscon_reboot_mode'):
        visit(byname[name])
for e in EARLY:
    if e.replace('-','_') in byname: visit(byname[e.replace('-','_')])
for m in sorted(dep): visit(m)
if len(order)!=len(dep) or len(byname)!=len(dep):
    raise ValueError("incomplete or ambiguous module order")
open(d+'/modules.load','w').write('\n'.join(order)+'\n')
PY
python3 "$ROOT/camellia/common-7.3/module_order.py" "$M"
if (( astra10 )); then
    cmp "$W/stock/dtb" "$W/camellia73.dtb"
    if [[ ${CAMELLIA_FT8722_ONLY:-0} == 1 ]]; then
        dtc -q -@ -I dts -O dtb -o "$W/ft8722.dtbo" "$ROOT/camellia/common-7.3/ft8722.dtso"
        fdtoverlay -i "$W/stock/dtb" -o "$W/camellia73.dtb" "$W/ft8722.dtbo"
    fi
    dtc -q -@ -I dts -O dtb -o "$W/device-fixes.dtbo" "$ROOT/camellia/common-7.3/device-fixes.dtso"
    fdtoverlay -i "$W/camellia73.dtb" -o "$W/device-fixes.dtb" "$W/device-fixes.dtbo"
    mv "$W/device-fixes.dtb" "$W/camellia73.dtb"
    read -ra bootargs <<< "$(fdtget -t s "$W/camellia73.dtb" /chosen bootargs)"
    clean_bootargs=()
    for argument in "${bootargs[@]}"; do
        [[ "$argument" == initcall_debug || "$argument" == initcall_debug=* ]] || clean_bootargs+=("$argument")
    done
    fdtput -t s "$W/camellia73.dtb" /chosen bootargs "${clean_bootargs[*]}"
    python3 "$ROOT/camellia/common-7.3/repack.py" "$W/stock/ramdisk" "$M" "$W/ramdisk.gz"
else
mkdir -p "$W/modrd/lib/modules"; cp "$M"/*.ko "$M"/modules.{dep,alias,softdep,load} "$W/modrd/lib/modules/"
[ -f "$M/modules.options" ] && cp "$M/modules.options" "$W/modrd/lib/modules/" || : > "$W/modrd/lib/modules/modules.options"
mkdir -p "$W/modrd/lib/firmware"
for f in focaltech_ts_fw_tianma.bin; do
	debugfs -R "dump /firmware/$f $W/modrd/lib/firmware/$f" "$STOCK_VENDOR" > /dev/null 2>&1
	[ -s "$W/modrd/lib/firmware/$f" ] || { echo "missing /vendor/firmware/$f in $STOCK_VENDOR" >&2; exit 1; }
done
(cd "$W/modrd" && find . | sort | cpio -o -H newc -R 0:0 2>/dev/null | gzip -9) > "$W/modules-ramdisk.cpio.gz"
cat "$W/stock/ramdisk" "$W/modules-ramdisk.cpio.gz" > "$W/ramdisk.gz"
fi
gzip -9 -c "$IMAGE" > "$W/Image.gz"

variants=("A 0x40000000" "B 0x40080000")
os_version=12.0.0
patch_level=2023-09
cmdline="bootopt=64S3,32N2,64N2 buildvariant=user log_buf_len=2M console=ttyS0,921600n1 firmware_class.path=/vendor/firmware"
if (( astra10 )); then
    variants=("B 0x40080000")
    # Preserve the exact packed OS field from this base. Restore AArch32 EL0 on MT6833.
    os_version=99.87.36
    patch_level=2127-12
    cmdline="bootopt=64S3,32N2,64N2 buildvariant=eng firmware_class.path=/vendor/firmware log_buf_len=2M cpuidle.off=1 id_aa64pfr0.el0=2"
fi
if [[ $CAMELLIA_WDT_FASTBOOT == 1 ]]; then
    [[ $astra10 == 1 && $CAMELLIA_WDT_RECOVERY == 0 ]] || { echo "Fastboot diagnostic requires #10 and no recovery timer" >&2; exit 1; }
    cmdline+=" camellia.wdt_fastboot=1"
    if [[ ${CAMELLIA_EXPDB_LOG:-0} == 1 ]]; then
        cmdline+=" camellia.expdb_log=1"
        if [[ ${CAMELLIA_BOOTDIAG:-0} == 1 ]]; then
            cmdline+=" camellia.bootdiag=1"
        fi
    fi
elif [[ $CAMELLIA_WDT_RECOVERY == 1 ]]; then
    (( astra10 )) || { echo "Recovery diagnostic requires Camellia #10" >&2; exit 1; }
    cmdline+=" camellia.wdt_recovery=1"
fi
for v in "${variants[@]}"; do
	set -- $v
	"$MKBOOTIMG" --header_version 2 --os_version "$os_version" --os_patch_level "$patch_level" \
		--kernel "$W/Image.gz" --ramdisk "$W/ramdisk.gz" --dtb "$W/camellia73.dtb" \
		--pagesize 0x800 --base 0 --kernel_offset "$2" --ramdisk_offset 0x51100000 \
		--second_offset 0 --tags_offset 0x47c80000 --dtb_offset 0x47c80000 --board "" \
		--cmdline "$cmdline" -o "$W/boot-7.3-test-$1.img"
    img="$W/boot-7.3-test-$1.img"
    size=$(stat -c %s "$img")
    (( size <= 67108864 )) || { echo "boot.img too big: $size" >&2; exit 1; }
    "$UNPACK" --boot_img "$img" --out "$W/check-$1" > "$W/header-$1.txt"
    cmp "$W/Image.gz" "$W/check-$1/kernel"
    cmp "$W/ramdisk.gz" "$W/check-$1/ramdisk"
    cmp "$W/camellia73.dtb" "$W/check-$1/dtb"
done
ls -l "$W"/boot-7.3-test-*.img; sha256sum "$W"/boot-7.3-test-*.img
