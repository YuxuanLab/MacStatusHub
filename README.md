# 状态中心 · Mac Status Hub

在 Mac 菜单栏看网速、CPU、温度和内存。写代码时，还可以看几个 AI 工具合计每秒输出多少 token，点开查看各自的速度与额度。

**[下载 Mac 安装包 · v0.1.6（DMG）](https://github.com/YuxuanLab/MacStatusHub/releases/download/v0.1.6/MacStatusHub-0.1.6-arm64.dmg)**　·　[更新说明与 SHA-256 校验值](https://github.com/YuxuanLab/MacStatusHub/releases/tag/v0.1.6)

适用于 Apple 芯片（M 系列）和 macOS 14 或更新版本。无需编译，暂不支持 Intel Mac。此版本使用本地临时签名，尚未进行 Apple 公证，首次打开时 macOS 可能会拦截。

Native macOS menu bar monitor for Apple silicon. Built with Swift and AppKit. Local AI usage is opt-in. The interface is in Simplified Chinese.

<p align="center">
  <img src="docs/menu.png" width="286" alt="双行菜单栏上方为上传，下方为下载，同时显示 CPU 与温度、内存百分比、AI 速度与选中的额度">
</p>
<p align="center">
  <img src="docs/overview.png" width="360" alt="浅色总览，包含系统指标、风扇和两家 AI 的额度">
  <img src="docs/overview-dark.png" width="360" alt="深色模式下的同一总览">
</p>

上图通过原生界面和模拟数据生成，演示了开启 AI 监控后的效果。

## 安装与首次打开

1. 下载上方的 `.dmg` 文件，双击打开。将左侧的「状态中心」拖到右侧的「应用程序」文件夹。
2. 复制完成后推出磁盘映像，从「应用程序」打开「状态中心」。应用常驻屏幕顶部的菜单栏，程序坞里不会出现图标。
3. 如果 macOS 提示无法验证开发者，请先核对下载来源和校验值。仅在确认可信时，按 [Apple 官方说明](https://support.apple.com/zh-cn/102445) 操作，在尝试打开后前往「系统设置」→「隐私与安全性」，为该应用选择「仍要打开」。如果提示应用已损坏或会损害电脑，请停止安装。

## 使用方法

1. **看系统状态**　菜单栏上方显示上传（↑），下方显示下载（↓）。点开后左边是上传，右边是下载，还能看到风扇转速和已用内存。再点顶部仪表区，查看近一分钟趋势、压缩与交换内存，以及当前用户下资源占用靠前的三个应用。
2. **看 AI 速度**　在「显示偏好」打开「读取本机 AI 会话用量」。首次启动默认关闭。汇总速度包含所有正在输出的来源，点「全部来源」看分项，点「今日用量」看本地自然日累计。
3. **切换额度**　总览分别展示 Codex 和 Antigravity 的 Gemini 额度。点图钉或右键菜单栏，可固定一个来源、选择 Gemini 的周或 5 小时窗口，或隐藏额度。显示偏好可切换「已用」与「剩余」。
4. **控制联网**　点额度旁的刷新按钮会调用已安装的客户端，可能联网。「自动查询 Gemini 额度」有单独的开关，默认关闭。请先确认本机客户端来源可信且已登录。
5. **看登录任务**　在「本机服务」点「选择服务」，可关注最多 8 个当前用户的 LaunchAgent。默认不选，勾选只影响显示。仅支持文件名与服务标签相同的常规 `.plist` 文件。
6. **收起或退出**　按 Esc 或点面板外收起。右键菜单栏可打开偏好或退出。菜单栏拥挤时可选紧凑模式，或重新打开应用呼出面板。

## 今日用量

打开「今日用量」可查看从本机当天 00:00 起记录的总用量、模型请求、输入和输出。总用量按输入和输出原数相加，缓存复用已包含在输入中。各应用按来源分别列出。大数字默认用万和亿简写，打开「完整数字」即可核对原始计数。

- 一次提问可能触发多次模型请求。输出可能包含推理或工具指令。
- 每次请求都可能重新读取对话历史、文件和工具结果。缓存复用已经计入输入总量。「其余输入」是总输入减去记录中标记为缓存读取的部分。部分来源无法单独上报缓存。
- 今天的本机记录和账号额度各有统计范围。查看额度请回到总览。没有读到某个来源的记录时，页面会显示「暂无记录」。

<details>
<summary>查看今日用量示例（模拟数据）</summary>

<img src="docs/usage.png" width="400" alt="今日用量展示各应用的请求次数、输入、输出以及缓存复用占比">

</details>

## 数据从哪里来

| 功能 | 数据和限制 |
| --- | --- |
| CPU 与内存 | 全机 CPU 以整机为 100%，应用排行以单核为 100%。内存百分比和 GB 使用同一次采样，按 1024 进制换算。 |
| 网速 | 统计活动的 en 系列接口，含局域网流量。不会额外叠加 VPN 隧道和回环的计数。 |
| 温度与风扇 | 读取可用的 CPU 温度测点和第一只风扇，仅供查看。测点主要针对 M2，其他机型或新版系统可能只显示热状态或暂无读数。0 RPM 表示读到了零转速。 |
| Codex | 本机用量记录提供速度和部分额度。手动刷新通过已登录的 Codex 客户端读取限额。 |
| Antigravity | 本机会话提供用量。读取 Gemini 额度需要支持 `/usage` 的 agy 客户端。 |
| DeepSeek 与 Grok Build | 读取 DSH、可选的 DeepSeek API 用量回执和 Grok Build 的本机会话。API 回执完成后才能计入。 |

`≈` 表示估算值。没有本地用量记录的云端任务、部分临时任务或不兼容的记录格式可能没有速度。额度是服务商的使用窗口，无法推算现金余额。应用不控制风扇，不清理内存，不修改其他应用的启动项。

## 从源码构建（可选）

普通用户可以直接使用上方安装包。开发者需使用包含 Swift 6 的 Xcode 或 Command Line Tools。仓库包含应用依赖源码，构建应用时无需额外下载依赖。

在仓库根目录运行以下命令。

```sh
./scripts/build.sh
open "dist/状态中心.app"
```

## 开发与验证

```sh
./scripts/check.sh
./scripts/review.sh
```

前者验证样例校验和、回放、重复事件、内存、风扇、网速、服务过滤和额度。后者使用模拟数据渲染 AppKit 页面，输出到 `.build/review/`，需要图形会话。两个脚本都在临时用户目录下运行测试程序。测试可独立构建依赖，请依次运行。

- [数据读取、联网与反馈安全](SECURITY.md)
- [代码结构、依赖来源与贡献](CONTRIBUTING.md)

## 许可与致谢

项目代码采用 [MIT 许可](LICENSE)。AI 记录解析和部分系统统计源自 [Agent Speed 1.11.0](https://github.com/zoefix/agent-speed/tree/468829372fa2adaccbda2cc1133d4a228fe0b213)，保留[原始 MIT 声明](Resources/Notices/AgentSpeed-MIT.txt)。压缩会话读取使用 [Zstandard 1.5.7](https://github.com/facebook/zstd/tree/v1.5.7)，保留 [BSD 声明](Resources/Notices/Zstandard.txt)。测点名称参考 [macos-smc 的 SMC 资料](https://github.com/sebhildebrandt/macos-smc/blob/main/docs/smc-keys.md)。

本项目独立开发，与所列产品及服务商无隶属关系。
