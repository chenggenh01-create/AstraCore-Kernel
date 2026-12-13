# Camellia / Android 18 common 7.3 换机构建

实验移植，尚未完成链接、打包及启动验证。构建机使用 Linux、Clang/LLVM 23.1.6、Rust 1.100.1（含 rust-src）、bindgen 0.73.2、pahole 1.32、libclang，以及内核常规构建依赖。确保 rustc、bindgen、pahole、openssl、ld.lld 都在 PATH。Rust 源码不在 sysroot 下时设置 RUST_LIB_SRC 指向 rust/library。

在 AstraCore-Kernel 的 7.3 分支干净检出中执行。prepare 会修改该检出中的厂商驱动和 GenieZone，Google common 另行下载。WORK 选有足够空间的 Linux 文件系统，用绝对路径。

```bash
export WORK="$HOME/camellia-common-out"
export JOBS="$(nproc)"
bash camellia/common-7.3/build.sh kernel
bash camellia/common-7.3/build.sh prepare
bash camellia/common-7.3/build.sh extras
bash camellia/common-7.3/build.sh mtk
bash camellia/common-7.3/build.sh components
```

kernel 固定 [Google android18-7.3 提交](https://android.googlesource.com/kernel/common/+/f737500ce56abe03552e81a470e40e78f905e98f/)，版本 7.3.1-4k。使用原始 gki_defconfig，检查 Rust Binder 和 BTF。可用 COMMON 指向同一提交的独立干净检出。内核产物位于 WORK/dist，厂商产物位于 WORK/vendor。modules.json 记录原 272 个模块的 Kbuild 路径，MTK 定时器已内置，ZRAM、zsmalloc、cfg80211 和 rfkill 使用 common 构建产物。mtk.mk 与 mtk.h 保存本轮厂商选项。

## 接力状态

- 原始源码树校验通过。换机时停止了主内核编译。首批 SCP、MRDUMP、AEE、UFS、GenieZone 等已编至 .o，尚需用 common 的 Module.symvers 完成 modpost。新脚本验证了语法和补丁在干净检出上的重复应用，全流程仍待验证。
- common-7.3-modules.diff 在 SCP 模块注册前处理 MT6833 上缺少结尾 NUL 的状态属性。AEE 的 dumpable 查询返回 EOPNOTSUPP，MRDUMP 缺少内核偏移和精确节地址，GenieZone 取消厂商退出通知。需要实机复测。
- gpu-common.diff 和 boot-dependencies.diff 处理 MIN/MAX、触摸和互连 Kbuild、ION 共享与 IRQ 诊断，尚待重编。IPI 类型不可用时返回 -1。
- 视频编解码仍缺 camellia_task_fd_install、camellia_task_close_fd、vb2_dma_contig_alloc_owned。sdcardfs 仍依赖 remount_mnt、alloc_mnt_idmap 和 security_path_chown，录音保存需验证 ROM 的 FUSE 路径。Root 不在此次移植范围。
- 当前脚本结束于模块构建。原 camellia/mkboot.sh 支持 GKI_DIST，但仍使用旧的 Kbuild 输出布局；换机版的分目录产物需要先完成归集、依赖与 CRC 校验。旧 Astra 7.3.0 的 KO 不能直接混入。LK 不支持 fastboot boot，本轮未刷机。
