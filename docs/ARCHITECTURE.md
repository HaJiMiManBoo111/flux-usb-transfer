# Flux 架构说明

Flux 是 Deskflow 1.27.0（Windows 端 Qt/C++ 键鼠与文件共享）与鸿蒙电脑客户端「灵犀」（ArkTS + NDJSON native 插件，bundle `com.deskflow.ohospoc`）源码级合并后的双端产品：一套键鼠跨两块屏，文件可经 USB 或键鼠连接传输，剪贴板单向自动同步。本文件只描述**当前实现**的进程划分、两条传输通道、注入/剪贴板链路、保活机制与常量，不覆盖安装与构建细节。

## 1 组件划分

| 进程（Windows） | 源码 | 职责 |
|---|---|---|
| `flux.exe` | `deskflow/src/apps/deskflow-gui/flux-gui.cpp` | Qt Widgets 壳：主窗口、设置、文件传输页、日志；用 `QProcess` 拉起并托管 core |
| `flux-core.exe` | `deskflow/src/apps/deskflow-core/` | 真正干活的 server/client：TCP 24800、注入事件生成、DFTR 文件发送、剪贴板、IPC 服务端 |
| `flux-daemon.exe` | `deskflow/src/apps/deskflow-daemon/DaemonApp.cpp` | 仅 Windows 构建，系统服务；在 UAC 安全桌面/登录界面经 `MSWindowsWatchdog` 提权拉起 core（`CoreProcess::ProcessMode::Service`） |

GUI 启动 core 时只传一个位置参数：模式字符串 `server` 或 `client`（`CoreProcess::start`，`CoreProcess.cpp:419`），server 模式另写临时配置文件（`:421-437`）；`ProcessMode::Desktop` 走 `QProcess`，`Service` 走 daemon（`:493-497`）。GUI 进程自身还有 `flux` 的 QLocalServer 做单实例检查（`MainWindow.cpp:133/197`）。

**IPC**：Qt `QLocalServer`/`QLocalSocket`，服务名 `kCoreIpcName = "@CMAKE_PROJECT_NAME@-core"`（`common/Constants.h.in:24`，工程名 `flux`，CMake 见 `deskflow/CMakeLists.txt:93-94`），Windows 上即命名管道 `\\.\pipe\flux-core`。协议是单行文本 `command[=args]`：

- GUI → core：`stop`；`sendFiles=` + 用 ASCII `0x1f` 连接的绝对路径（`CoreIpcClient.cpp:32-40`，`CoreIpcServer.cpp:41-47`）。
- core → GUI：`connectionState`、`fileTransferProgress`。后者载荷为 `"<已发>/<总数> <文件名> <字节>"`（`Server.cpp:2141`，GUI 在 `CoreProcess.cpp:666-667` 转成 `fileTransferProgress` 信号，`FileTransferPage.cpp:938` 显示为 `KVM <args>`）。所有 core→GUI 推送都经 `ipcSendToClient` 排队投递（`CoreIpc.cpp:13-22`）。

## 2 两条文件传输通道

### 2.1 hdc 通道（USB 直传）

`deskflow/src/lib/gui/transfer/HdcProcess.{h,cpp}` 封装 `hdc.exe`：`resolveDevice()`、`listRemote()`、`remoteDirSize()`、`send()`、`pull()`、`wakeScreen()`，统一用 `QProcess` 调 `hdc file send` / `hdc file recv` 与 `hdc shell`：参数分别为 `{"-t", serial, "file", "send", ...}`（`HdcProcess.cpp:721`、目录分支 `:832-833`）、`{"-t", serial, "file", "recv", ...}`（`:907`）。进度由解析 hdc 标准输出得到，信号 `progress(done,total,currentFile)` 与 `logLine`。

线程模型（`FileTransferPage::startWorker()`，`FileTransferPage.cpp:175-231`）：传输 worker 线程 objectName `FileTransferHdc`（`:181-191`），目录浏览与设备枚举单独一个 `FileTransferHdcList` 线程与独立 `HdcProcess`（`:196-203`）。这样 10 GB 级拉取不会饿死目录列表；`requestRemoteListing()` 用 `std::atomic<quint64> m_listingGen` 代际号丢弃陈旧回灌（`:657`）。修复前只用一个 worker，327 秒的大拉取会把切目录请求全部堵在同一线程。

本地路径必须转反斜杠：Windows `hdc.exe` 把 `C:/...` 当相对路径再拼工作目录，`HdcProcess` 三处调用 `QDir::toNativeSeparators()`（`sendOneFile`、目录分支 `send`、`pullOne` 的本地暂存目录）；远端路径保持正斜杠。

### 2.2 KVM/DFTR 通道（走键鼠同一条 TCP）

协议帧（`deskflow/src/lib/deskflow/FileChunk.h:22`）：

```
"DFTR" (4) | mark (1) | length (4, big endian) | data (length bytes)
data = transferId (4, little endian) | chunkType (1) | payload
```

- `mark` 是外层 `ChunkType`：`1 = DataStart`（payload 为 8 字节小端文件大小）、`2 = DataChunk`、`3 = DataEnd`。
- 外层 4 字节长度由 `ProtocolUtil::writeString()` 写，故大端；内层 `transferId` 与 8 字节大小头是小端（`FileChunk.cpp:19`、`FileChunk.h:26-36`）。
- 单块上限 `s_fileChunkPayloadSize = 512 * 1024`（`FileChunk.h:50`），因为外层走 `%s` 受限 1 MB，超限会让 `ProtocolUtil::readf()` 抛 `BadClientException` 断链；接收侧对超 512 KB 的块打警告（鸿蒙 `deskflow_client.cpp:803`）。
- 文件大小上限 `s_fileChunkMaxFileSize = 100 GiB`（`FileChunk.h:53`），服务端另有单文件 200 MB 的实用上限（`Server::handleFileSendRequest`，`Server.cpp` 内以 `200LL * 1024 * 1024` 判断）。

`DDRG` 先于 `DFTR` 到达，格式 `kMsgDDragInfo = "DDRG%2i%s"`（`ProtocolTypes.cpp:47-48`），`fileCount` 2 字节大端 + NUL 分隔、逐项 NUL 结尾的文件名列表（`ClientProxy1_5::sendDragInfo`，`ClientProxy1_5.cpp:46-59`）。服务端在 `Server::handleFileSendRequest` 里先写完整 DDRG，再为每个文件分配递增 `transferId` 并 `StreamChunker::sendFile()`；单条 `fileTransferProgress` 在每次排队后发出（`Server.cpp:2119-2141`）。发送端 `ClientProxy1_5::fileChunkSending` 只补外层 `mark`（`:61-73`），收端 `fileChunkReceived`/`dragInfoReceived`（`:88-145`）解析后投 `FileChunkReceived`/`FileDragInfoReceived` 事件。

鸿蒙接收：`DeskflowClient::handleMessage` 的 `"DFTR"`/`"DDRG"` 分支（`deskflow_client.cpp:1284/1294`）→ `handleFileTransfer()`（`:705`）按 transferId 建 `ifstream`，校验 `expectedSize`、累计 `receivedSize`、`DataEnd` 时核对大小并 `finishFileTransfer()`（`:624-651`）；`handleDragInfo()`（`:656`）把 DDRG 文件名清洗后入队，DataStart 时弹一个配对，队列空则退化 `unnamed_<id>.bin`。落盘目录 `kDefaultFileSaveDir = "/data/storage/el2/base/haps/entry/files/Deskflow"`（`:233`）。

方向：DFTR 当前由 core（server）→ 鸿蒙客户端，GUI 的「经 KVM 发送」即走此路（`FileTransferPage.cpp:819`）；反向 KVM 上传（设备→PC）未在两端找到对称实现（待核实）。

## 3 键鼠注入

服务端把事件编码成 4 字符消息码（`deskflow/src/lib/deskflow/ProtocolTypes.h`），鸿蒙 `DeskflowClient::handleMessage`（`deskflow_client.cpp:1012`）逐个消费：

| 消息 | 语义 | 鸿蒙处理位置 | 注入调用 |
|---|---|---|---|
| `CINN` | 进入本屏：x,y,seq,mask；x=y=-1 仅切修饰键 | `:1029` | 钳位后 `injectMouseMove` + `syncModifiers` |
| `COUT` | 离开本屏 | `:1056` | 释放按下的鼠标键 |
| `DMMV` | 绝对移动 | `:1076` | `fluxClampPointer` 后 `injectMouseMove(cx,cy)` |
| `DMRM` | 相对移动 | `:1088` | 当前指针 + delta 后钳位 |
| `DMDN` / `DMUP` | 按下/抬起，只带 button | `:1100` / `:1109` | `injectMouseButton(button, true/false)` |
| `DMWM` | 滚轮 ±120/格 | `:1118` | `injectMouseWheel` |
| `DKDN` / `DKUP` | 键按下/抬起：id,mask,button | `:1126` / `:1139` | `syncModifiers` + `injectKeyEvent` |
| `DKRP` / `DKDL` | 重复键 / 带语言 | `:1152` / `:1166` | 同上 |
| `DSOP` | 握手完成 | `:1207` | 进入 runtime |

注入实现落在 `deskflow_client.cpp:1477-1645`：`injectMouseMove`、`injectMouseButton`、`injectMouseWheel` 调 `OH_Input_InjectMouseEventGlobal(ev)`，`injectKeyEvent` 调 `OH_Input_InjectKeyEvent(ke)`。三类硬约束：

1. **坐标钳制**：`OH_Input_InjectMouseEventGlobal` 把坐标 0 视为无效（返回 401，整条事件丢弃），因此 MOVE/BUTTON 注入前都钳到 `[1, W-1] / [1, H-1]`（`fluxClampPointer`，`:1479` 注释；CINN/DMMV/DMRM 存指针前也钳）。
2. **`actionTime = -1`**：所有注入事件的 `actionTime` 都传 -1（`injectMouseMove` `:1504`、`injectMouseButton` `:1556`），项目实机结论是走 `GetSysClockTime()` 基准；SDK 本身只把它定义为开机微秒数。
3. **修饰键按位同步**：`syncModifiers(mask)`（`:1364`）遍历 Shift/Control/Alt/Meta/Super/AltGr 注入修饰键 DOWN/UP；`DKDN/DKUP/DKRP/DKDL` 的 id 是 `int16_t`，必须 `static_cast<uint16_t>(id)` 再查 `m_keyStates`，否则 `0xEFE1` 符号扩展成 `0xFFFFEFE1` 与 `syncModifiers` 的键重复，产生 Shift 双注入（四处 `:1132/1145/1159/1173` 已是 `uint16_t`）。

401 时的自愈：`recoverInjectionPermission()`（`:1408`）重新申请注入授权；连续 201/401 的日志由 `noteInjectDenied()` 做 5 秒节流（`:1389-1406`），避免熄屏时逐帧刷屏。

## 4 剪贴板

消息码 `CCLP`（声明所有权）与 `DCLP`（内容），`ProtocolTypes.cpp:21/44`。容器是 `IClipboard` 的 marshal 格式（`deskflow/src/lib/deskflow/IClipboard.cpp:74-119`）：`numFormats(4,BE) | format(4,BE) | size(4,BE) | data`；鸿蒙 `marshalText()` 同构（`deskflow_client.cpp:437-453`，numFormats=1、format=0、4 字节大端长度）。

流程：Windows 端 `StreamChunker::sendClipboard()` 先发 `DataStart`（ASCII 十进制总长）再按 `512 KB` 分块（`StreamChunker.cpp:17`），mark 1/2/3 与 DFTR 同义；上限由 `Settings::Server::ClipboardSize`（`Settings.cpp:387`）默认 3 MiB 控制。鸿蒙收 `DCLP` 在 `:1217-1281` 组装后 `unmarshalText()` 并回调 ArkTS 写系统剪贴板；上传方向 `pushClipboard()`（`:552`）先 `grabClipboard()` 发 `CCLP` 再分块 `sendClipboard()`（`:490`）。

- 开关：`Settings::Server::EnableClipboard`（`common/Settings.h:109`，默认 true 在 `:373` 起的 `m_defaultTrueValues` 列表 `:380`）；安装脚本曾写死 `enableClipboard=false`，现应保持 true，否则 `Server.cpp:471/501/1172` 三处早退导致双向都不通。
- 🔴 系统边界：鸿蒙普通应用不能声明 `ohos.permission.READ_PASTEBOARD`（声明即安装失败 9568289），因此**鸿蒙 → Windows 必须用户点一次界面 PasteButton** 取得临时授权；**Windows → 鸿蒙**可自动。这是权限模型，不是代码缺陷。

## 5 连接与保活

- 传输面：服务端监听 `0.0.0.0:24800`，鸿蒙客户端拨 `127.0.0.1:24800`（README 连接步骤）。USB 场景下由 PC 侧 `hdc rport tcp:24800 tcp:24800` 建反向隧道，设备侧连本地回环即进 PC；隧道是瞬态的，设备重新枚举/休眠/hdc server 重启即丢。
- `scripts/flux-watchdog.ps1`（294 行）每 20 s 做两件事：保证 `flux.exe` 在跑且 24800 有监听；保证 hdc 反向隧道存在（`rport`，`:221`）。另外维护开机自启快捷方式（`Repair-Autostart`，`:41`）。
- 自愈：server 模式下连续 3 轮「进程在跑但不监听」→ 杀 `flux-core`/`flux` 并重启 GUI；重启前把 conf 的 `startCoreWithGui=false` 修回 true（否则新 GUI 仍跳过 `startCore()`）；每次登录最多救一次、30 分钟冷却（`:113-198`）。
- 开机自连：**每个设备开机只拉起一次**承载 Ability。用 `uptime -s`（`:232`）与状态文件比对，容差 120 s 消除相邻秒抖动；确认新开机才 `aa start -a BackGroundAbility -b com.deskflow.ohospoc --ps ...`（`:273`），锁屏错误 `10106102` 只记日志保持 pending。
- **watchdog 不做**：不周期性 `aa start`、不 `power-shell wakeup`、不轮询设备（文件头 `:1-12` 与 `:206` 明示）。周期性启动会把用户最小化的设备窗口弹回前台；唤醒设备只在 `flux.exe` 收到系统恢复消息时由 `MainWindow::wakeRemoteScreen()` 一次性触发。
- `Settings::Gui::AutoStartCore`（键 `gui/startCoreWithGui`，`Settings.h:77`）**是纯用户偏好**，唯一读取点 `MainWindow.cpp:817-820`；运行期不得回写（历史 bug：`closeEvent` 把「上次 core 是否在跑」写进该键，导致重启后 core 永不启动、24800 永不监听）。默认 false（`Settings.h:345`），安装包写 true。

## 6 端口 / 路径 / 常量

| 常量 | 值 | 位置 |
|---|---|---|
| 键鼠/DFTR TCP 端口 | `24800` | README 连接步骤；watchdog `$Port`（`:26`） |
| IPC 管道名 | `flux-core`（`\\.\pipe\flux-core`） | `Constants.h.in:24` |
| 命令/事件 | `sendFiles=`、`fileTransferProgress=`、`stop` | `CoreIpcClient.cpp:39`、`CoreIpcServer.cpp:33-47` |
| DFTR 单块 | `512 KB` | `FileChunk.h:50` |
| DFTR 单文件实用上限 | `200 MB` | `Server::handleFileSendRequest` |
| 剪贴板上限 | `3 MiB`（默认） | `Settings.cpp:387` |
| 剪贴板分块 | `512 KB` | `StreamChunker.cpp:17`；鸿蒙 `deskflow_client.cpp:506` |
| 鸿蒙文件落盘 | `/data/storage/el2/base/haps/entry/files/Deskflow` | `deskflow_client.cpp:233` |
| 设备侧文档目录 | `/storage/media/100/local/files/Docs/Desktop/...` | GUI 远程浏览截图与传输日志 |
| watchdog 互斥体 | `Global\FluxWatchdog2` | `flux-watchdog.ps1:19` |
| watchdog 状态文件 | `_flux_upload\flux-watchdog-device.txt` | `flux-watchdog.ps1:30` |
| 鸿蒙 bundle / Ability | `com.deskflow.ohospoc` / `BackGroundAbility` | `AppScope/app.json5:17`、`module.json5` |

## 7 数据流（一页图）

```mermaid
flowchart LR
  subgraph PC["Windows"]
    GUI["flux.exe<br/>MainWindow / FileTransferPage"]
    DAEMON["flux-daemon.exe<br/>UAC 安全桌面提权"]
    CORE["flux-core.exe<br/>Server / Client"]
    HDC["hdc.exe<br/>file send / recv"]
  end
  subgraph DEV["HarmonyOS 设备"]
    AB["BackGroundAbility<br/>ArkTS 承载进程"]
    CLIENT["DeskflowClient<br/>socket + 协议"]
    INJ["OH_Input_Inject*"]
    FS["/storage/media/100/local/files/Docs"]
    CLIP["系统剪贴板"]
  end
  GUI -- "IPC 管道 flux-core<br/>sendFiles= / fileTransferProgress=" --> CORE
  GUI -. "Service 模式" .-> DAEMON
  DAEMON -- "拉起/托管" --> CORE
  CORE -- "TCP 24800 键鼠 + DFTR" --> CLIENT
  CLIENT --> INJ
  CORE -- "DFTR 512KB 分块" --> CLIENT
  CLIENT --> FS
  GUI -- "hdc 通道<br/>file send / recv" --> HDC
  HDC -- "USB" --> FS
  CLIENT -- "DCLP 下发 / CCLP 上传" --> CLIP
  WD["scripts/flux-watchdog.ps1"] -. "每 20s 维护监听与 hdc rport 隧道" .-> CORE
  WD -. "每次设备开机一次 aa start" .-> AB
```

## 相关文档

- [构建与打包](BUILD.md)
- [踩坑与实测结论](PITFALLS.md)
- [项目说明与连接步骤](../README.md)
