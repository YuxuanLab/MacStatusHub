# 参与开发

## 本地验证

在 Apple 芯片的 Mac 上，从仓库根目录按顺序运行以下命令。

```sh
./scripts/build.sh
./scripts/check.sh
./scripts/review.sh
```

脚本使用当前的 macOS SDK，支持通过 `SDKROOT` 指定已安装的 SDK 路径。编译缓存保存在 `.build`。编译器、SDK 或依赖变化时会重新生成。不要同时运行几个构建脚本，因为它们使用相同的中间文件。

- `Sources/Main.swift`、`Dashboard.swift`、`Menu.swift` 和 `Widgets.swift` 管理 AppKit 界面。
- `Sampler.swift`、`System.c` 和 `Cooling.c` 处理系统读数。传感器操作仅限读取。面板收起后降低采样频率。
- `Activity.swift` 和 `Quota.swift` 处理本地用量和可选额度查询。`LocalServices.swift` 只按已选择的服务标签筛选状态。
- `Tests/Review.swift` 用模拟数据生成文档预览。仅将审核过的菜单栏、浅色和深色总览复制到 `docs`。实际使用的照片或桌面截图请勿提交。

改动后请添加覆盖相应场景的测试。可用 `swift format lint --configuration .swift-format Sources/*.swift Tests/*.swift scripts/icon.swift` 检查本项目的 Swift 风格，避免批量改动上游源文件。

## 依赖和测试样例

上游版本固定为 [zoefix/agent-speed 1.11.0](https://github.com/zoefix/agent-speed/tree/468829372fa2adaccbda2cc1133d4a228fe0b213)。构建时直接使用仓库所含源码，不会下载或执行远程安装脚本。

| 目录 | 来源 |
| --- | --- |
| `Vendor/AgentSpeedCore` | 上游 `macos/Sources/AgentSpeedCore` 和 [本项目差异](Vendor/AgentSpeedCore-1.11.0.patch)。差异已应用，构建时无需再打补丁。 |
| `Vendor/AgentSpeedStatusLineKit` | 上游同名模块。 |
| `Vendor/CZstd` | 上游的 Zstandard 1.5.7 解压模块，见 [依赖说明](Vendor/CZstd/VENDOR.md)。 |
| `Tests/Fixtures` | 上游 `spec/fixtures` 下的 `antigravity`、`codex`、`dsh`、`grok` 四组人工样例。包括 SQLite、日志、压缩文件和用于验证识别范围的无关文件。 |

使用 `shasum -a 256 -c Tests/fixtures.sha256` 可复查样例。测试只修改临时副本。更新上游时需核对固定提交与许可、重新审阅差异、检查样例来源，再更新校验和。不要把本机文件复制进样例目录。

## 提交前

只暂存预期改动。检查文件名、内容、图片以及提交作者和邮箱，避免私人路径、服务名称、账号、凭据和本机数据进入历史。不要提交编译产物、签名证书、诊断日志或真实会话。涉及隐私的改动请同步更新 [数据说明](SECURITY.md)。
