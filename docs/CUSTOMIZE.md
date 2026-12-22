# 软件包、feed 与源码定制

本文档说明如何增删软件包、追加 feed 和接入单包源码仓库。
返回 [项目 README](../README.md) 或 [文档索引](README.md)。

## 修改软件包

两款设备共用的软件包写入 `profiles/common/packages.txt`。设备专用的软件包写入 `profiles/<profile>/packages.txt`。

下面是三个可用的写法。

```text
luci-app-example
-luci-app-unwanted
+luci-app-explicit
```

含义：

- `luci-app-example`：启用该软件包。
- `-luci-app-unwanted`：禁用该软件包。
- `+luci-app-explicit`：显式启用该软件包。

如果需要追加原始 Kconfig 行，可以写入：

```text
configs/custom.config
```

QoSmate 三件套不在 `profiles/common/packages.txt` 中，由工作流的 `enable_qosmate`
开关通过 `scripts/generate-config.sh` 条件写入 `.config`；它默认关闭。

## 添加第三方源码

### 添加 OpenWrt feed

长期默认 feed 写入：

```text
feeds/third-party.feeds
```

个人维护或临时实验 feed 写入：

```text
feeds/custom.feeds
```

格式：

```text
src-git myfeed https://github.com/example/openwrt-packages.git;main
```

### 添加单包源码仓库

单包仓库写入：

```text
feeds/package-sources.conf
```

格式：

```text
<name> <repo-url> <ref> <destination-dir> <source-subdir>
```

`ref` 可写分支、标签或完整 40 位 commit SHA；`source-subdir` 可指向目录或单个文件。同一仓库和引用出现多次时，准备脚本只克隆一次。

当前默认单包源码：

- `mosdns`：`https://github.com/sbwml/luci-app-mosdns.git`
- `v2ray-geodata`：`https://github.com/sbwml/v2ray-geodata.git`
- `momo`：`https://github.com/nikkinikki-org/OpenWrt-momo.git`
- `qmodem`：从 `https://github.com/FUjr/QModem.git` 的 `main` 分支克隆整个仓库到 `package/custom/qmodem/`，供 M28C 编译 QModem Next 主程序、LuCI 管理页和附属服务。
- `mt5700m`：光影猫二代使用，从 `https://github.com/V1V112/luci-app-mt5700m.git` 的 `main` 分支提取 `luci-app-mt5700m/`，复制到 `package/custom/luci-app-mt5700m/`。
- `mt5700m-transport`：复用同一仓库和分支，提取 `mt5700m-transport/`，复制到 `package/custom/mt5700m-transport/`。
- 光影猫二代套件的三个包从 `main` 分支的一次克隆中提取，分别在 `package/custom/` 下编译。[光影猫二代 LuCI 仓库](https://github.com/V1V112/luci-app-photonicat2)
- `qosmate`：`https://github.com/hudra0/qosmate.git` 的 `main` 分支，复制到 `package/custom/qosmate/`；仅在 `enable_qosmate=true` 时下载。
- `luci-app-qosmate`：`https://github.com/hudra0/luci-app-qosmate.git` 的 `main` 分支，复制到 `package/custom/luci-app-qosmate/`；仅在 `enable_qosmate=true` 时下载，并应用 `patches/common/qosmate/` 的补丁补充 `luci-i18n-qosmate-zh-cn` 翻译包。
