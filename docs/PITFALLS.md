# 踩坑记录（Flux）

> 每条四段：**症状 → 根因 → 修法/规避 → 证据**。证据优先给本仓库 `文件:行`；标「实测记录」的数字来自项目修复文档（不在本仓库）。未真机验证的判断显式标「推断，未实证」。
> 行号对应 `flux` 分支 2026-12-03 的树。部分 Windows 侧行号取自当日实测记录，可能随重构漂移。

---

## 1. hdc 把正斜杠绝对路径当相对路径

- **症状**：GUI 点「发送到鸿蒙」全部失败，日志出现把两个根拼在一起的路径：
  `[Fail]Error opening file: no such file or directory, path:C:\Users\Administrator\AppData\Local\Programs\Flux/C:/Users/Administrator/Desktop/...`
- **根因**：Qt `QFileInfo::absoluteFilePath()` 返回正斜杠路径（`FileTransferPage.cpp:553` 把它存进 `Qt::UserRole`）。Windows 版 `hdc.exe` 不认这种「绝对路径」，把它当相对路径，在自己的工作目录（GUI 安装目录）前再拼一遍。
- **修法**：传给 hdc 的**本地**路径一律过 `QDir::toNativeSeparators()`；远端路径保持正斜杠。三个调用点：`HdcProcess.cpp:722`（sendOneFile）、`:833`（send 目录分支）、`:908`（pullOne 的本地暂存目录）。
- **证据**：同文件同目标 A/B：反斜杠 → `FileTransfer finish, Size:14`；正斜杠 → `[Fail] path:C:\...\Quick\C:/...`。修复后真机 `45024 B`、两端 MD5 一致。中文名与故障无关。

## 2. 单 worker 线程：10 GB 拉取把目录列表饿死 327 秒

- **症状**：从鸿蒙拉大文件期间切文件夹，右侧列表空白；传输结束才回填。日志：`13:33:03` 开始拉取，期间 4 次 `读取远程目录` 全部排队，`13:38:30 FileTransfer finish, Size:10744281958, time:326457ms`。
- **根因**：传输与目录浏览共用一个 `HdcProcess` worker 线程（当时只 `moveToThread(m_workerThread)`）。10 GB 拉取占满该线程 327 秒，列表请求只能排队；`requestRemoteListing()` 又提前 `clear()` 树，于是整段时间空白。
- **修法**：目录浏览/设备枚举拆独立线程 + 代际号。`FileTransferPage.cpp:196-203` 新建 `m_listThread`（objectName `FileTransferHdcList`）与 `m_listHdc`；`:642-678` 用 `++m_listingGen`，worker 与回灌各检查 `gen != m_listingGen.load()`，丢弃陈旧结果；`:648-651` 不再提前 `clear()`，`:684` 拿到数据后才清空重填。另删 `itemDoubleClicked`，只留 `itemActivated`（`:160-164`），否则一次双击派发两次导航。
- **证据**：结构性分流后，1.06 GB 拉取（`time=40865ms`）期间导航日志连续返回 `共 11 项`/`共 32 项`，无空白等待。列表单轮仍可能慢（远端递归 `stat/find` 最长 180 s），但不再占用传输线程。

## 3. 鸿蒙 socket 未关 Nagle，每条消息被扣 ~40 ms

- **症状**：鼠标发涩、拖拽不跟手；每组第 1 条快（1.3–3.6 ms），之后每条固定 ~40 ms。重启客户端后短暂变好。
- **根因**：PC 侧已禁 Nagle（`deskflow/src/lib/net/TCPSocket.cpp:285`），设备端 `SocketStream::connect()` 没有 `setsockopt`。运行期每条消息后回写 4 字节 `CNOP`（`deskflow_client.cpp:947-950`），这个 8 字节小包在 Nagle 下要等上一包 ACK 才能出队，写操作又在消息循环内，直接卡住整条循环。
- **修法**：`socket_stream.cpp:76` 加 `setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one))`；协议与 CNOP 行为不动，回退即删两行。
- **证据**：USB 隧道单次往返 median `40.0 ms → 0.96 ms`；50 条 DMMV 排空 `40.49 ms → 9.39 ms`；设备逐条处理成本 0.01 ms 不变。WiFi 往返 50.46 ms ⇒ hdc 隧道不是瓶颈。

## 4. `int16_t id` 符号扩展导致同一 Shift 双注入

- **症状**：Shift+字母无效或时灵时不灵；Shift 像被按住/粘滞。
- **根因**：`DKDN/DKUP/DKRP/DKDL` 的 `id` 声明为 `int16_t`，协议按 `uint16_t` 写入 `0xEFE1` 后 id 变负；`static_cast<uint32_t>(id)` 符号扩展成 `0xFFFFEFE1`。`syncModifiers` 用干净的 `0xEFE1` 做 `m_keyStates` 键，按键分支却用扩展值 ⇒ 同一 Shift 两个键：按下注入两次 SHIFT_LEFT DOWN、松开两次 UP，扰乱系统按键 latch。
- **修法**：四处统一 `uint32_t k = static_cast<uint16_t>(id);`，与 `keysymToKeycode` 内部的 `keysym &= 0xFFFF` 口径一致。当前树已修：`deskflow_client.cpp:1132 / :1145 / :1159 / :1173`。
- **证据**：修复前 `DKDN id=0xEFE1` 在 map 中查不到，与 `kKeyShiftL` 键并存；`maskModifierKeysym` 返回 `0xEFE1`（`protocol_types.h:162`）。彻底消除还需实测「注入的修饰态是否被 MMI 套用到后续字母」——**推断，未实证**。

## 5. 滚轮：120 倍过冲、0 坐标 401、双轴丢一轴

- **症状**：部分应用/部分位置滚轮完全没反应；有时滚一下冲很远；斜向滚只动一个方向。
- **根因**：
  1. SDK 契约 `OH_Input_SetMouseEventAxisValue`：`1.0 equals one unit forward`（一格=1.0），而服务端 DMWM 每格 `±120`；原样注入即 120× 过冲。
  2. 滚轮坐标未钳位。坐标 0 被 `OH_Input_InjectMouseEventGlobal` 判 401（`INPUT_PARAMETER_ERROR`），整条事件丢弃；指针默认 `{0,0}`、相对移动可走到 0。
  3. 每个事件只有一个 `axisType`，代码 `(yDelta!=0) ? 垂直 : 水平` 二选一，另一轴被丢。
  4. `BEGIN→UPDATE→END` 三连共用同一个满 axisValue，只有 1 条 UPDATE。
- **修法**：坐标与 MOVE/BUTTON 同样钳 `[1,W-1]/[1,H-1]`；DMWM 把 `±120` 归一为 `±1.0`（如 `yDelta/120.0f`，别对 4/5 按钮路径的 `±1` 再除）；每个非零轴各发一组 AXIS 序列；BEGIN 带 0、仅 UPDATE 带增量。
- **证据/现状**：坐标钳位已修（`deskflow_client.cpp:1584-1585`，统一 `fluxClampPointer`；DMMV/DMRM/CINN 也已钳，`:1042-1044 / :1081-1084 / :1093-1095`）。**±120 归一仍未修**（`:1587` 仍是 `static_cast<float>(yDelta)`）、**双轴仍二选一**（`:1586`）。归一后的真机效果未实测。

## 6. 剪贴板默认值三层覆盖，旧偏好还会持久化 false

- **症状**：协议、NAPI、ArkTS 代码齐全，剪贴板就是不同步；Windows 日志 `clipboard sharing is disabled`，设备日志 `ignored (sync=0)`。
- **根因**：三层默认值把链路关死。① 分发配置 `enableClipboard=false` 写进便携 `settings\Flux.conf`；② `server/Config.cpp:555` 原样下发 `kOptionClipboardSharing=0`；③ `server/Server.cpp:1116` 置 `m_enableClipboard=false`，三处早退全命中（`:471` 离开主屏、`:501` 进入新屏、`:1172` 收到 CCLP 直接 return）。设备端 `Index.ets`/`BackGroundAbility.ets` 的 `clipboardSync=false`，`doConnect()` 无条件下发，`deskflow_client.cpp:1264` 逐条走 `ignored (sync=0)`、`:554` 的 `pushClipboard` 首行 return。
- **修法**：两端默认改 true。**只改代码默认值不够**：旧版已把 `clipboard_sync=false` 写进设备偏好库，`getSync(key,true)` 遇到已存 false 仍返回 false。必须加一次性迁移标记（`clipboard_sync_migrated_v2`）：标记缺失时强制写 true 再落标记，之后才尊重用户选择。当前 `scripts/package.ps1:65` 已是 `enableClipboard=true`。
- **额外陷阱**：进入本机屏幕（CINN）后**不要发 CCLP 去「抓取」**。服务端 `handleClipboardGrabbed` 会把客户端剪贴板标记为 `m_dirty=false` 并清空缓存，反而抑制后续 DCLP 推送；静默等 DCLP 即可（`deskflow_client.cpp:1049-1052` 注释）。
- **硬边界**：鸿蒙普通应用声明 `ohos.permission.READ_PASTEBOARD` 即安装失败 **9568289**。所以 Windows→鸿蒙自动；鸿蒙→Windows 必须用户点一次界面 PasteButton（系统临时授权）。这是权限模型，不是可绕过的 bug。
- **证据**：Windows→鸿蒙实测 `DCLP: assembled 33 bytes, text 21`、WPS 收到 `local_data_notify`，`ignored (sync=0)` 出现 0 次。

## 7. `Gui::AutoStartCore` 被运行期写成「上次 core 是否在跑」

- **症状**：重启后 Flux 界面在、`24800` 不监听，core 迟迟不起。实测：GUI 08:39:37 启动，core 09:35:32 才起，**晚 56 分钟**；watchdog 从 08:39:58 到 09:02:48 连刷 68 条 `flux.exe running but 24800 not listening yet`。Windows 事件日志 0 条 ⇒ 不是崩溃，是从未启动。
- **根因**：一个键两种用途。`MainWindow.cpp:817-820` 把它当**用户偏好**读取；`:1090-1093` 在 `closeEvent` 写入 `m_coreProcess.isStarted()`（运行状态）；`:1129-1131` core 起来后又写回 true。上次真退出时 core 未运行 ⇒ 偏好被写成 false ⇒ 下次启动跳过 `startCore()`，core 永不启动。隐藏到托盘（`closeToTray=true` 默认）不走 `closeEvent`，所以只在「真退出且 core 未运行」时触发。
- **修法**：删掉两处运行期写入，该键只作偏好；`Settings.h:345` 的缺省仍为 false，由安装包写 true。watchdog 增加自愈：`Get-CoreMode` 只在 Server 模式管；连续 3 轮（约 60 s）不监听 → 重启 GUI；**重启前把 `startCoreWithGui` 修回 true**，否则白重启（e2e 实测：只重启不修偏好，重启后仍不监听；修偏好后 60 s 自愈）。门控：每次登录最多救一次、只在登录后 10 分钟窗口内。
- **副作用（必须知道）**：GUI 里点「停止核心」后正常退出，下次启动仍会自动拉起 core；登录后 10 分钟内主动停 core 会被救一次。
- **证据**：`AFTER_QUIT startCoreWithGui=true`、`RECOVERED_AFTER_S=60`、`FINAL listen=1 core=25584`；全量 grep `AutoStartCore` 运行期写入点 0 个。

## 8. `uptime -s` 抖动让 watchdog 每 20 秒 `aa start` 一次

- **症状**：鸿蒙端窗口反复弹出/闪烁；watchdog 日志每 20 秒一条 `device rebooted` + `aa start`。
- **根因**：用 `uptime -s` 当「本次开机」锚点，但它在相邻调用间会在两秒之间抖动（实测 `17:16:19` / `17:16:20`）。字符串比较每轮都判「刚重启」⇒ 每个巡检周期都拉起一次承载 Ability。
- **修法**：解析成 `[datetime]` 比较，差值 ≤**120 秒**视为同一次开机；真变化才写状态文件并置 `$launchPending`（窗口 30 分钟）；**10 分钟冷却**防握手期间重复闪窗；已连上（`Get-Established` 非空）直接放弃拉起；pending 时 5 s 轮询，否则 20 s。锁屏 `10106102` 只记日志、保持 pending。
- **证据**：修复后同一 watchdog 连续 75 秒无 `device rebooted`；`PSParser TOKENS=1614 ERRORS=0`。`scripts/flux-watchdog.ps1` 当前 14,742 B，与修复文档一致。

## 9. 承载 Ability 是普通 UIAbility，先天空窗口；本 SDK 没有 `Window.hide()`

- **症状**：点鸿蒙端「连接」额外弹出一个空白页；`aa start` 后前台多一个白底窗口。
- **根因**：`BackGroundAbility` 是 `module.json5` 里的普通 `UIAbility`（`abilities[1]`），没有 `onWindowStageCreate`，系统给它一个带启动图/白底的空窗口。`Index.ets` 的 `startBg()` 在 `16000068`（已存在）回退时调 `context.startAbility(want)` **不带 StartOptions**，窗口被显示到前台。
- **修法**：`onWindowStageCreate` 记下 stage 后立刻最小化；`onForeground` 再兜一次；`onNewWant` 开头也缩回。本 SDK（`compatibleSdkVersion 5.0.0(12)`）的 `window.Window` **没有 `hide()`**（编译报 `Property 'hide' does not exist`），只能 `minimize()`；失败走 `setWindowTouchable(false)` + `setWindowFocusable(false)` 兜底。回退路径改 `startAbility(want, { processMode:1, startupVisibility:0 })`（`STARTUP_HIDE`）。
- **副作用/边界**：`minimize()` 生效前窗口仍会亚秒级闪一下；承载进程在极端省电策略下可能被系统回收（README 已写）。锁屏时 `aa start` 返回 `10106102 The device screen is locked during the application launch`，只能等解锁——第三方应用无法在锁屏下自启 UIAbility。
- **证据**：设备 hilog `carrier window minimized, no blank page can stay in front`，系统 `onMinimizeScene ... set icon from show to [hidden]`（系统窗口管理器佐证，不是只打日志）。

## 10. 编译/脚本编码：BOM、ASCII、CRLF 一个都不能省

- **症状**：MSVC 报 `C4819`（文件包含不能在当前代码页中表示的字符），或中文字符串在程序里变乱码；`.ps1` 语法正确但中文字面量永远匹配不上；`.cmd` 在中文系统上行为怪异。
- **根因**：MSVC 对无 BOM 源文件按系统 ANSI 代码页解码；中文注释/字符串触发 C4819 或静默乱码。PowerShell 5.1 读**无 BOM** 的 UTF-8 `.ps1` 按 ANSI（CP936）解码，中文字符串变乱码且**不抛异常**。`.cmd` 由 cmd.exe 按 OEM/ANSI 代码页解析，非 ASCII 内容不可靠。
- **修法**：含中文的 Windows 侧源码存 **UTF-8 with BOM**；`.cmd` 保持**纯 ASCII + CRLF**；`.ps1` 注释与字符串**纯 ASCII**（需要中文时改用 UTF-8 BOM，但项目选择纯 ASCII）。
- **证据**：`HdcProcess.cpp` 头三字节 `EF BB BF`，33,501 B；`scripts/package.ps1:3-4` 明写 `Pure ASCII on purpose: PowerShell 5.1 reads a BOM-less UTF-8 .ps1 as ANSI`；`build.cmd`/`package.cmd` 全 ASCII 且 CRLF（17/15 行均带 `\r`）。C4819 的原始编译日志未在本仓库留存。

## 11. `cmake --install` 在本项目不可用（两个硬坑）

- **症状**：用 `cmake --install` 打包，要么报运行时依赖解析失败，要么包里少了 DirectX 编译 DLL。
- **根因**（cmake 4.4.3 实测）：
  1. `--dry-run` 直接 `Unknown argument --dry-run`；真跑报 `file Could not resolve runtime dependencies: libcrypto-3-x64.dll libssl-3-x64.dll` —— Release 目录本就没有 OpenSSL 运行时。
  2. GUI 的 install 规则含 `REGEX "/dx[^/]*\.dll$" EXCLUDE`，把 `dxcompiler.dll` / `dxil.dll` 排除掉。
  3. 还会写 `build/install_manifest.txt`，越出打包写作用域。
- **修法**：打包脚本不用 `cmake --install`，直接按清单从 `build\bin\Release`、Qt SDK、OpenSSL `Library\bin` 拷 DLL（`scripts/package.ps1:7-15` 的注释即结论；`:158-160` 显式补 `libcrypto-3-x64.dll`/`libssl-3-x64.dll`）。
- **证据**：`scripts/package.ps1:7-13` 逐条记录了上述报错原文与 `REGEX` 规则。

## 12. `windeployqt` 需要可写的 `TMP`/`TEMP`

- **症状**：在受限环境/无写权限的临时目录下跑 `windeployqt`，部署中途失败或产包缺 DLL。
- **根因**：`windeployqt` 会在 `%TMP%`/`%TEMP%` 下解压/暂存，默认临时目录不可写或路径含空格/权限异常时失败。
- **修法**：构建/打包前把 `TMP`、`TEMP` 指到项目内可写目录：`build.cmd:8-9`、`package.cmd:10-11` 设为 `<root>\tmp`（先 `mkdir`）。最终打包已不用 `windeployqt`（直接拷 DLL），但 `build.cmd` 仍保留该设置。
- **证据**：`build.cmd:2` 注释 `Sets TMP/TEMP because windeployqt needs a writable temp dir`；`package.ps1:14-15` 同样保留 `TMP/TEMP` 指向 `<root>\tmp`。

## 13. 便携模式下 `--version` 会回写 `Flux.conf`

- **症状**：打包/安装脚本探测完 `--version`，便携包的 `settings\Flux.conf` 被改写：混入宿主机默认值（实测记录点名 `[log]`/`[core]` 段），鸿蒙兼容配置被破坏，首次启动行为异常。
- **根因**：`--version` 也会初始化 `Settings`；便携模式（`<exeDir>\settings\Flux.conf` 存在）下 Qt 把默认值/宿主机值写回该文件。`install.ps1:128` 注释：`--version initialises Settings and writes host values back`。
- **修法**：所有 `--version` 探测之后**重写一次**便携配置。`package.ps1:189-209` 先探测两个 exe，再 `Write-FluxConfigs` 覆盖；`package-final.ps1:77-80` 与 `install.ps1:202` 同样复位。探测时 PATH 只留 `dist` + 原系统 PATH，不预热 Qt/OpenSSL，才能证明包自包含。
- **证据**：`scripts/package.ps1:207-209`、`scripts/install.ps1:122-130`、`scripts/package-final.ps1:70-80`。具体被写入的键名未逐字节留档（见「核实边界」）。

---

## 核实边界（写进文档的不确定项）

- 第 10 条 C4819 的原始编译日志不在仓库内；「MSVC 按 ANSI 读无 BOM 文件」是编译器既定行为，但本项目触发时的完整报错文本未留档。
- 第 13 条 `--version` 实际写回的键名（`[log]`/`[core]`）来自实测记录；脚本只写「host values」，未附 conf diff。
- 第 4 条「注入修饰态是否被 MMI 套用」、第 5 条归一化/双轴修复后的真机效果、第 6 条迁移标记是否落库：均需真机，当前只有静态代码或历史记录。
- 第 8 条 watchdog 的具体实现只核对了文件字节数与文档描述，未逐行复核脚本逻辑。

## 症状速查表

| 症状 | 条目 |
|---|---|
| 发送到鸿蒙全部失败，日志路径出现 `C:\...\C:/...` | 1 |
| 拉取大文件时切文件夹，列表空白到传输结束 | 2 |
| 键鼠延迟稳定 ~40 ms，重启客户端短暂变好 | 3 |
| Shift+字母无效 / Shift 粘滞 / 重复按下 | 4 |
| 滚轮在屏幕边缘或部分应用无效，滚一下冲很远 | 5 |
| 剪贴板不同步；`clipboard sharing is disabled` / `ignored (sync=0)` | 6 |
| 重启后 core 56 分钟不起；watchdog 刷 `running but 24800 not listening` | 7 |
| 鸿蒙窗口每 20 秒自己弹出一次 | 8 |
| 点「连接」多出一个空白页 | 9 |
| MSVC `C4819`；脚本中文乱码但语法正确 | 10 |
| 打包报 `Could not resolve runtime dependencies`；包里缺 `dxcompiler.dll` | 11 |
| `windeployqt` 在临时目录失败 | 12 |
| 便携包 conf 被改写、开机不自启 | 13 |