# 构建 Cove 4.8.6 通用版

[下载本版源代码](https://github.com/tangyl/cove/tree/v4.8.6) 后在一份干净的副本中操作。开发版使用根目录的 build.sh，发行版通过 Distribution.patch 适配 macOS 13 和 14 并使用内置 Node.js。兼容性修改按仓库根目录的 MPL-2.0 提供。

发布时使用 macOS 15.6、Swift 6.1.2 和 macOS SDK 15.5。除 Xcode 命令行工具外，需要 npm 和可用的 /opt/homebrew/bin/node。先从 [Node.js 官方发行目录](https://nodejs.org/dist/v22.24.0/) 下载 node-v22.24.0-darwin-arm64.tar.gz 和 node-v22.24.0-darwin-x64.tar.gz，放到源码根目录。构建脚本会验证二者的 SHA-256 和可执行文件签名。

在源码根目录中运行以下命令。只应用一次补丁，再选择需要的目标版本。

```sh
git apply --check Distribution/Distribution.patch
git apply Distribution/Distribution.patch
cp Distribution/build-release.sh ./
npm ci --ignore-scripts
bash build-release.sh 13.0
bash build-release.sh 14.0
bash build-release.sh 15.0
```

应用分别生成在 Release/13.0、Release/14.0 和 Release/15.0 中，包含 arm64 与 x86_64，使用本机临时签名。每次构建都应使用新的输出目录。签名、工具链和构建环境会影响产物的哈希值。

Edge 的可读源文件在根目录 Edge 中。将该目录和 Distribution 里的「安装 Edge 扩展.command」「安装说明.txt」放在同一层即可得到安装目录。脚本核对的是原始扩展的文件摘要，改动扩展会使该校验失败。

分发时请同时提供根目录的 LICENSE、THIRD_PARTY.md、对应源代码的获取方式和构建说明，保留所有第三方通知。
