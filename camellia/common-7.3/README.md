# Camellia / Android 18 common 7.3 换机构建

最新 6.6 同步范围、逐项处理及分离构建适配见
[修复同步记录](UPSTREAM-6.6.md)。

## OS 3 Wi-Fi 连接统计兼容 / Station statistics compatibility

`nl80211-legacy-station-info.patch` 保留 `NL80211_ATTR_STA_INFO` 的历史无标志
编码，覆盖普通和每链路的连接统计。OS3.0.311 的 `wificond` 直接比较属性编号，
不能识别带 `NLA_F_NESTED` 标志的回复；旧格式恢复后可读取实际信号和收发速率。
修复前系统反复把 Wi-Fi 评分降至 49，主动断开后重连。该修改属于 Common 的
`cfg80211.ko`，不需要更改内核配置、厂商 Wi-Fi 固件或关闭弱网检测。

`build.sh kernel` 会自动应用此补丁和已有固件权限兼容补丁，允许已应用的状态并
拒绝其他 Common 修改。现有构建可只重编匹配的 `cfg80211.ko`；替换前必须核对
导出 CRC、模块依赖和 Image/Module.symvers，不能混用其他 Common 版本的模块。
camellia 的 A 槽 OS 3 已启动并恢复正常信号、速率和评分；长时间使用、camellian
及 OS 4 仍需分别验证。

The patch restores the historical unflagged station-statistics attribute for
legacy Android `wificond` parsers. Only `cfg80211.ko` changes; the kernel Image,
configuration, vendor drivers and firmware remain unchanged. The OS 3 device
test restored valid RSSI, link rates and score. Longer use, camellian and OS 4
require separate validation.

## Rust Binder 配置恢复与 A 槽验证

`kernel.config` 保存本轮实机验证的完整 Common 配置。构建使用该配置执行
`olddefconfig`，先检查 Rust 工具链、OpenSSL 和 pahole，再核对 Rust Binder、
Rust Ashmem、inline helpers、模块 CRC、模块签名和 BTF 兼容选项。缺失依赖或
关键配置时立即停止，避免产出缺少 Binder 的内核。固定 Common 提交的版本后缀
也会在导出产物前检查。模块必须与同一次构建的 Image 和 Module.symvers 配套，
CI 继续通过 audit.py 核对实际 ELF 导入和导出的 CRC。

恢复后的 Image 为 44,630,528 字节，嵌入配置与本文件一致。复用正常版 ramdisk
和 DTB，273 个模块的 16,758 项导入校验通过。A 槽实机启动完成，确认运行新编译
的内核；观察至开机 161.62 秒未重启，273 个模块全部加载。用户确认桌面和触控
正常。本轮未做视频播放、音频听感和无线连接专项验证。

实测 boot 镜像 SHA256：
`b91cbea71411017f88bd9a10f356e761b76892529513b528c9fb88a33ccbf130`。
构建时间戳和临时签名密钥会使后续编译的镜像摘要不同。

## FT8722 C-PHY 与 AW87559 接线修正

按 6.6 提交 `1fde961` 移植 FT8722 面板使用的 C-PHY 时序。该修复让 DSI 写入 `TIMECON2/3`，并使用与 camellia 原厂链路相同的时序值，针对 30 Hz 静态画面出现纵向颗粒的现象。另将 AW87559 节点的复位 GPIO 属性改成驱动 consumer API 对应的 `reset-gpios`。AW87559 预设驱动已在分支中，需用手机复测实际探测、外放和屏幕刷新率切换。

## SELinux 固件读取兼容与音频防崩溃

Android 16 设备策略已确认包含 `system` 类，但没有 `firmware_load`，且拒绝未知权限。内核现在只在当前 SID 为 kernel、且已加载策略确实缺少该权限时，回退到原有文件读取授权检查；文件仍须通过 `FILE__READ`，无文件的请求、其他 SID 和支持新权限的策略继续走原 AVC 检查。该兼容覆盖 WMT、FS1815 和 AW87559 等内核固件请求。

旧启动记录还出现 `mt_sgen_event` 对空 PMIC regmap 写入并崩溃。MT6359 codec 在父设备或 regmap 未就绪时会延后 probe；DAPM 回调也会拒绝无效 regmap，避免空指针重启。这个保护要与 Android 播放/录音测试一起验证，不能单凭编译通过判定声音已恢复。

GitHub Actions 对 `7.3` 和 `fix/**` 分支都构建固定 Google Common 7.3.1 源码及当前 7.3 配套模块。

## test10 离线候选版，FT8722 声音和无线初始化

基于 test09，保留同一官方 Image、DTB、120 秒启动诊断和 SELinux 设置。旧系统日志曾记录 FS1815 和 WMT 配置读取失败。当前设备报告无声、Wi-Fi 和蓝牙不可用，仍需 test09 / test10 同机日志确认原因。

构建前可设置 `CAMELLIA_BOARD_DATA` 为该机已核对的 vendor/firmware 目录，含 `fs1815.fsm` 和 `WMT_SOC.cfg`。board_data.py 按 SHA256 绑定两份板级数据，任何不匹配都会终止构建。未设置时保留原来的外部读取路径。启用时，FS1815 同步初始化和 SoC WMT 初始化使用随模块编译的配置，仍由原驱动执行预设 CRC 和配置解析。其他无线固件、校准和连接路径均需实机验证。

本次本地构建用原版 common 源码和 modules_prepare，从 test09 Image 和 KO 的实际导出表恢复符号、命名空间和 CRC，逐项核对原包 16708 个导入后重编两个模块。因无原始 vmlinux，两个新模块跳过 BTF 生成。重打包复核 272 个模块、16709 项导入、1737 条硬依赖和 19 条可满足软依赖。test10 大小 65443840 字节，SHA256 为 `4712cf33046c03b518907a5499fde32957d6ddd154252ec2041fbeccc8e1bf06`。尚未刷入。需测试本机扬声器、听筒、Wi-Fi 实际联网和蓝牙配对及音频。

## test09 实机启动记录

2026-12-13，用户确认 Redmi Note 10 5G（MT6833，天马 FT8722）使用 test09 成功启动 Android。Google Common 7.3.1-4k 源码未改动。此次启动不代表所有外设和多次冷启动均已验证。此前一次复位原因未确定，早期日志显示 UI SOC 87%，触摸初始化及固件校验成功。

test09 镜像 SHA256 为 `77cf9971609c4eae59c9ffab7869f57e9f605ef8a06c5a0337babdc6c60bf1d7`。已核对 272 个模块、16708 项符号导入、1737 条硬依赖和 19 条可满足的软依赖。复现该诊断版时，仅对已确认 `LCM_name=dsi_panel_K19_36_02_0d_vdo` 的设备，在下方 boot 步骤前设置以下变量。诊断版会写入 expdb，若 120 秒检查时未发现 system_server，将请求重启到 bootloader。

```bash
export CAMELLIA_FT8722_ONLY=1 CAMELLIA_BOOTDIAG=1
export CAMELLIA_WDT_FASTBOOT=1 CAMELLIA_EXPDB_LOG=1
```

## 构建环境

Ubuntu 26.04 / WSL，LLVM 23.1.6，Rust 1.100.1 含 rust-src，bindgen 0.72.1，pahole 1.31。打包另需 Python 3.10+、pyelftools、mkbootimg、unpack_bootimg、dtc、fdtoverlay、kmod、cpio。PATH 优先选择同一套 LLVM，LIBCLANG_PATH 指向其 lib 目录。此主机 /usr/local/bin/llvm-config 包装脚本存在递归，构建 PATH 已排除该目录。

在 AstraCore-Kernel 的 7.3 分支干净检出中执行。本提交已包含厂商驱动和 GenieZone 适配，prepare 会检查补丁是否已应用，Google common 另行下载。WORK 选有足够空间的 Linux 文件系统，用绝对路径。

```bash
export WORK="$HOME/camellia-common-out"
export JOBS="$(nproc)"
bash camellia/common-7.3/build.sh kernel
bash camellia/common-7.3/build.sh prepare
bash camellia/common-7.3/build.sh extras
bash camellia/common-7.3/build.sh mtk
bash camellia/common-7.3/build.sh components
# 已确认 SHA256 的 Astra 7.3.0 #10，含完整固件与旧模块。
export STOCK_BOOT=/mnt/c/Users/Administor/Downloads/boot.img
bash camellia/common-7.3/build.sh boot
```

kernel 固定 [Google android18-7.3 提交](https://android.googlesource.com/kernel/common/+/f737500ce56abe03552e81a470e40e78f905e98f/)，版本 7.3.1-4k。使用随仓库保存的实测 kernel.config，并检查 Rust Binder、Ashmem 和模块兼容配置。可用 COMMON 指向同一提交的独立干净检出。内核产物位于 WORK/dist，厂商产物位于 WORK/vendor。modules.json 记录原 272 个模块的 Kbuild 路径，MTK 定时器已内置，ZRAM、zsmalloc、cfg80211 和 rfkill 使用 common 构建产物。mtk.mk 与 mtk.h 保存本轮厂商选项。

## test01 主机验证

- Google Common 原树 31823f80c92122a54373b2c0bb6eef1cbe56fa90。release 为 7.3.1-4k-gf737500ce56a，RUST、ANDROID_BINDER_IPC_RUST、DEBUG_INFO_BTF、MTK_TIMER、FUSE_FS、SECURITY_SELINUX 均为 y。Image SHA256 为 7121e49c945fe90bb823d270621f05d43ec65aa5aa12fdd35cebecc7bc58e2ae。
- 4 个 Common、10 个 extras、250 个 MTK、7 个组件模块。audit.py 读取 arm64 ELF 的扩展 CRC 和模块导出，结合真实 Module.symvers 核对 16615 项导入。depmod 的 System.map、Module.symvers 检查均无诊断。1734 条 modules.dep 依赖和 19 条可满足的软依赖已验证顺序。mt6685-core、memory_group_manager、apusys 与 #10 一样未提供，需要观察对应驱动日志。
- #10 输入 SHA256 为 80ab9b5e38193d1172b2de84e684afd7338abf1b804037ba21ff8b3e79d4ed8b。此基线用 repack.py 替换原 newc 模块目录内的 KO 和索引，删除重复 timer，保留 modules.options，更新 recovery 加载表。其余 3673 项逐字节核对一致。DTB 与输入相同。保留 #10 原始 OS 字段、cpuidle.off=1 和 0x40080000 内核地址。其他基线要求干净的 stock boot 和 raw ext4 vendor，不能直接套用带旧模块的其他改版 boot。
- 输出在 WORK/bootimg-gki.*/boot-7.3-test-B.img。test01 长度 65476608，SHA256 为 821dfd655b9a513ae32d639e3ae820ceb4da6b16684617fa1cc9e10ed24b8e2e。后续重编的时间戳和摘要可不同。字母 B 只是加载地址变体，不表示设备槽位。

## 待实机确认

- LK 不支持 fastboot boot。先确认设备代号、分区、恢复入口及当前 boot 的可靠备份。本次仅保存用户给出的 #10 基线，无设备回读。
- Common 内置 arm64.no32bit_el0，test01 在外部 bootargs 追加 id_aa64pfr0.el0=2。请实测 32 位服务、SELinux、UFS、显示、触摸、基带、Wi-Fi、声音、传感器及 GPU。sdcardfs 未移植，需结合目标 ROM 的 vold 和 MediaProvider 确认 FUSE、录音保存及应用隔离。
- VCU 在 VPUD 的 GET_OBJECT 等待循环处理 DMA-BUF 请求，超时 1 秒，需验证编解码并发和守护进程退出。温区使用 should_bind，需验证冷却设备、重配及背光上限。MT6360 和 USB 快充类型使用设备属性，未扩展 Common 的 power_supply 枚举，原有自定义 uevent 字段需要 ROM 侧复核。MMC 使用 Common 默认 CQE 恢复行为。
- SCP 在模块注册前处理 LK 的非 NUL 状态属性。AEE dumpable 查询返回 EOPNOTSUPP，MRDUMP 缺少内核偏移和精确节地址，GenieZone 无厂商退出通知，IRQ 诊断缺少 IPI 类型。部分厂商模块有编译警告和 MODULE_DESCRIPTION 缺失提示。

## test04 诊断镜像

test01 实机卡第一屏且无 ADB。test03 用户报告重启后进入 Recovery 未取得日志，尚不能确定复位原因。test04 仅替换 test03 的 mtk_wdt.ko 和启动参数。使用上文环境重新执行 mtk，再执行以下命令。

```bash
CAMELLIA_WDT_FASTBOOT=1 CAMELLIA_EXPDB_LOG=1 bash camellia/common-7.3/build.sh boot
python3 camellia/common-7.3/expdb_log.py --adb
# 已有完整分区备份时可离线提取
python3 camellia/common-7.3/expdb_log.py --image /path/to/expdb
```

仅在 MT6833、LK atag,boot 模式为 0 且诊断参数生效时启动计时。驱动探测后约 8 秒记录早期日志，失败时每 4 秒重试，约 55 秒记录末次日志。60 秒仍无 system_server 则请求 bootloader。硬件复位不保证进入 Fastboot。日志任务独立运行，若 UFS 卡死，重启不会等待日志落盘。

仅接受 GPT 名称 expdb、容量 40 MiB 的可写分区。24 MiB 和 28 MiB 偏移各占 2 MiB。仅写入全零或校验通过的本格式槽位。原厂日志未来可能占用这些位置，测试前应留存当前分区备份。每个槽以 4096 字节头开始，后接原始 printk 文本。提取工具核对头和正文 CRC。若本轮写入失败可能读到上次测试的内容，需对照日志时间和启动信息。未做实机写入验证。

## test05 启动诊断

test04 两次日志均在 vold 挂载 userdata 时等待 Keystore2。test05 保留 60 秒 bootloader 请求，在启用 CAMELLIA_EXPDB_LOG 和 CAMELLIA_WDT_FASTBOOT 时额外设置 CAMELLIA_BOOTDIAG=1。重编 mtk 后打包。使用原有 expdb_log.py 提取，检查 final.log 的 test05 标记、final-tasks.log 以及 logdr 状态。可用时生成 final-logcat.log。仅保留启动相关标签，不更改 SELinux。不要公开分享包含设备信息的原始分区。

调度事件记录 PID 1 直接子进程的 exec 和最后线程退出（合计上限 512 条），末次快照记录用户进程和部分关键任务的内核栈。logd 请求限时约 1 秒，可能因系统策略或服务尚未就绪失败。test04 的早期槽可能含超出正文的残留数据，保留该槽并报告混合版本。test05 写入前已将本次快照末尾清零。未实机验证。

### test06 and test07 (MT6833)

test06 restores the separate rpmb_dummy class for the MTK legacy RPMB core.
Its expdb shows rpmb_init completing, Keymaster still running at 58 s and
F2FS mounting dm-42 at 16.38 s. The K19_36_02_0d panel repeatedly reported
reset-gpios -517 and graphics.composer@2.1-service exited with SIGSEGV seven times.

test07 adds the matching Common drivers/gpio/gpio-shared-proxy.ko when
CONFIG_GPIO_SHARED_PROXY=m. The panel candidates share GPIO 86. Load the
proxy after pinctrl-mt6833 and before panel drivers. The split ramdisk now
contains 272 modules including this proxy and excluding timer-mediatek.
Both tests retain test05 diagnostic tags. Check the next dump for successful
DSI and DRM probes, touch IRQ registration and composer stability.

The 120s test07 build also restores musb_core's reference to the external
phy-generic.ko. In test06 adbd ran but mt_usb failed to get its USB PHY
with -19 and configfs could not bind a UDC. The final expdb snapshot runs
at 115s after arming, the system_server check at 120s and ping cutoff at
125s if the deadline is not cleared. USB enumeration needs device testing.

### test08 (FT8722 only)

test07 USB worked. The logcat had 22 DrmModeCrtc::getPlaneNum crashes.
The matched panel failed to get bias-gpios index 1 (-2) and FocalTech
failed to request its IRQ GPIO (-16). For the #10 split repack with
LCM_name=dsi_panel_K19_36_02_0d_vdo only, set CAMELLIA_FT8722_ONLY=1
to apply ft8722.dtso after verifying the stock DTB. The overlay disables
four alternative panels and Novatek touch, and connects DSI to panel4.
Leave this option unset for other displays. Check DSI, DRM, FTS and
composer on hardware before treating this as a confirmed fix.

### test09 (FT8722 only)

test08 reached Keyguard with working DSI and DRM. Its expdb lacked both
Camellia headers. The MTK SYS_KERNEL_LOG_DATA_RAW region showed FTS IRQ
request -16 and a sensors HAL palm_sensor_store -> fts_write Oops after
failed probe. test09 keeps the same DTB and switches FTS to managed GPIO
consumer lookup. Xiaomi callbacks are published only after successful
probe. Check GPIO ready, IRQ setup, input events and palm mode on hardware.
A separate displayfeature setRGBGain crash remains under investigation.
