# Flux

**Windows ↔ 鸿蒙电脑：一套键鼠 + 双向文件传输 + 剪贴板同步，走 USB 数据线，不依赖局域网。**

Flux 是把 [Deskflow](https://github.com/deskflow/deskflow) 1.27.0（Windows 端 Qt/C++ 键鼠共享）与灵犀（鸿蒙电脑客户端）做**源码级合并**后的产品：一个 Windows 程序加一个鸿蒙应用，插上线就能用一套键鼠操作两块屏，文件双向拖传，剪贴板单向自动同步。

![Flux 主界面](docs/screenshot.png)

---

## 能做什么

| 能力 | 说明 |
|---|---|
| 一套键鼠控两块屏 | Windows 为主控，光标划到屏幕边就切到鸿蒙屏；键盘、修饰键、滚轮全部透传 |
| 双向文件传输 | 两条通道：**hdc 通道**（USB 数据线直传，稳定）与 **KVM 通道**（走键鼠同一条连接，拖动即传） |
| 远程目录浏览 | 在 Windows 里直接浏览鸿蒙的桌面/下载/文档等目录，选中拉回本地 |
| 剪贴板 | Windows → 鸿蒙自动同步；鸿蒙 → Windows 受系统限制，需在鸿蒙界面上点一次「粘贴」授权 |
| 开机自启 | Windows 端开机自启并守护连接；鸿蒙端重启后由 PC 侧检测到设备开机后拉起一次 |

## 系统要求

- **Windows 10/11 x64**：无需安装 .NET、无需装 Qt，压缩包自带运行库。
- **鸿蒙电脑**（HarmonyOS 5 / 6）：需开启开发者模式并允许 USB 调试（hdc）。
- 数据线一根。同一网段时也可走局域网直连，但 USB 隧道是默认且更稳的路径。

## 安装

从 [Releases](https://github.com/HaJiMiManBoo111/flux-usb-transfer/releases) 下载两个附件：

1. **`flux-<版本>-flux.zip`** —— Windows 便携版。解压到任意目录，双击 `flux.exe`。想装进系统目录可跑压缩包里的 `install.ps1`（装到 `%LOCALAPPDATA%\Programs\Flux` 并建开始菜单快捷方式）。
2. **`flux-harmony-<版本>.hap`** —— 鸿蒙端。设备连上电脑后：

   ```bat
   hdc -t <设备序列号> install -r flux-harmony-<版本>.hap
   ```

   `hdc list targets` 可以看到序列号。

## 首次连接（四步）

1. Windows 端启动 `flux.exe`，模式选「服务器」，端口保持 `24800`，点「启动」。
2. 数据线连上鸿蒙电脑，确认 `hdc list targets` 能看到设备。
3. 建反向隧道（Flux 的开机守护会自动做，也可手动）：

   ```bat
   hdc -t <设备序列号> rport tcp:24800 tcp:24800
   ```

4. 鸿蒙端打开 Flux，主机填 `127.0.0.1`、端口 `24800`，点「连接」。首次会请求屏幕采集与注入授权，允许即可。

之后 Windows 端会把这条隧道和连接当成需要长期维持的状态：断了会重连，设备重启了会在设备上线后自动拉起一次鸿蒙端。

## 已知限制

- **鸿蒙 → Windows 的剪贴板**需要用户手点界面上的「粘贴」按钮。原因是普通应用声明 `ohos.permission.READ_PASTEBOARD` 会导致安装直接失败（错误码 9568289），系统只允许通过临时授权窗口读取剪贴板。
- **鸿蒙端没有开机广播**：第三方应用拿不到 `BOOT_COMPLETED`，所以「重启后自动连」由 PC 端守护进程检测设备开机时间后拉起一次实现，设备锁屏时会等到解锁。
- **承载进程靠窗口保活**：鸿蒙端负责维持连接的 Ability 是一个普通 UIAbility（系统没有给后台服务对外开放的启动方式），它的窗口会被立即最小化；系统在极端省电策略下仍可能回收它，此时连接会在设备侧恢复后自动重连。

## 仓库结构

```
deskflow/     Windows 端完整源码（Qt 6.8.3 / MSVC / CMake）：GUI、core、协议、注入、传输
harmony/      鸿蒙端（DevEco / hvigor）：ArkTS 界面 + C++ 协议与注入插件
scripts/      构建、打包、安装、开机守护脚本
docs/         架构、构建、踩坑记录
```

- 架构与协议：[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)
- 从源码构建：[docs/BUILD.md](docs/BUILD.md)
- 踩过的坑（含实测数字）：[docs/PITFALLS.md](docs/PITFALLS.md)
- 更新记录：[CHANGELOG.md](CHANGELOG.md)

## 参与

Issue / PR 都欢迎，尤其是这些方向：鸿蒙端后台保活、剪贴板反向同步的系统级方案、多设备同时连接。提 PR 前请先看 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 许可

Flux 继承上游 Deskflow 的 **GPL-2.0**（含 OpenSSL 链接例外），见 [LICENSE](LICENSE) 与 [LICENSE-EXCEPTION](LICENSE-EXCEPTION)。

上游与协议来源：

- [Deskflow](https://github.com/deskflow/deskflow) —— Windows 端基础，键鼠共享与 Barrier/Synergy 协议实现
- [Synergy](https://symless.com/synergy) / [Barrier](https://github.com/debauchee/barrier) —— 协议血统
- 鸿蒙端基于 OpenHarmony NDK 的 `OH_Input` 注入接口