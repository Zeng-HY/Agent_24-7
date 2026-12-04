# 遥应 macOS 交付前盘点与真机探针

盘点日期为 2026-12-04。已有 Codemagic 的 Mac 构建能力、iOS 签名资产和两个下载渠道。独立分发 Mac 应用前，仍需核实 Developer ID 身份，打通公证并在干净的 Mac 上验证安装包。

## 发布资产

| 项目 | 核实结果 | 证据与适用范围 |
| --- | --- | --- |
| Codemagic 应用 | `codemagic.ps1 -ListApps` 返回 Agent_24-7 和 MoneyComes。遥应对应前者 | 只读 API 实查。成功记录包含 `ios-native-check`、`ios-native-testflight`，机型为 `mac_mini_m2` |
| Xcode 与 macOS | 成功构建记录含 Xcode 27.1，对应公开镜像 macOS 27.0.1。旧工作流指定 Xcode 26.2，对应 macOS 26.2。目录也列出 Xcode 27.2 / macOS 27.2 | 27.1 有项目构建证据，其余为配置或平台目录。未启动计费构建。[27.1 镜像](https://docs.codemagic.io/specs-macos/xcode-27-1/) · [26.2 镜像](https://docs.codemagic.io/specs-macos/xcode-26-2/) · [27.2 镜像](https://docs.codemagic.io/specs-macos/xcode-27-2/) |
| Apple 集成和签名 | 成功构建的准备与签名日志确认 `Teleply Codemagic`、`teleply_distribution`、`teleply_appstore`、`teleply_island_appstore` | 与根目录 `codemagic.yaml` 一致。后两项分别对应 iOS 主程序、灵动岛扩展。公开 v3 API schema 未列团队签名身份清单接口，无法据此断言团队中只有这些身份 |
| 本地 iOS 文件 | 主仓库的 `IOS API key/` 有 `AuthKey_32YY5W447H.p8`、`AuthKey_JMR3LX6542.p8`、`teleply_distribution.p12`、`Teleply_App_Store.mobileprovision`、`Teleply_Island_App_Store.mobileprovision` | 仅枚举文件名。两份 .p8 为 Apple API 密钥文件，具体权限、有效性、与云端集成的对应关系待核实。其余分别为分发身份容器及两份 iOS 描述文件。独立 worktree 未带入此目录 |
| OSS | `deploy/updates/publish.py` 和同目录 README 有 Windows、Android 产物上传、清单签名及校验约定。下载域名为 dl.pocketagentdesk.com | 文档中的 RAM 策略按平台前缀授权。macOS 前缀、清单格式与上传权限待配置。本次未使用上传凭据 |
| GitHub 与官网 | GitHub Releases 页面实查可见 `windows-v0.27.0-dev.67`、`android-v1.0.24`。官网 `deploy/site/download.html` 链接 Windows、Android 国内直连与 GitHub 备用下载，iPhone 指向 App Store | 可复用发布渠道。当前下载页尚无 Mac 安装包入口。[现有 Releases](https://github.com/Zeng-HY/Agent_24-7/releases) |
| iOS 发布约定 | `docs/app-store-listing.md`、`docs/handoff-ios-1.0.md` 记录上架材料、截图和 TestFlight 背景。原生 CI 分别做模拟器检查和真机包归档 | `ios-native-testflight` 使用 ASC 集成，配置 `submit_to_testflight: false`。工作流成功本身不能证明已提交测试审批 |

**Mac 签名与公证缺口。** 本次可见文件、工作流与签名日志未确认 Developer ID Application 证书及其配套私钥。由团队管理员先核对已有身份；分发 .pkg 时另核对 Developer ID Installer。Mac 构建还需要匹配产品的 hardened runtime、entitlements、时间戳签名，公证用的账号或 API Key 权限，以及 `notarytool submit`、`stapler staple` 和 Gatekeeper 验证步骤。现有 .p8 的公证权限未测。更新清单签名仍是独立的一环。 [Apple Developer ID 与公证流程](https://developer.apple.com/developer-id/)

## 在借用或租用的 Mac 上运行

1. 使用获得许可的普通测试账户，复制整个 `apps/macos/probe/` 目录到 Mac。只需这三个脚本。无需带入发布证书、API Key 或 Codemagic 凭据。
2. 在 Terminal 检查 `python3 --version`，需 3.11 或更高。若另装了解释器，可在下一步命令前指定 `PYTHON3=/绝对路径/python3.11`。
3. 手工打开想观察的桌面客户端，等待主窗口出现。Claude 宜使用空白窗口。已获辅助功能授权的终端可以读取控件层级；未授权时报告会写明情况。探针自身不会申请权限或启动这些客户端。
4. 进入刚复制的目录，执行下列命令。每次用独立目录，输出仅当前用户可读。

```sh
out="$(mktemp -d "$HOME/mac-probe.XXXXXXXX")"
sh run_probe.sh --output "$out"
open "$out/mac-probe-report.md"
```

5. Markdown 首表列出安装包、可见进程数和监听端口，后续按应用列出详细结果。机器可读数据在同目录的 `mac-probe-report.json`。可在同一台 Mac 用不同启动状态复跑，对比结果。请先审阅报告，再决定是否交回。

## 怎样解读空结果

- 应用数据目录列出最多四层、每个根目录最多 1500 项。Codex 另在临时目录最多检查三层、5000 项，并用目标 PID 的 lsof 结果补充 Unix socket 名称。省略未知动态目录名和文件名，保留常见扩展名。空列表可能源自权限、遍历上限、应用未运行或版本差异。
- Antigravity 只取 hub JSON 的已知字段名，数据库用 SQLite 的 immutable 只读模式取表和列。未合并的 WAL 可能含更新的结构。探针不查询业务记录。
- 进程只报告匹配的 PID、应用和少数固定命令行特征。监听观察限于 TCP LISTEN 和 Unix socket，未连接端口、未发送请求。监听端口本身不能确定应用层协议。
- Claude 只查询 AX 角色、子角色、几何与树关系。description 和 identifier 只标记属性是否存在，避免取回窗口中的动态文字。每棵应用树限 300 个节点、12 层，AX 子进程限时 12 秒。
- 本工具在 Windows 上以 Python 3.11 和假 macOS 树完成离线测试。真机 Swift/Xcode 检测、进程可见性、Claude AX 授权与渲染结果须以首次真机报告为准。

离线验证在仓库根目录运行：

```sh
python3 -B -m unittest discover -s tests -p test_mac_probe.py -v
```
