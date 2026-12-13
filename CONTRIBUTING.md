# 参与开发

## 本地验证

在 Apple 芯片的 Mac 上，从仓库根目录按顺序运行以下命令。

```sh
./scripts/build.sh
./scripts/check.sh
./scripts/review.sh
```

脚本使用当前的 macOS SDK，支持通过 `SDKROOT` 指定已安装的 SDK 路径。编译缓存保存在 `.build`。编译器、SDK 或依赖变化时会重新生成。不要同时运行几个构建脚本，因为它们使用相同的中间文件。

- `Sources/Main.swift`、`Dashboard.swift`、`Menu.swift`、`Widgets.swift`、`Instruments.swift` 和 `DailyUsage.swift` 管理 AppKit 界面。
- `Sampler.swift`、`System.c` 和 `Cooling.c` 处理系统读数。传感器操作仅限读取。面板收起后降低采样频率。
- `Activity.swift`、`Quota.swift` 和 `ProviderReadings.swift` 处理用量和可选额度查询。账号卡片在 `AccountPage.swift`，历史统计在 `Insights.swift`。
- `Tests/Review.swift` 用模拟数据生成文档预览。仅将审核过的菜单栏、浅色和深色总览、账号额度、来源选择和用量页面的模拟图复制到 `docs`。实际使用的照片或桌面截图请勿提交。

`Tests/ModelSamples.swift` 在临时目录构造会话、本地额度和模拟网络响应，不需要真实账号或密钥。`Tests/StateReview.swift` 检查菜单栏固定周期、暂停与恢复、悬浮窗和六个来源的显示。

改动后请添加覆盖相应场景的测试。可用 `swift format lint --configuration .swift-format Sources/*.swift Tests/*.swift scripts/icon.swift` 检查本项目的 Swift 风格，避免批量改动上游源文件。

## 制作发布用的磁盘映像

只有制作 DMG 时需要额外的打包工具。使用已验证的公开版应用，在 Mac 上运行以下命令。工具安装到本项目的临时虚拟环境内。

```sh
python3 -m venv .build/dmg-tools
.build/dmg-tools/bin/python -m pip install dmgbuild==2.0.0
PATH="$PWD/.build/dmg-tools/bin:$PATH" ./scripts/package-dmg.sh
```

脚本检查应用标识、架构、版本及本地签名，然后生成磁盘映像和 SHA-256 文件，输出至 `dist`。脚本不负责 Apple 公证或上传。发布前请从打包结果中复制一份应用，复核签名、首次启动和文件清单，并确认不含开发机的个人数据。

## 依赖和测试样例

上游版本固定为 [zoefix/agent-speed 1.11.0](https://github.com/zoefix/agent-speed/tree/468829372fa2adaccbda2cc1133d4a228fe0b213)。构建时直接使用仓库所含源码，不会下载或执行远程安装脚本。

| 目录 | 来源 |
| --- | --- |
| `Vendor/AgentSpeedCore` | 上游 `macos/Sources/AgentSpeedCore` 和 [本项目差异](Vendor/AgentSpeedCore-1.11.0.patch)。差异已应用，构建时无需再打补丁。 |
| `Vendor/AgentSpeedStatusLineKit` | 上游同名模块。 |
| `Vendor/CZstd` | 上游的 Zstandard 1.5.7 解压模块，见 [依赖说明](Vendor/CZstd/VENDOR.md)。 |
| `Tests/Fixtures` | 上游 `spec/fixtures` 下的 `antigravity`、`codex`、`dsh`、`grok` 四组人工样例。包括 SQLite、日志、压缩文件和用于验证识别范围的无关文件。 |

使用 `shasum -a 256 -c Tests/fixtures.sha256` 可复查样例。测试只修改临时副本。更新上游时需核对固定提交与许可、重新审阅差异、检查样例来源，再更新校验和。不要把本机文件复制进样例目录。

## 核对本地依赖的改动

在仓库根目录运行下列命令，检查当前源码能否反向应用所附补丁。更新上游或补丁时，还要从对应原始源码重新应用并逐文件比对。

```sh
git apply --directory=Vendor --reverse --check -p3 Vendor/AgentSpeedCore-1.11.0.patch
```

近七天统计沿用实时解析的文件顺序与去重逻辑。测试用临时目录比较六类来源的完整回放、首次统计和缓存读取结果，覆盖跨日补写、截断替换、归档去重、缓存损坏、时区切换与范围变更。请保留这些对照，尤其要验证正常更正可以调低用量，异常读取不会冲掉上次的完整结果。

测量时区分常驻进程、临时统计进程和界面刷新。临时进程输出的 `inputBytes` 表示解析读取量，`checkedBytes` 表示抽样校验和恢复上下文的读取量，两者均不含元数据和缓存文件的成本。首次建立缓存和「重新统计」仍需读取原文。普通 Codex 流式解析会缩减不相关的长字段，仍有单行缓冲上限。整份文档和压缩帧也有各自的限制。超过限制时须提示数据不完整。

## 提交前

只暂存预期改动。检查文件名、内容、图片以及提交作者和邮箱，避免私人路径、服务名称、账号、凭据和本机数据进入历史。不要提交编译产物、签名证书、诊断日志或真实会话。涉及隐私的改动请同步更新 [数据说明](SECURITY.md)。
