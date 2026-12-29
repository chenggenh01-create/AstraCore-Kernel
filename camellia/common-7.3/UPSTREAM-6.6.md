# camellia-6.6 修复同步记录

上游仓库：<https://github.com/SantiPT007/kernel_xiaomi_mt6833>，分支
`camellia-6.6`。本轮核对 `12ed2c55f068fe3196a952747ad3d2aec1c488df` 到
`2c217717c4d860e5b11e4b7e5fd6de91e6b63c28` 的全部 10 条提交。
目标为现有 `7.3` 分支，基线 `b9b1ef759`。

| 上游提交 | 处理 | 7.3 适配 |
| --- | --- | --- |
| `006ca53` | 同步 SD 卡检测修复 | 保留已有 `sdcard-hlact = <0>`，补齐 GPIO4 高电平有效的卡检测属性 |
| `a9d4c5a` | 同步 AAL 亮度修复 | CABC 不受支持时保留用户最近通知的亮度 |
| `f5cca6f` | 同步 USB 网络共享修复 | 两个 MTK RNDIS 模块同时加入清单、Common 分离构建映射和 ramdisk 插入流程 |
| `8492c91` | 同步 OTG 休眠修复 | MT6833 USB host 使用 `host-suspend-disable`，避免 s2idle 后无法恢复 |
| `674f794` | 同步 recovery 触控修复 | 面板驱动补充 recovery 触控休眠/唤醒；NT36672C 固件延时及 probe 完成保护适配本地代码 |
| `8c287e9` | 同步 FT8722 面板识别修复 | 模块从 `/chosen/bootargs` 读取面板名和 lockdown 信息，避免失效的 `__setup` |
| `2a7a9d3` | 同步启动调试参数清理 | 源码设备树删除 `initcall_debug`，保留旧 DTB 的打包路径也只移除此参数 |
| `eaee810` | 同步 Type-C host 枚举修复 | 不再声明 HNP 端口，角色切换仍由 TCPC 负责 |
| `16fe918` | 未移植，新增构建选项 | 当前使用完整实测 Common 配置及关键配置检查，没有引入任意 `EXTRA_CONFIG` 覆盖 |
| `2c21771` | 未移植，新增功能 | SUSFS/KernelSU 集成不属于本轮硬件驱动修复 |

## Common 分离构建的额外衔接

`mkboot.sh` 的已验证 #10 基底路径保留原 DTB，因此只修改厂商 DTS 不会使
板级修复生效。该路径现在额外应用 `device-fixes.dtso`，仅设置 SD 卡检测和
USB host 休眠属性，并保留已有 FT8722、GPIO shared proxy、音频接线及其他节点。
启动参数只清除 `initcall_debug` 项。

原 #10 ramdisk 没有 AW87559 和两个 MTK RNDIS 模块。`repack.py` 为缺失的新模块
分配不同 inode 并插入实际构建的文件；已经存在的新增模块直接替换。模块集合、
普通/恢复模式加载顺序、硬依赖和软依赖仍须通过原有检查。

本轮不修改固定 Common 提交、实测 `kernel.config`、Binder/Rust 配置和固件授权
兼容补丁。显示 C-PHY、FS16xx 共享复位、PMIC/clkbuf、耳机、USB/充电和电量计的
既有修复保留。

## 验证

已在正常版 DTB 上应用 overlay，并确认变化仅为 SD 卡检测极性和 USB host
休眠属性；原有 SD 卡电源属性已是正确值。已执行实际打包脚本的启动参数清理，
确认其他启动参数保持一致。

受影响的 11 个模块已在完整实测配置和固定 Common 的构建输出上编译、链接成功。
以正常版 273 个模块为基底，替换本轮模块并加入两个 RNDIS 模块后，275 个模块的
16,917 项导入符号通过实际 ELF CRC 核对；`depmod`、vermagic 和 GOT 重定位检查
通过，`mtk_rndis` 的 USB function alias 已确认。GKI Image 没有重新编译。

原 #10 格式的 ramdisk 插入路径验证通过：275 个模块字节与暂存目录逐一相同，
模块 inode 唯一，非模块内容保持一致。已包含新增模块的 ramdisk 再次打包后
解压内容完全一致；颠倒 RNDIS 依赖顺序会在创建输出前被拒绝。

这些检查不代替 SD 卡、USB 网络共享、OTG 休眠和 recovery 触控的实机测试。
