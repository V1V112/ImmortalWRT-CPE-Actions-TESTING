# QoSmate 软件包补丁

`luci-app-qosmate-zh-cn.patch` 为 `patches/common/qosmate/` 下唯一的补丁，
由 `scripts/prepare-packages.sh` 在克隆 `feeds/package-sources.conf` 中的源码后，
对 ImmortalWrt 源码树执行 `patch -p1` 应用。

## 为什么需要它

`hudra0/luci-app-qosmate` 当前 `main` 自带 `po/zh_Hans/qosmate.po`，但该仓库的手写
Makefile 没有像 LuCI feed 的 `luci.mk` 那样生成翻译包，因此简体中文不会进入固件。
补丁只做两件事：

- 声明 `PKG_BUILD_DEPENDS:=luci-base/host`，以便使用 LuCI feed 提供的 `po2lmo`；
- 增加 `luci-i18n-qosmate-zh-cn` 子包，把上游 `po/zh_Hans/qosmate.po` 编译安装为
  `/usr/lib/lua/luci/i18n/qosmate.zh-cn.lmo`。

补丁不修改上游的安装路径、服务默认值或运行逻辑。

## 来源与更新

- 后端：<https://github.com/hudra0/qosmate>，分支 `main`
  （2026-12-23 检查时提交 `b717f1ed99bd24b5b8300c51d86bb8cc29d736bd`）
- 前端：<https://github.com/hudra0/luci-app-qosmate>，分支 `main`
  （2026-12-23 检查时提交 `4f4bc567427b8679c750c5c7ceb85a5d0df9e95a`）
- 补丁目标：`package/custom/luci-app-qosmate/Makefile`

`feeds/package-sources.conf` 中的两个 QoSmate 条目跟踪 `main`，上游随时可能修改
`luci-app-qosmate/Makefile`：补丁无法应用时构建会在 `scripts/prepare-packages.sh`
阶段直接失败，需要在最新的 `luci-app-qosmate/Makefile` 上重新生成并验证本补丁；
如果上游已经开始用 `luci.mk` 生成翻译包，应删除本补丁和 `luci-i18n-qosmate-zh-cn`
的重复定义。

重新验证时可先克隆源码，再执行：

```sh
patch -p1 --dry-run -d <openwrt-dir> < patches/common/qosmate/luci-app-qosmate-zh-cn.patch
```

## 许可

上游 `luci-app-qosmate` 以 GPL-3.0-or-later 许可发布；本补丁只新增 Makefile 配方，
沿用上游许可。
