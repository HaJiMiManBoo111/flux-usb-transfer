# 参与 Flux

## 提 Issue

写清楚三件事，能省掉大半来回：

1. **在哪一端**：Windows 端（版本号见 `flux.exe --version`）还是鸿蒙端（应用版本，或 `hdc shell bm dump -n com.deskflow.ohospoc | grep versionName`）。
2. **怎么连的**：USB 数据线 / 局域网，端口是多少，隧道是谁建的（Flux 守护建的还是手敲 `hdc rport`）。
3. **实际发生了什么**：贴日志。Windows 端在界面右下的「服务器日志」里，文件在安装目录 `settings\`；鸿蒙端 `hdc shell hilog | grep DeskflowPoC`。

## 提 PR

- 一次 PR 只做一件事，别把重命名、格式化、功能修复混在一起。
- 改协议或线格式的 PR 必须说明**两端**怎么改，并且给出交叉验证方法（假服务端脚本或真机日志都可以）。Flux 的协议层是逐字节兼容 Deskflow 上游的，破坏兼容的改动要单独论证。
- 改动过的代码请自己跑一遍构建（见 [docs/BUILD.md](docs/BUILD.md)），并在 PR 描述里写清构建产物大小与验证方式。
- 新增的坑请补进 [docs/PITFALLS.md](docs/PITFALLS.md)，别只写进 PR 描述——PR 会沉，文档不会。

## 代码风格

- C++ 跟仓库现有风格（上游 Deskflow 风格）：4 空格、`m_` 前缀成员、`QString`/`QList` 优先。
- ArkTS 跟 `harmony/entry/src/main/ets` 现有写法，UI 常量集中在文件顶部。
- 中文注释可以，但**源文件编码**要注意：MSVC 需要 UTF-8 BOM 才能正确编译含中文的 C++ 源码；`.cmd`/`.ps1` 见 [docs/PITFALLS.md](docs/PITFALLS.md)。

## 许可

提交即表示同意以本仓库的 GPL-2.0（含 OpenSSL 链接例外）发布你的贡献。