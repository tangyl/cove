# Cove

Cove 是一款 macOS 本地密码管理器。它使用 KeePass 的 KDBX 文件保存网站登录、服务器账号、SSH 密钥、Kubernetes 身份、API Key、加密笔记和文件包。主库可以放在本地或 iCloud Drive。

[下载 4.13.0 免费版](https://github.com/tangyl/cove/releases/tag/v4.13.0) · [通用版构建说明](Distribution/README.md) · [MPL-2.0](LICENSE)

提供 macOS 13、14 和 15 及以上版本的通用安装包，支持 Apple 芯片和 Intel。每个安装包都含 Edge 扩展。应用未经 Apple 公证，使用前请阅读发布说明并备份密码库。

![Cove 主窗口，展示模拟数据](docs/Cove-4.8.2-Light.png)

- **查找与填充**　按 ⇧⌘空格唤起搜索，在 Edge 中按当前网站选择登录账号。
- **生成与保存**　注册或改密时点[生成强密码](docs/Cove-4.8-Generate.png)。提交表单时选择[保存到 Cove](docs/Cove-4.8-Save.png)，再在 Mac 上确认写入。
- **命令行授权**　按程序、参数和目录审批凭据调用，支持 GitHub、GitLab 和云服务 CLI。用 `cove doctor` 检查本机状态。
- **同步与恢复**　查看 KDBX 差异，处理冲突和恢复副本。加密草稿、保存日志与审批记录保存在本机。

[使用指南](docs/Cove使用指南.md) · [4.7 测试记录](docs/Cove-4.7-验证记录.md) · [快速搜索](docs/Cove-4.8.2-Quick.png) · [本机恢复](docs/Cove-4.7-Recovery.png)

## 4.13.0 更新

**先从本机打开，再同步 iCloud。** 每台 Mac 首次成功解锁 iCloud Drive 中的库后，会在本机保存加密 KDBX。之后解锁时直接读取本机副本，后台核对云端。离线编辑保存在本机，两端独立修改自动合并，内容冲突时再选择。核对通过前暂停向外部程序交付凭据。在「设置 → 同步与备份」或 `cove doctor` 查看本次解锁分段耗时。详见[本机副本与离线编辑](docs/Cove使用指南.md#本机副本与离线编辑)。

**用 Cove 代管命令行凭据。** 安装并绑定本机 CLI 后，用 `cove <别名>` 替换程序名，保留子命令和参数。例如用 `cove gh repo list` 替代 `gh repo list`。Cove 在获准后向程序提供凭据。运行 `cove --help` 查看用法，或用 `cove --guide` 复制给 AI 编程工具的[调用指引](docs/Cove使用指南.md#代理本机-cli)。

**等待本人审批。** 看到等待提示后，保留原进程，等本人批准或拒绝，避免重复发起。主窗口锁定时，核对命令、来源和目录后轻触 Touch ID 即批准一次。想查看绑定账号和配置目标，可在验证前勾选「先核对目标」。主窗口保持锁定。

新库使用 KDBX 4.1。已有 3.1 和 4.0 库可在「密码库 → 同步与恢复」主动[升级格式](docs/Cove使用指南.md#升级和回滚密码库格式)。升级前自动保留本机加密原件，核对分组、条目、历史和附件。未再次写入时可直接回滚，之后可从备份按条恢复。

在 Kubernetes 分类或「密码库 → 导入 kubeconfig…」核对多个上下文。使用 `cove kubectl --context staging get pods` 在 Mac 上按次审批。支持 Token、客户端证书以及指定形式的 AWS EKS 动态凭据。源文件保留，集群权限仍需由服务端 RBAC 约束。详见[导入与授权说明](docs/Cove使用指南.md#kubernetes-与-kubectl)。

带 Touch ID 的 MacBook 可以在「设置 → 安全 → 合盖 PIN」提前设置 PIN。每次启动 Cove 先完整解锁一次，之后合盖并使用外接屏幕时可用 PIN 解锁和审批，开盖恢复原来的验证方式。

没有 Touch ID 的 Mac 可以在「设置 → 安全」为当前库[设置本机 PIN](docs/Cove使用指南.md#在没有-touch-id-的-mac-上设置-pin)。每次启动 Cove 后先用主密码解锁一次，之后可用 PIN 解锁和审批。PIN 不随 iCloud 同步。

在「密码库 → 导入本机 SSH 密钥对…」中核对并导入 `~/.ssh` 下的同名密钥对。兼容 OpenSSH 与未加口令的 PKCS#1 RSA PEM 私钥。按公钥指纹去重，保留源文件，默认关闭代理授权。

使用 `cove create api-key --title "工作令牌" --env DEMO_TOKEN` 或 `cove create ssh-key` 在 Cove 中新建条目。密钥值只在本机窗口填写，别名和调用程序需手动授权。可以导入 OpenSSH 密钥对、生成 Ed25519、复制公钥，并查看关联的 SSH 或 SFTP 账号。详见[使用指南](docs/Cove使用指南.md#从终端发起新建)。

主库锁定时，Edge 可以用 Touch ID 单次填充、保存或更新网站登录。写入前还会在小窗核对网址和账号。唯一精确匹配直接填入，多个账号或泛域名在小窗确认。填充和保存确认不会调出主窗口。

Cove 运行时常驻 macOS 菜单栏。关闭主窗口会锁库，按 ⌘Q 退出。命令首次请求审批时会弹窗，切走后收进波浪图标，点击带 ❶ 的图标或按 ⇧⌘空格可找回。右键点击图标始终打开菜单。

## 代码导航

| 要改什么 | 从哪里看 |
| --- | --- |
| 启动、锁库与主窗口 | [Sources/App](Sources/App) |
| 条目列表、详情、编辑器与操作面板 | [Sources/UI](Sources/UI) |
| 搜索、分组、批量操作和后台保存 | [Sources/Library](Sources/Library) |
| 文件写入、备份、恢复与 iCloud | [Sources/Vault](Sources/Vault) |
| Touch ID、凭据、审批和审计 | [Sources/Security](Sources/Security) |
| 命令解析与程序调用 | [Sources/CLI](Sources/CLI) |
| Edge 填充、生成与保存 | [网页扩展](Edge) · [Mac 端桥接](Sources/Browser) |
| KDBX 读写、附件与合并 | [Worker](Worker) |
| 模拟数据与回归测试 | [Tests](Tests) |

[开发指南](docs/开发指南.md) 按保存条目、浏览器填充、命令审批和同步合并四条流程说明代码之间的关系。

## 从源码构建

本版本在 Apple Silicon、macOS 15、Swift 6.1 和 Homebrew Node.js 26 环境中验证。需安装 Xcode 命令行工具，并确保 `/opt/homebrew/bin/node` 可用。应用运行时也会使用它来读写 KDBX。

在仓库根目录执行以下命令。默认输出位置是仓库上一级的 `Cove.app`。如已有同名应用，请先使用独立目录试构建，避免覆盖。

```sh
npm ci --ignore-scripts
./build.sh
open ../Cove.app
```

试构建可改用 `./build.sh ./build/Cove.app`。构建脚本会运行 [依赖检查脚本](Scripts/verify-final.cjs) 检查本地 KDBX 依赖并对应用作本机临时签名。当前版本未公证，未经过独立安全审计。建议先用模拟库验证操作并独立备份重要资料。

## 可选组件

以下脚本使用默认输出路径。先完成构建，再按需安装。

- 运行 `./install-cli.sh` 将 `cove` 链接到 `~/.local/bin`。可用 `cove --help` 查看命令。
- 运行 `./install-edge.sh` 安装本机消息桥和扩展文件。在 Edge 扩展管理页启用开发人员模式，加载 `~/Library/Application Support/CoveBridge/Edge`。扩展会在 HTTPS 页面识别登录表单。

## 本机验证

在仓库根目录运行测试。旧的分项脚本已合并，例如 `./test-workspace.sh` 改为 `./test.sh workspace`。

```sh
./test.sh --list
./test.sh workspace merge
./test.sh edge
./test.sh performance --window
./test.sh
```

最后一条执行所有常规测试。离屏窗口计时需单独加上 `--window`。部分测试依赖 KeePassXC、阿里云 CLI 和 macOS 图形会话，详见[开发指南](docs/开发指南.md)。

域名分组使用 [Public Suffix List](Resources/public_suffix_list.dat)，登录条目使用标题首字或通用图标，所有标识均在本机生成，不向网站请求图标。

请将真实密码库、导出文件、恢复材料、私钥和个人配置保存在仓库外。提交前检查暂存内容。

## 许可

除单独标注的第三方材料外，Cove 的源代码、测试、构建脚本和 Edge 扩展均采用 [Mozilla Public License 2.0](LICENSE)。参见[第三方组件与授权](THIRD_PARTY.md)。

This Source Code Form is subject to the terms of the Mozilla Public
License, v. 2.0. If a copy of the MPL was not distributed with this
file, You can obtain one at https://mozilla.org/MPL/2.0/.
