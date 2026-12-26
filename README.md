# Cove

Cove 是一款 macOS 本地密码管理器。它使用 KeePass 的 KDBX 文件保存网站登录、服务器账号、SSH 密钥、API Key、加密笔记和文件包。主库可以放在本地或 iCloud Drive。

[下载 4.8.6 免费版](https://github.com/tangyl/cove/releases/tag/v4.8.6) · [通用版构建说明](Distribution/README.md) · [MPL-2.0](LICENSE)

提供 macOS 13、14 和 15 及以上版本的通用安装包，支持 Apple 芯片和 Intel。每个安装包都含 Edge 扩展。应用未经 Apple 公证，使用前请阅读发布说明并备份密码库。

![Cove 主窗口，展示模拟数据](docs/Cove-4.8.2-Light.png)

- **查找与填充**　按 ⇧⌘空格唤起搜索，在 Edge 中按当前网站选择登录账号。
- **生成与保存**　注册或改密时点[生成强密码](docs/Cove-4.8-Generate.png)。提交表单时选择[保存到 Cove](docs/Cove-4.8-Save.png)，再在 Mac 上确认写入。
- **命令行授权**　按程序、参数和目录审批凭据调用，支持 GitHub、GitLab 和云服务 CLI。用 `cove doctor` 检查本机状态。
- **同步与恢复**　查看 KDBX 差异，处理冲突和恢复副本。加密草稿、保存日志与审批记录保存在本机。

[使用指南](docs/Cove使用指南.md) · [4.7 测试记录](docs/Cove-4.7-验证记录.md) · [快速搜索](docs/Cove-4.8.2-Quick.png) · [本机恢复](docs/Cove-4.7-Recovery.png)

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
