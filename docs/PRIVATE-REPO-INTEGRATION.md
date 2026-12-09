# 私人配置仓库集成指南

本指南说明如何把 OpenWrt 配置放到私人 Git 仓库，并在构建时与本地 `files/` 合并。
**本地 `files/` 始终优先级最高**，私人仓库只补充本地没有的文件。

## 优先级与流程

1. 本地 `files/`（最高）
2. 私人仓库配置
3. OpenWrt 默认配置（最低）

构建流程：

```text
拉取私人仓库（可选）→ 合并到临时 files（本地优先）→ 内核补丁
→ overlay staging → 生成 .config → 编译
```

## 5 分钟快速开始

### 1. 创建私人仓库

在 GitHub、Gitee 或自建 Git 服务上创建一个私人仓库，推荐结构：

```text
openwrt-configs/
├── files/
│   ├── etc/
│   │   ├── config/
│   │   │   ├── network
│   │   │   ├── firewall
│   │   │   └── ...
│   │   ├── mosdns/
│   │   └── smartdns/
│   └── usr/
│       └── bin/
├── README.md
└── .gitignore
```

也可以让仓库根目录直接作为 overlay 根目录（即根下直接放 `etc/`、`usr/`）。

### 2. 推送初始配置

```bash
git clone <your-private-repo-url> openwrt-configs
cd openwrt-configs
mkdir -p files/etc/config files/usr/bin

# 可选：复制当前项目 files/ 中的配置
cp -r /path/to/project/files/* ./files/

git add .
git commit -m "initial: add openwrt configurations"
git push origin main
```

### 3. 获取访问令牌

私人仓库需要一个有读取权限的 GitHub Token：

1. 打开 <https://github.com/settings/tokens>
2. 生成 **classic token**
3. 勾选 `repo` scope
4. 复制生成的 token

### 4. 配置 Actions Secret

在项目仓库中打开 **Settings → Secrets and variables → Actions**，新建：

```text
CUSTOM_CONFIG_TOKEN = <上一步的 token>
```

### 5. 运行工作流

在主工作流中填写：

| 参数 | 说明 |
| --- | --- |
| `custom_config_repo` | 私人仓库 URL，例如 `https://github.com/USER/openwrt-configs.git` |
| `custom_config_branch` | 分支、标签或可拉取引用，默认 `main` |
| `custom_config_required` | `true`：拉取失败立即终止；默认 `false`：回退到本地 `files/` |

主工作流 `build-immortalwrt.yml` 已内置这些输入，不需要修改 YAML。

如果私人配置里包含 Cloudflare DDNS Token 等占位符，还需要按下一节配置
`DDNS_CF_API_TOKEN` Secret，否则默认会终止构建。

## 工作流入口

项目保留两个 Actions 入口：

- `build-immortalwrt.yml`：主构建工作流，也是唯一实际维护的构建实现。
- `build-immortalwrt-with-private-config.yml`：兼容入口，内部调用主工作流，方便从“支持私人配置仓库”的入口运行。

两个入口最终执行同一套步骤，配置项完全一致。

## 构建期注入密钥（Cloudflare DDNS 示例）

私人配置仓库只保存占位符，真实密钥放在本仓库的 Actions Secret 中。构建时
`scripts/inject-secrets.sh` 会在 overlay 合并完成之后、生成 `.config` 之前，
把 `configs/build-secrets.conf` 中声明的环境变量写入构建目录的
`$OPENWRT_DIR/files/...`。最终烧进固件的是真实密钥，启动后不需要再手工替换，
密钥也不会进入任何一个 Git 仓库。

### 1. 私人仓库保留占位符

仓库根目录直接作为 overlay 时，文件是 `etc/config/ddns`；使用 `files/` 结构时是
`files/etc/config/ddns`。两种结构都可以，占位符内容保持一致即可：

```text
config service 'cpe_ipv6'
	option enabled '1'
	option service_name 'cloudflare.com-v4'
	option lookup_host 'cpe.sharedrive.top'
	option domain 'cpe@sharedrive.top'
	option username 'Bearer'
	option password '填写 CloudFlare API Token令牌'
	...
```

`password` 字段里的 `填写 CloudFlare API Token令牌` 必须与
`configs/build-secrets.conf` 中的占位符逐字一致（包括全角字符）。

### 2. 创建 Cloudflare API Token

Cloudflare Dashboard → My Profile → API Tokens → Create Token，选择
**Edit zone DNS** 模板，Zone Resources 只勾选需要的域名（例如 `sharedrive.top`）。
不要使用 Global API Key，也不要把 Token 权限放大到所有 Zone。

### 3. 添加 Actions Secret

本仓库 **Settings → Secrets and variables → Actions → New repository secret**：

```text
DDNS_CF_API_TOKEN = <Cloudflare API Token>
```

名称必须与 `configs/build-secrets.conf` 第一列一致。两个构建入口都会读取它。

### 4. 运行构建

`require_build_secrets` 默认为 `true`：只要 overlay 中存在占位符、但没有配置
对应 Secret，构建就会直接失败，避免把无效的 DDNS 配置烧进固件。确实想带着
占位符构建时，把它设为 `false`。

注入成功的日志和 Actions 摘要类似：

```text
==> 已注入 DDNS_CF_API_TOKEN → etc/config/ddns（1 处）
```

日志只显示变量名、目标文件和替换次数，不会输出密钥内容；脚本还会向
GitHub Actions 发送 `::add-mask::`，防止后续步骤意外打印真实值。

### 5. 本地构建

```bash
export DDNS_CF_API_TOKEN='<Cloudflare API Token>'
export BUILD_SECRETS_REQUIRED=true   # 可选，本地默认 false
scripts/prepare-overlay.sh "$OPENWRT_DIR"
```

### 6. 增加其它密钥

1. 在私人仓库的配置文件中写一个唯一的占位符；
2. 在 `configs/build-secrets.conf` 追加一行
   `环境变量名|overlay 相对路径|占位符`；
3. 在本仓库添加同名 Actions Secret；
4. 在主工作流“放置自定义 overlay 文件并注入构建期密钥”步骤的 `env` 中补一行
   `环境变量名: ${{ secrets.环境变量名 }}`。目前工作流只传入了
   `DDNS_CF_API_TOKEN`，其它变量需要显式补充。

### 安全说明

- 密钥会被写入固件镜像，拿到镜像的人可以解包读取。仓库和构建产物必须保持私有，
  不要把固件发给不受信任的人；Artifact 保留时间建议尽量短。
- Cloudflare Token 只授予必要权限（单个/少量 Zone 的 DNS 编辑），不要使用全局 API Key。
- 如果真实 Token 曾经提交到任何仓库（包括私人仓库的历史提交），先在 Cloudflare 轮换，
  再改用占位符；旧提交里仍然能读到旧 Token。
- 怀疑泄露时立即在 Cloudflare 撤销并重新生成 Token，更新 Actions Secret 后重新编译；
  已刷机的设备不会自动更新，需要重新刷入新固件。
- 注入只修改 `workdir/` 下的构建目录，不会写回 Git 工作区；私人仓库里的占位符可以
  长期保留。

### 注入没有生效

- 检查占位符是否逐字一致，尤其是 `CloudFlare` 的大小写和全角字符；
- 清单中的路径是 overlay 相对路径，应写 `etc/config/ddns`，不要写
  `files/etc/config/ddns`；
- 如果本地 `files/` 也有同名文件，它优先级最高，但注入仍然作用于最终 overlay，
  不受影响；
- 日志出现“没有找到……对应的占位符”通常表示已经替换过，或占位符不一致。

## 私人仓库的高级用法

### 支持的仓库地址

- GitHub：`https://github.com/USER/REPO.git`
- Gitee：`https://gitee.com/USER/REPO.git`
- 自建 GitLab：`https://gitlab.example.com/GROUP/PROJECT.git`
- SSH：`git@github.com:USER/REPO.git`（需要预先配置 SSH key）

### 禁用私人仓库

把 `custom_config_repo` 留空，工作流只使用本地 `files/`。

### 多个配置来源

当前脚本只支持一个私人仓库。需要多套配置时，可以在一个仓库里用分支/标签区分，
或按目录组织后自行调整脚本。

## 从本地 files 迁移

推荐分三个阶段：

1. **并行运行（1–2 周）**：本地 `files/` 保持不变，私人仓库维护相同副本；
   Actions 同时使用私人仓库，确认功能一致。
2. **逐步迁移**：稳定配置移到私人仓库，实验性配置留在本地 `files/`。
3. **清理本地（可选）**：确认完全迁移后，清空 `files/` 内容，只保留目录结构。

## 最佳实践

- **版本控制**：在私人仓库打标签，例如 `config-v1.0`，构建时把
  `custom_config_branch` 填成该标签。
- **敏感信息**：不要把 WiFi 密码、API key、个人信息直接提交到配置仓库；
  使用占位符，再由构建期注入真实值（见上文“构建期注入密钥”）。
- **定期备份**：把本地 `files/` 同步回私人仓库，保留可回滚的历史。
- **注释**：在 `network`、`firewall` 等文件里写清用途和修改日期，方便下次接手。

## 本地调试与常用命令

### 更新私人仓库配置

```bash
cd openwrt-configs
vim files/etc/config/network
git add .
git commit -m "update: network configuration"
git push origin main
```

### 本地测试拉取

```bash
export CUSTOM_CONFIG_REPO_URL="https://github.com/USER/openwrt-configs.git"
export CUSTOM_CONFIG_BRANCH="main"
export CUSTOM_CONFIG_TOKEN="<token>"

mkdir -p /tmp/openwrt-test
export OPENWRT_DIR="/tmp/openwrt-test"

bash -x scripts/fetch-custom-config.sh \
  "$OPENWRT_DIR" "$CUSTOM_CONFIG_REPO_URL" "$CUSTOM_CONFIG_BRANCH" "$CUSTOM_CONFIG_TOKEN"
```

### 验证本地优先级

在本地 `files/` 和私人仓库放同名但内容不同的文件，执行脚本后本地版本应保留，
私人仓库版本被跳过。

### 检查 Token

```bash
curl -H "Authorization: token $TOKEN" \
  https://api.github.com/repos/$USERNAME/$REPO
```

能返回仓库信息即 token 有效。

### 查看工作流日志

Actions → 选择运行记录 → 查看 “正在从私人仓库拉取配置...” 附近的输出。

## 故障排查

### 拉取私人仓库失败

按顺序检查：

1. 仓库 URL 是否正确（本地 `git clone` 能否成功）；
2. 分支/标签是否存在；
3. `CUSTOM_CONFIG_TOKEN` 是否已配置、是否过期、是否包含 `repo` scope；
4. 私人仓库是否真的包含 `files/` 或 overlay 根目录。

### 本地 files 被私人仓库覆盖

正常情况下 `fetch-custom-config.sh` 会先检查目标文件是否存在，存在则跳过。
可运行 `bash -x scripts/prepare-overlay.sh <openwrt-dir>` 查看实际复制顺序。

### Permission denied

检查本地 `files/` 权限，并用 `bash -x` 运行脚本定位具体文件：

```bash
ls -la files/
bash -x scripts/prepare-overlay.sh /path/to/openwrt
```

### /usr/bin 二进制识别异常

压缩包未解压、选错架构、脚本未执行等问题，见
[/usr/bin 二进制文件处理指南](USR-BIN-BINARY-HANDLING.md)。

## 常见问题

**Q：能同时使用多个私人仓库吗？**
A：当前只支持一个。可以在单仓库里用目录或分支区分多套配置。

**Q：私人仓库的更新什么时候生效？**
A：下一次运行工作流时立即生效。

**Q：如何恢复为只用本地 files？**
A：把 `custom_config_repo` 留空。

**Q：Token 泄露了怎么办？**
A：立即到 GitHub Token 设置中删除并重新生成，同时更新 Actions Secret。

## 相关文档

- [/usr/bin 二进制文件处理指南](USR-BIN-BINARY-HANDLING.md)
- [BBRv3 集成与维护](BBRV3.md)
- [维护说明](MAINTENANCE.md)
- [仓库结构说明](REPOSITORY.md)
- [文档索引](README.md)
- [ImmortalWrt 项目](https://immortalwrt.org)
