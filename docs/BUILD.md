# 从源码构建 Flux

Flux = Deskflow 1.27.0（Windows，Qt 6.8.3 / C++20 / CMake）与灵犀（鸿蒙，ArkTS/C++）源码级合并。本文只写**仓库脚本当前真实执行**的路径；版本号以 `deskflow/CMakeLists.txt` 和 `scripts/package.ps1` 为准（当前 **1.27.1**）。

> 路径陷阱（先读）：`scripts\configure.cmd`、`scripts\build.cmd`、`scripts\install-qt.ps1` 把 `ROOT` 写死为
> `C:\Users\Administrator\Desktop\Quick\deskflow-lingxi`。仓库不在该路径时，前两个脚本仍会去构建那个目录。
> `scripts\package.cmd`（`%~dp0..`）和 `scripts\install.ps1`（`$PSScriptRoot` 的父目录）按脚本位置定位，任意路径可用；`package.ps1` 本身不解析路径，必须由 `package.cmd` 或仓库根目录调用。下文统一按写死路径给命令。

## 1. 环境前置

### Windows 端

| 组件 | 版本 / 位置 | 说明 |
|---|---|---|
| Visual Studio 2022 | Community，MSVC 14.44（cl 19.44.35228.0） | `configure.cmd`/`build.cmd` 调用 `VC\Auxiliary\Build\vcvars64.bat` |
| Windows SDK | 10.0.26100 | CMake 自动选中；`rc.exe` 随 SDK |
| CMake | 4.4.3，在 `PATH` 上 | 脚本里的 `tools\cmake\bin\cmake.exe` 实际不存在，靠 PATH |
| Qt | 6.8.3，`tools\Qt\6.8.3\msvc2022_64` | 只需 `qtbase`、`qtsvg`、`icu`（`install-qt.ps1` 原样） |
| OpenSSL | 3.6.5，`tools\openssl\Library` | 来自 conda-forge 包，含头文件与 `libcrypto-3-x64.dll`/`libssl-3-x64.dll` |
| 7-Zip | `C:\Program Files\7-Zip\7z.exe` | `package.ps1` 与 `install.ps1` 硬依赖 |
| Python | 3.x（aqt 需单独 `pip install aqtinstall`；`fetch-openssl.py` 用 3.14 的 `compression.zstd`） | 只用于一次性拉依赖 |

### 鸿蒙端

| 组件 | 版本 / 位置 |
|---|---|
| DevEco Studio | 默认 `C:\Program Files\Huawei\DevEco Studio`（本文命令均按此） |
| SDK | `DEVECO_SDK_HOME=<DevEco>\sdk`；工程声明 compatibleSdkVersion 5.0.0(12)、targetSdkVersion 6.0.0(20) |
| JDK | `<DevEco>\jbr` |
| Node | `<DevEco>\tools\node`（实测 v24.14.1） |
| hvigor | `<DevEco>\tools\hvigor\bin\hvigorw.js`（同目录有 `hvigorw.bat`） |
| hdc | `<DevEco>\sdk\default\openharmony\toolchains\hdc.exe`（实测 3.2.0f） |
| 设备 | HarmonyOS 6 / API 20+，PC / 2in1（全局注入只在 2in1 生效） |

## 2. Windows 构建（四条命令）

四条命令都在同一个 cmd 窗口里按顺序跑，路径为脚本写死的 `ROOT`。

### 2.1 configure

```bat
cd /d C:\Users\Administrator\Desktop\Quick\deskflow-lingxi
scripts\configure.cmd
```

实际执行：`vcvars64.bat` → Qt/OpenSSL 的 `bin` 前置到 `PATH` → `cmake -S deskflow -B build -G "Visual Studio 17 2022" -A x64`。关键开关（脚本原样）：

```
-DSKIP_BUILD_TESTS=ON -DBUILD_INSTALLER=OFF -DCMAKE_COMPILE_WARNING_AS_ERROR=OFF -DPACKAGE_VERSION_LABEL=flux
-DCMAKE_BUILD_TYPE=Release -DCMAKE_PREFIX_PATH="<Qt>;<OpenSSL>"
```

`SKIP_BUILD_TESTS` 只在 `deskflow/src/unittests/CMakeLists.txt` 里生效（跳过构建期 `ctest`）；`BUILD_INSTALLER=OFF` 跳过 CPack，安装包由 `package.ps1` 自己拼。成功时末尾为 `CONFIGURE_EXIT=0`。

### 2.2 build

```bat
scripts\build.cmd
```

执行 `cmake --build build --config Release -j 8`。脚本先把 `TMP`/`TEMP` 指到 `deskflow-lingxi\tmp`，再进 VS 环境；这一步必须保留，原因见 §5。产物：

```
build\bin\Release\flux.exe
build\bin\Release\flux-core.exe
build\bin\Release\flux-daemon.exe
```

成功时末尾为 `BUILD_EXIT=0`。

### 2.3 package

```bat
scripts\package.cmd
```

`package.cmd` 只设 `TMP`/`TEMP` 后调 `package.ps1`，**不**把 Qt/OpenSSL 的 `bin` 加进 `PATH`——这样后面 `--version` 能真正验证 dist 自包含。`package.ps1` 不使用 `cmake --install`，自己拷贝：

- `build\bin\Release` 下全部 `.exe`/`.dll`（含 `dxcompiler.dll`、`dxil.dll`）；`plugins\` 整树 + Qt SDK 的 `plugins\platforms\qwindows.dll`；`build\translations` 与 Qt SDK 的 `.qm`
- `tools\openssl\Library\bin` 的 `libcrypto-3-x64.dll`、`libssl-3-x64.dll`
- `docs\`、`LICENSE`、`LICENSE_EXCEPTION`、根 `README.md`、`settings\Flux.conf`、`scripts\flux-watchdog.ps1` 与 `install-autostart.ps1`

产物：`dist\flux-1.27.1-flux.zip`（压缩包内顶层目录是 `dist\`）。成功时末尾为 `PACKAGE_OK`、`PACKAGE_EXIT=0`。

### 2.4 install

```bat
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\install.ps1
```

从 `dist\flux-1.27.1-flux.zip` 解压安装。默认目标 `%LOCALAPPDATA%\Programs\Flux`；脚本会先探测 `C:\Program Files\Flux` 是否可写，可写就改装到那里。安装后建桌面/开始菜单 `Flux.lnk`、写卸载项（HKLM 优先，失败退 HKCU）、生成 `uninstall.cmd`/`uninstall.ps1`，并跑一次 `flux.exe --version` 与 `flux-core.exe --version` 验证。成功时输出 `INSTALL_OK=1`（失败抛异常，非 0 退出）。

⚠️ 脚本会**无条件删除**旧版 `%LOCALAPPDATA%\Programs\Deskflow-Lingxi` 及其快捷方式/注册表项；仍依赖旧版时不要执行。

可选自检：

```bat
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\verify-install.ps1
```

## 3. 鸿蒙构建

`scripts\harmony\build-hap.cmd` 和 `install-hap.cmd` 里的 `PROJ`/`HAP` 仍指向 `deskflow-win-pack\deskflow-harmonyos-main`，直接跑会构建另一个目录。在当前仓库构建用下面这组命令（工程根换成你的 checkout）：

```bat
set "DEVECO=C:\Program Files\Huawei\DevEco Studio"
set "DEVECO_SDK_HOME=%DEVECO%\sdk"
set "JAVA_HOME=%DEVECO%\jbr"
set "PATH=%DEVECO%\tools\node;%DEVECO%\tools\ohpm\bin;%DEVECO%\sdk\default\openharmony\toolchains;%DEVECO%\sdk\default\hms\toolchains;%DEVECO%\jbr\bin;%PATH%"
cd /d C:\Users\Administrator\Desktop\Quick\_gh_clean\harmony
"%DEVECO%\tools\node\node.exe" "%DEVECO%\tools\hvigor\bin\hvigorw.js" --mode module -p product=default -p buildMode=release assembleHap --no-daemon
```

产物：`harmony\entry\build\default\outputs\default\entry-default-signed.hap`。装机：

```bat
set "HDC=C:\Program Files\Huawei\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe"
"%HDC%" list targets
"%HDC%" -t <设备序列号> install -r entry\build\default\outputs\default\entry-default-signed.hap
"%HDC%" -t <设备序列号> rport tcp:24800 tcp:24800
```

`hdc` 的 `-t` 必须放在子命令前。反向隧道把设备 `24800` 转到本机 `24800`（Flux 服务端端口）；`flux-watchdog.ps1` 会自动补这条隧道，手动命令只用于排查。bundle 名固定 `com.deskflow.ohospoc`。

### 签名的现实约束

`harmony\build-profile.json5` 里已提交一段 `signingConfigs`，`certpath`/`profile`/`storeFile` 是原作者机器的绝对路径 `C:\Users\Administrator\.ohos\config\default_deskflow-harmonyos-main_*.cer/.p7b/.p12`。这些文件**不在仓库里**，换机器就不存在，hvigor 会在签名步骤失败。两条路：

1. **推荐**：DevEco 打开 `harmony` 工程 → File → Project Structure → Signing Configs → 勾选 “Automatically generate signature”（登录华为账号、连接已开开发者模式的真机），DevEco 会把本机签名写回 `build-profile.json5`。
2. 只想编译不签名：删掉 `signingConfigs` 段和 product 里的 `"signingConfig": "default"`，再跑上面的 hvigor 命令；是否产出 unsigned HAP 及文件名**未在本仓库实测**（见 §8）。

不要把证书/密钥库/口令提交进仓库。

## 4. 首次拉源码的一次性准备

在写死的 `ROOT` 下执行（`install-qt.ps1` 只认这个路径）：

```bat
cd /d C:\Users\Administrator\Desktop\Quick\deskflow-lingxi
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\install-qt.ps1
python scripts\fetch-openssl.py
```

- `install-qt.ps1` 调 `python -m aqt install-qt windows desktop 6.8.3 win64_msvc2022_64 -O tools\Qt --archives qtbase qtsvg icu`，日志写 `logs\install-qt.log`。先自行 `pip install aqtinstall`。
- `fetch-openssl.py` 下载 `openssl-3.6.5-hf411b9b_0.conda`（conda-forge win-64），解出 `tools\openssl\Library`。它只接受 Python 3.14+ 的标准库 `compression.zstd`，否则打印 `ERROR: no zstd module`。
- 验证点：`tools\Qt\6.8.3\msvc2022_64\bin\windeployqt.exe` 存在；`tools\openssl\Library\include\openssl\ssl.h` 与 `Library\bin\libcrypto-3-x64.dll` 存在。
- `scripts\build-openssl.cmd` 是另一条路（Perl + nmake，OpenSSL 3.5.4），但它带 `no-shared`，产出静态库，**不能**提供 `package.ps1` 要求的两个运行时 DLL；不要拿它的结果代替 conda 包。

## 5. 常见构建失败 → 症状 → 处置

| 症状（原文） | 原因 | 处置 |
|---|---|---|
| `Unable to query qtpaths`（build 阶段，windeployqt 打印） | `TMP`/`TEMP` 指向不存在或不可写的目录 | 用 `scripts\build.cmd`；或手工 `set TMP=<root>\tmp`、`set TEMP=%TMP%` 后再 `cmake --build` |
| `Could not find the compiler specified in the environment variable RC: 0.` | 当前 cmd 的 `RC` 被污染成 `0`，CMake 把它当资源编译器路径 | 新开一个 cmd，`set RC=` 清空，再跑 `scripts\configure.cmd`；不要手工设 `RC` |
| 中文界面文字乱码 / `C4819` | 源文件是 UTF-8 无 BOM，MSVC 14.44 按系统代码页（CP936）解码；CMake 没有加 `/utf-8` | 含中文字面量的 `.cpp/.h` 必须存成 **UTF-8 with BOM**（参照 `HdcProcess.cpp/.h`） |
| `Unable to locate the Qt Deploy Tool: "windeployqt"` | 配置时 Qt 的 `bin` 不在 `PATH` | 用 `configure.cmd`（它会前置 Qt `bin`），不要裸跑 cmake |
| `Missing file: ...\build\bin\Release\flux.exe  (build the source first...)` | 没 build 就 package | 先跑 §2.2，再跑 §2.3 |
| `Missing file: C:\Program Files\7-Zip\7z.exe` | 没装 7-Zip | 安装 7-Zip 到默认路径，或改 `package.ps1`/`install.ps1` 的 `$SevenZip` |
| `flux.exe --version exit code ... (dist not self-contained?)` | dist 缺 DLL（常见是漏 Qt 插件或 OpenSSL DLL） | 不要用 `cmake --install` 代替 `package.ps1`；检查 dist 里 `libcrypto-3-x64.dll`、`libssl-3-x64.dll`、`plugins\platforms\qwindows.dll` |

另外：`configure.cmd` 里 `%ROOT%\tools\cmake\bin\cmake.exe` 这个探测是死代码（该文件不存在），实际用的是 PATH 上的 cmake 4.4.3；`OpenSSL_*` 四个变量在 configure 日志里会报 unused，OpenSSL 是靠 `CMAKE_PREFIX_PATH` 找到的，属正常。

## 6. 验证构建产物

`scripts\verify-install.ps1` 依次检查：① `settings\Flux.conf` 等 3 秒再读，确认没被 `--version` 启动写坏；② 正在运行的 `flux.exe`/`flux-core.exe`/`flux-daemon.exe`；③ 原版 Deskflow（`C:\Program Files\Deskflow\...`、`%APPDATA%\Deskflow\Deskflow.conf`）未被破坏；④ 安装目录里 exe/core/daemon、`qwindows.dll`、两个 OpenSSL DLL、`README`、`uninstall.cmd`/`.ps1`；⑤ 桌面与开始菜单快捷方式、HKCU 卸载项。全过则打印 `VERIFY_OK=1`。

注意它只看 `%LOCALAPPDATA%\Programs\Flux`；若 `install.ps1` 装到了 `C:\Program Files\Flux`，这个脚本会看不到。

版本输出（本机实测）：

```
> "%LOCALAPPDATA%\Programs\Flux\flux.exe" --version
initial language: zh_CN
Flux: 1.27.0
Copyright (C) 2024-2026 Flux Devs
...

> "%LOCALAPPDATA%\Programs\Flux\flux-core.exe" --version
flux-core.exe v1.27.0, protocol v1.8
```

（上例是 1.27.0 安装；1.27.1 包的对应行是 `Flux: 1.27.1` / `v1.27.1`。`package.ps1` 只校验输出里含 `1.27.1`。）

## 7. CI 现状

当前工作树里**没有** `.github/workflows/build.yml`（已被删除）。仓库历史里那份也不能用：它检查 `csc.exe`、跑**根目录** `build.cmd`、断言产物是根目录的 `Lingxi.exe`（≥100 KB 且内嵌 `dpiAware` manifest）——那是旧 C# WinForms 项目的流水线；本仓库没有根 `build.cmd`、没有 `Lingxi.exe`，真产物是 `build\bin\Release\flux.exe`。它也没装 Qt/OpenSSL、没跑 CMake。结论：**CI 当前不验证本构建，不能用绿灯作为构建通过依据**。

## 8. 未能核实 / 已知不确定

1. `RC: 0.` 这一条来自交接记录，未在本机复现出同样的报错；处置（新 shell、`set RC=`）按 MSVC/CMake 行为给出。
2. 鸿蒙端没有在本机跑过完整 hvigor 构建；`entry-default-signed.hap` 与 `hdc install -r` 是按脚本和工程约定写的，未实测本次源码。
3. 缺签名材料时删掉 `signingConfigs` 是否产出 unsigned HAP、产物叫什么，未实测。
4. 交接材料说 `install-qt.ps1` 会下 `qttools`，实际脚本只有 `qtbase qtsvg icu`；本文按脚本写。
5. 交接材料按 1.27.0 给产物名，当前 `CMakeLists.txt`、`package.ps1`、`install.ps1` 已统一到 **1.27.1**；若最终发布回退版本号，`dist\flux-1.27.1-flux.zip` 需同步改。
6. `scripts\build-openssl.cmd` 的实际产物未跑过；仅从脚本的 `no-shared` 判定它不提供 package 需要的 DLL。
7. `scripts\harmony\build-hap.cmd`/`install-hap.cmd` 中的 `PROJ`、`HAP` 路径是旧树，本文没有改脚本，只把可用命令写在上文。