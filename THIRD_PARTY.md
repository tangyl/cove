# 第三方组件与授权

Cove 的源代码及发行构建脚本按 [Mozilla Public License 2.0](LICENSE) 提供，第三方文件保留各自的许可证和版权声明。已发布版本的对应源代码可从 https://github.com/tangyl/cove/tags 下载。安装包的兼容性修改及构建步骤在同一版本的 Distribution 目录中。

## 域名数据

[Public Suffix List](https://publicsuffix.org/list/) 采用 MPL-2.0。仓库的 Resources/public_suffix_list.dat 和应用的同名文件保留了上游通知与版本标识。

## 运行组件

通用安装包包含 [Node.js 22.24.0](https://nodejs.org/dist/v22.24.0/)。Node.js 与其内置第三方组件的完整声明见 Cove.app/Contents/Resources/Node-LICENSE.txt。源码开发版使用本机安装的 Node.js。

这些 npm 依赖按 MIT 许可证提供。版本与完整性信息见 package-lock.json。各自的版权声明和许可原文随发行版保存在 Cove.app/Contents/Resources/node_modules 下的相应目录中。

| 包 | 版本 | 包内许可文件 |
| --- | --- | --- |
| [@xmldom/xmldom](https://www.npmjs.com/package/@xmldom/xmldom) | 0.9.12 | @xmldom/xmldom/LICENSE |
| [fflate](https://www.npmjs.com/package/fflate) | 0.7.5 | fflate/LICENSE |
| [hash-wasm](https://www.npmjs.com/package/hash-wasm) | 4.13.0 | hash-wasm/LICENSE |
| [kdbxweb](https://www.npmjs.com/package/kdbxweb) | 2.1.1 | kdbxweb/LICENSE |

[yaml 2.9.1](https://www.npmjs.com/package/yaml) 用于读取 kubeconfig，采用 ISC 许可证，原文随包保留在 yaml/LICENSE。

构建时，Scripts/verify-final.cjs 为本机使用的 kdbxweb 增加末尾记录检查。Edge 扩展不包含上述 Node.js 运行组件。

## 名称和图标

网站登录条目使用标题首字或通用符号。本版不附带 Simple Icons 品牌图标。提及的产品名和商标归相应权利人所有。MPL-2.0 不授予商标权，详见第 2.3 条。
