# /usr/bin 二进制文件处理指南

## 概述

构建系统会对 `files/usr/bin/` 和私人配置仓库里的 `/usr/bin` 内容做智能处理：
无论是直接文件、目录还是压缩包，都会自动选出最适合路由器的可执行文件，
安装到固件 `/usr/bin/` 并设置执行权限。

本地 `files/usr/bin/` 的优先级最高：本地已有的文件不会被私人仓库覆盖。

## 快速参考

### 场景 1：压缩包

```text
files/usr/bin/myapp.tar.gz
├── myapp-aarch64   ← 自动选中
├── myapp-arm
└── README.md       ← 自动忽略
```

编译时自动解压，默认安装为 `/usr/bin/myapp-aarch64`。

### 场景 2：目录

```text
files/usr/bin/mytool/
├── mytool-aarch64
├── mytool-arm
└── mytool-x86_64   ← 架构不兼容，不选
```

自动选择 `mytool-aarch64`。

### 场景 3：脚本

```text
files/usr/bin/myscript   # 需要 shebang，例如 #!/bin/sh
```

直接复制并设置执行权限。

### 选择优先级

| 优先级 | 条件 | 说明 |
| --- | --- | --- |
| 1 | ELF + aarch64/arm64 | 最佳 |
| 2 | ELF + arm | 次选 |
| 3 | 脚本（shebang） | 可用 |
| 忽略 | README/LICENSE/图片/配置 | 不参与选择 |

如果希望统一安装成目录名或压缩包名（例如 `/usr/bin/myapp` 而不是
`/usr/bin/myapp-aarch64`），在运行脚本前设置：

```bash
export OVERLAY_BIN_NAME_MODE=preferred
```

## 支持的格式

| 格式 | 扩展名 | 处理方式 |
| --- | --- | --- |
| gzip 压缩包 | `.tar.gz`, `.tgz` | `tar -xzf` |
| xz 压缩包 | `.tar.xz`, `.txz` | `tar -xJf` |
| bzip2 压缩包 | `.tar.bz2`, `.tbz2` | `tar -xjf` |
| zstd 压缩包 | `.tar.zst` | `tar --zstd -xf` |
| tar 归档 | `.tar` | `tar -xf` |
| zip | `.zip` | `unzip` |
| 单文件 gzip/xz/zstd | `.gz`, `.xz`, `.zst` | 解压为单文件 |
| 直接文件 | 无扩展名或自定义 | ELF 或脚本直接安装 |

## 评分系统

系统给压缩包/目录中的每个候选文件打分，选最高分：

### 文件类型

- ELF 二进制：`+100`
- 带 shebang 的脚本：`+65`
- 其他被识别为脚本的文件：`+55`
- 其他类型：`-999`（拒绝）

### 架构

- aarch64 / arm64：`+45`（ELF）或 `+25`（路径匹配）
- arm：`+20`
- x86 / amd64 / Windows / macOS：`-80`
- 路径包含 `linux`：`+10`

### 文件特征

- 文件名匹配提示（如 `myapp-aarch64`）：`+35`
- 无扩展名：`+8`
- 已有执行权限：`+5`

### 自动排除

以下文件直接判为 `-999`：

- `README*`, `LICENSE*`, `COPYING*`
- `.md`, `.txt`, `.json`, `.conf`, `.service`, `.desktop`
- `.png`, `.jpg`, `.jpeg`, `.gif`, `.svg`

## 处理流程

```text
遍历 /usr/bin 下的每个项目
├─ 目录：递归扫描 → 评分 → 安装最佳候选
├─ 压缩包：解压到临时目录 → 扫描 → 评分 → 安装最佳候选 → 清理
└─ 普通文件：直接复制并 chmod 755
```

## 输出命名

默认使用被选中的文件名，例如 `myapp-aarch64` 安装为
`/usr/bin/myapp-aarch64`。当候选名是 `bin`、`linux`、`arm64`、`aarch64`、
`release` 这类泛用名称时，会改用目录名或压缩包名。

设置 `OVERLAY_BIN_NAME_MODE=preferred` 后，始终优先使用目录名/压缩包名。

## 实现位置

| 文件 | 作用 |
| --- | --- |
| `scripts/stage-overlay.sh` | 处理本地 `files/usr/bin/` |
| `scripts/fetch-custom-config.sh` | 处理私人仓库中的 `/usr/bin` |
| `scripts/overlay-bin-common.sh` | 公共解压、评分、安装逻辑 |

主要函数：`strip_archive_ext()`、`is_archive()`、`extract_archive()`、
`candidate_score()`、`install_detected_binary()`。

## 私人仓库结构

推荐把配置放在 `files/` 下：

```text
your-private-repo/
├── files/
│   ├── etc/config/network
│   └── usr/bin/
│       ├── app1.tar.gz
│       ├── app2
│       └── app3/
│           ├── app3-aarch64
│           └── app3-arm
├── README.md
└── .gitignore
```

也支持仓库根目录直接作为 overlay 根目录（根下直接放 `etc/`、`usr/`）。

## 故障排查

### 压缩包没有被解压

1. 确认扩展名是支持的格式；
2. 确认包内至少有一个 ELF 或脚本；
3. 手动检查：

```bash
tar -tzf your-app.tar.gz
file your-app-aarch64
```

### 选错了架构

- 文件名中尽量带 `aarch64`/`arm64`；
- 用 `file` 确认 ELF 头架构；
- 用 `bash -x` 查看评分输出。

### 本地文件被覆盖

正常情况下本地 `files/usr/bin/` 优先，私人仓库的同名文件会被跳过。
检查 `fetch-custom-config.sh` 的复制日志；`stage-overlay.sh` 会排除
`/usr/bin`，由专门的二进制处理逻辑接管。

### 脚本执行失败

- 是否有 shebang（`#!/bin/sh`）；
- 是否有执行权限；
- 是否是 Windows 换行（可用 `dos2unix` 转换）。

### 调试

```bash
bash -x scripts/fetch-custom-config.sh \
  /path/to/openwrt <repo-url> main <token>
```

查找输出中的 `Installed /usr/bin/` 行。

## 性能与限制

- 解压和评分是线性复杂度，大型压缩包会多花几秒；
- 安装后的文件权限为 `0755`；
- 不支持压缩包内的符号链接（会按普通文件处理）；
- 没有合适架构时会报错退出，不会随便安装 x86 文件。

## 最佳实践

1. 文件名带架构：`myapp-aarch64`、`myapp-arm`；
2. 压缩包只放需要的二进制，避免 README、多平台文件干扰评分；
3. 单个压缩包建议小于 100 MB，直接二进制建议小于 50 MB；
4. 版本信息写进文件名或 README，配合 Git 标签管理。

## 参考

- [私人配置仓库集成指南](PRIVATE-REPO-INTEGRATION.md)
- [仓库结构说明](REPOSITORY.md)
- [文档索引](README.md)
- [ImmortalWrt 项目](https://github.com/immortalwrt/immortalwrt)
