# 遥应 macOS 菜单栏

目标为 Apple 芯片上的 macOS 14 及以上版本。窗口使用仓库根目录的 `desktop_ui`。菜单图标的绿色表示本机 Python 服务通过了带凭据的 `/api/status` 检查，黄色表示进程正在运行但尚未通过检查，灰色表示进程已停止。辅助功能权限由系统设置管理。

## Windows 触发云端验收

在合并 macOS 后端适配的分支上推送代码。Codemagic API token 放在 `%USERPROFILE%\.codemagic\token.txt`，应用 ID 可从 `-ListApps` 查询。以下命令在仓库根目录运行。

```powershell
.\apps\macos\scripts\codemagic.ps1 -ListApps
.\apps\macos\scripts\codemagic.ps1 -AppId <应用ID> -Branch <已推送的分支> -Workflow macos-check
```

`macos-check` 打包独立 CPython 和后端文件，运行双语检查、Swift 包单元测试和 Xcode 构建。应用在独立数据目录启动，状态页渲染完成后提供窗口编号。流水线检查本机服务并截取该窗口。下载的截图、应用输出和后端退出日志位于 `apps/macos/build/codemagic/<buildId>` 中。用 `-BuildId <编号>` 可继续跟踪已有构建。

## 后端对接

应用通过包内解释器启动 `relay_desktop.py`。打包脚本优先选用后端提供的 `--backend-only`，基础分支使用 `--serve`。进程从 `AR_DATA_DIR` 读取配置，默认目录为 `~/Library/Application Support/Teleply`。本机检查使用该目录 `remote_config.json` 的端口和 token。诊断导出仅包含系统版本、权限、健康状态及进程退出码。

重新绑定复用服务端的 `/device-auth/start` 和 `/device-auth/poll`。浏览器批准后，子进程通过共享的 `relay_vault.save` 保存新设备凭据，壳再重启后端。基础分支的凭据存储使用 Windows DPAPI，实际绑定需要集成 macOS 凭据存储。后端必须能在 macOS 导入并提供已认证的本机状态接口才能通过健康检查。

## Developer ID 发布

在 Codemagic 中配置环境变量组 `macos_release`。其中 `MAC_CERTIFICATE_BASE64` 是含私钥的 Developer ID Application P12 的 Base64 编码，`MAC_CERTIFICATE_PASSWORD` 为导出密码，`MAC_SIGN_IDENTITY` 为证书身份。公证使用 `APPLE_ID`、`APPLE_TEAM_ID`、`APPLE_APP_PASSWORD`（应用专用密码）。凭据使用 Codemagic 加密变量。

```powershell
.\apps\macos\scripts\codemagic.ps1 -AppId <应用ID> -Branch <通过验收的分支> -Workflow macos-release
```

发布脚本为包内 Mach-O 文件和应用签名，提交应用公证并装订票据，再生成、签名、公证及验证 `TeleplyMac.dmg`。
