# HanVGamepad 打包与发布文档（Linux 实测版）

本文件遵循通用打包结构规范（源码仓干净、单一上游目录展开、版本号单一真相源、最小备份开箱即用），**仅记录在 HanVGamepad 本机实测通过的事实**；尚未执行真机验证的项目均已明确标注为「待用户实机验证」。

> **注**：当前仅完成并实测 **Linux (`linux-x64`)** 打包链路；Windows / macOS 打包脚本暂未纳入 `打包资源/`。

---

## 一、总览表

| 脚本名 | 产物（统一落 `打包资源/dist/packages/`） | 前置工具链 | 当前验证状态 |
| --- | --- | --- | --- |
| [linux-build.sh](linux-build.sh) | `HanVGamepad-<ver>-linux-x64-portable.tar.gz`（62 MB） | `node` / `npm`、微软官方 `.NET 10 SDK`、`python3`、`tar` | ✅ 已构建并通过含空格路径冒烟（T10） |
| [linux-build.sh](linux-build.sh)（`--rpm`） | `HanVGamepad-<ver>-linux-x64.rpm`（50 MB） | 上述 + `rpmbuild`、`rpm` | ✅ 已构建并通过 `rpm -qip`/`-qpR`/`-qlp` 校验；⏳ Fedora 真机 `sudo dnf install`/手柄/GNOME 验收待用户实机验证（T11） |
| [linux-build.sh](linux-build.sh)（`--deb`） | `HanVGamepad-<ver>-linux-x64.deb`（46 MB） | 上述 + `dpkg-deb` | ✅ 已构建并通过 Podman `ubuntu:24.04` 与 `debian:12` 容器安装/CLI/`ldd`/卸载实测（T12）；⏳ Ubuntu/Debian 桌面 GUI 真机验证待补 |
| [icons/generate-linux-icons.py](icons/generate-linux-icons.py) | `打包资源/icons/hicolor/<13 档>/apps/HanVGamepad.png` | `uv` + `Pillow`（运行期按需拉取） | ✅ 已生成全部 13 档尺寸 |

---

## 二、工具链清单

以下为 2026-12-30 本机（`Fedora Linux 45 (Workstation Edition)`，内核 `7.3.9-300.fc45.x86_64`，宿主机 `glibc 2.44`）实测通过的工具链版本：

| 工具 | 实测版本 | 路径 / 安装方式 | 说明 |
| --- | --- | --- | --- |
| 微软官方 `.NET 10 SDK` | `10.0.405` | `$HOME/.local/share/dotnet-10/dotnet` | **隔离安装**，严禁使用 `sudo dnf install dotnet-sdk-10.0`（见下文红线） |
| Node.js / npm | `v26.15.1` / `11.21.3` | nvm (`~/.nvm/versions/node/v26.15.1/bin/`) | 构建 `web-client/` React + Vite 前端 |
| `rpmbuild` | `RPM 6.1.0` | `/usr/bin/rpmbuild` | 构建 `.rpm`（临时目录全部隔离在 `打包资源/dist/rpmbuild`） |
| `dpkg-deb` | `1.23.11 (amd64)` | `/usr/bin/dpkg-deb` | 非 root 构建 `root:root` 属主 xz 压缩 `.deb` |
| `readelf` / `file` | 系统自带 (`binutils` / `file`) | `/usr/bin/readelf`、`/usr/bin/file` | 自动扫描全量 ELF 的 `GLIBC_*` 符号基线 |
| `python3` / `uv` | `Python 3.15.3` / `uv 0.14.0` | 系统自带 / 用户目录 | 模板渲染、csproj 版本读写、生成 13 档 hicolor 图标 |
| `podman` | `6.2.1` | `/usr/bin/podman` | 容器内实测 `ubuntu:24.04` / `debian:12` 的 `.deb` 依赖、安装与卸载 |

### 微软官方 `.NET 10 SDK` 隔离安装命令

```bash
mkdir -p "$HOME/.local/share/dotnet-10"
curl -fsSL https://dot.net/v1/dotnet-install.sh | bash -s -- --channel 10.0 --install-dir "$HOME/.local/share/dotnet-10"
"$HOME/.local/share/dotnet-10/dotnet" --info
```

- `linux-build.sh` 会按 `$DOTNET_ROOT` → `PATH` → `$HOME/.local/share/dotnet-10/dotnet` → `$HOME/.dotnet/dotnet` 顺序自动探测 `.NET 10`，无需全局污染 `/usr`。
- **严禁使用 Fedora 仓库源的 source-built `dotnet-sdk-10.0`**：Fedora 45 源构建的运行时原生库会链接到宿主机 `GLIBC_2.40+` 符号，导致自包含产物在 Ubuntu 24.04（glibc 2.39）或 Debian 12（glibc 2.36）无法启动。

---

## 三、构建入口与常用命令

统一入口：`./打包资源/linux-build.sh`（支持**双模式**：在交互终端无参数运行进入配置向导并展示确认面板；传入任意参数自动进入非交互 CI 模式）。

### 1. 常用构建命令

```bash
# 全量清理并产出三件套（.tar.gz + .rpm + .deb）—— 本机实测通过
./打包资源/linux-build.sh --clean --rpm --deb

# 交互式向导模式（逐项询问版本、清理、是否出 RPM/DEB）
./打包资源/linux-build.sh

# 升级版本号后全量出包（先写回两个 .csproj 并复读校验，再编译打包）
./打包资源/linux-build.sh --version 1.1.0 --clean --rpm --deb

# 仅修改打包元数据/依赖后，复用已有前端与 dotnet publish 产物快速重新出 RPM 与 DEB
./打包资源/linux-build.sh --skip-web --skip-publish --rpm --deb --no-portable

# 保留 .pdb 调试符号（默认构建会自动剥离并反向校验无 .pdb 残留）
./打包资源/linux-build.sh --clean --include-symbols --rpm --deb

# 从 app-512.png 重新生成 13 档 hicolor PNG 图标（不污染系统 Python）
uv run --with pillow python 打包资源/icons/generate-linux-icons.py
```

### 2. 本次实测产物清单（版本 `1.0.0`，构建日期 `2026-12-30`）

| 产物文件名 | 大小 | SHA-256 |
| --- | --- | --- |
| `打包资源/dist/packages/HanVGamepad-1.0.0-linux-x64-portable.tar.gz` | 62 MB | `7a335d5aa367fdc933b1fe01ca83a1ad0917a04bc49de45a6efc94e38d094baf` |
| `打包资源/dist/packages/HanVGamepad-1.0.0-linux-x64.rpm` | 50 MB | `52cc12f53cf17e02c5fd82fc43d328a8d9611d36e6b7e10a4d34d33e07020c9c` |
| `打包资源/dist/packages/HanVGamepad-1.0.0-linux-x64.deb` | 46 MB | `9b1db07a709eb0dd48ab6c2e84d1ee15f203212daf0ec3e8fb53b02ba3c8a81b` |

---

## 四、工程契约

### 1. 产物形态与单一上游（目录展开 + 同目录共享 `.NET 10` 运行时）
- **拒绝单文件自解压**：固定 `PublishSingleFile=false`、`IncludeNativeLibrariesForSelfExtract=false`、`PublishTrimmed=false`、`PublishReadyToRun=false`，避免 `/tmp/.net/` 运行期解包与权限/杀软问题。
- **单一上游**：所有构建先汇总到 `打包资源/dist/linux-x64/HanVGamepad/`，再由此同一目录派生 `.tar.gz`、`.rpm`、`.deb`，三端内容完全一致。
- **Desktop 与 CLI 共享同一份 `.NET 10` 运行时**：
  - `linux-build.sh` 先将 `HanVGamepad.Desktop.csproj` 发布到 `打包资源/dist/linux-x64/HanVGamepad/`，再将 `HanVGamepad.Cli.csproj` 发布到**同一目录**。
  - 目录内并存 `HanVGamepad.Desktop`（配 `HanVGamepad.Desktop.deps.json` / `.runtimeconfig.json`）与 `hanvgamepad`（配 `hanvgamepad.deps.json` / `.runtimeconfig.json`），共享全部 357 个 `.dll`、原生 `.so` 与 `wwwroot/`，无双份运行时体积膨胀。
  - **已实测确认无冲突**：同目录下分别执行 `./hanvgamepad --help`、`./hanvgamepad driver status` 与 `./HanVGamepad.Desktop` 均正常启动，无 `.deps.json` 或程序集加载冲突。

### 2. 版本号单一真相源（SSOT）
- **唯一源**：`src/desktop/HanVGamepad.Desktop.csproj` 与 `src/cli/HanVGamepad.Cli.csproj` 中的 `<Version>`（三段 `x.y.z`，并自动同步 `<AssemblyVersion>` / `<FileVersion>` 为四段 `x.y.z.0`）。
- **先写回再编译**：传入 `--version` 时，脚本先就地改写两个 `.csproj` 并复读校验一致后再执行 `dotnet publish`，随后将同一版本号与构建日期注入 `io.github.lanzeweie.hanvgamepad.metainfo.xml`、RPM `.spec`、DEB `control` 与产物文件名。
- **复用保护**：同时传入 `--version` 与 `--skip-publish` 且目标版本与 `.csproj` 当前版本不一致时，脚本立即报错退出。

### 3. 运行时数据与安装目录严格分离
- 应用配置与日志统一写入用户目录（`~/.config/HanVGamepad/`），安装目录 `/opt/HanVGamepad/` 及便携解压目录运行期完全只读。
- 实测便携包在 `/tmp/HanVGamepad Test/HanVGamepad/` 运行 CLI 与 Desktop 后，目录文件总数前后一致（均为 `408` 个），无任何运行态文件落入安装目录。
- 组装目录反向检查强制禁止 `settings.json`、`layouts.json`、`server.log`、`*.pid` 以及（默认模式下的）`*.pdb` 混入发布包。

### 4. RPM / DEB 统一安装布局与桌面集成契约
```text
/opt/HanVGamepad/                                               # 完整目录展开产物（GUI + CLI + wwwroot + 共享 .NET 10）
/usr/bin/HanVGamepad                                            # exec /opt/HanVGamepad/HanVGamepad.Desktop "$@"
/usr/bin/hanvgamepad                                            # exec /opt/HanVGamepad/hanvgamepad "$@"
/usr/share/applications/hanvgamepad.desktop                     # StartupWMClass=HanVGamepad, Icon=HanVGamepad
/usr/share/metainfo/io.github.lanzeweie.hanvgamepad.metainfo.xml # AppStream 元数据（GNOME 软件中心识别）
/usr/share/icons/hicolor/<13 档>/apps/HanVGamepad.png           # 16..512 全套 13 档尺寸
/usr/lib/udev/rules.d/60-hanvgamepad.rules                      # TAG+="uaccess", GROUP="input", MODE="0660"
/usr/lib/modules-load.d/hanvgamepad.conf                        # 开机自动加载 uinput
/usr/share/licenses/hanvgamepad/{LICENSE,LICENSE-ORIGINAL}      # 许可声明
```
- **窗口归组**：`src/desktop/Program.cs` 显式声明 `X11PlatformOptions { WmClass = "HanVGamepad" }`，与 `.desktop` 的 `StartupWMClass=HanVGamepad` 对齐。
- **uinput 权限立即生效**：udev 规则使用 `60-hanvgamepad.rules`（编号 `< 70`，排在 `73-seat-late.rules` 之前），确保 `TAG+="uaccess"` 被 seat 规则正确应用；安装脚本精确触发 `udevadm trigger --subsystem-match=misc --sysname-match=uinput`。
- **防呆清理**：`linux-build.sh` 内 `safe_rm_rf` 在删除前通过 `realpath` 校验目标严格位于 `打包资源/dist/` 且路径链无符号链接。
- **构建工具与运行依赖分离**：`rpmbuild`、`dpkg-deb`、`.NET SDK`、`node` 绝不写入 RPM `Requires` 或 DEB `Depends`；RPM 关闭 `AutoReqProv` 并显式声明运行时依赖，防止扫描自包含 `.so` 注入错误依赖。

### 5. 实测 `GLIBC_*` 基线与最低发行版对照
对 `打包资源/dist/linux-x64/HanVGamepad/` 内全部 **19 个 ELF 可执行文件与 `.so`** 执行 `readelf -V` 全量扫描，实测结果如下：

- **实测最高 `GLIBC_*` 符号版本**：**`GLIBC_2.27`**（触发文件：`libclrgcexp.so`、`libclrjit.so`、`libcoreclr.so`）
- **图形与字体原生库**：`libSkiaSharp.so` 最高仅要求 `GLIBC_2.17`
- **无 `GLIBC_2.40+` 污染**：确认未混入 Fedora 45 宿主机的 glibc 2.44 符号

| 分发形态 | 决定基线的约束 | 支持的最低发行版 | 当前验证情况 |
| --- | --- | --- | --- |
| 便携包 `.tar.gz` | ELF `GLIBC_2.27` + `.NET 10` 运行时系统库（OpenSSL 3 / ICU / X11 / OpenGL） | Ubuntu 22.04+ / Debian 12+ / Fedora 38+（纯 glibc ABI 可低至 Ubuntu 20.04 / Debian 11，但需 OpenSSL/ICU 匹配） | ✅ Fedora 45 含空格路径冒烟通过 |
| `.deb` 安装包 | DEB `Depends`（`libssl3t64 \| libssl3`、`libicu76 \| libicu74 \| libicu72 \| libicu70` 等）+ `GLIBC_2.27` | **Ubuntu 22.04+ / Debian 12+** | ✅ Podman `ubuntu:24.04` (glibc 2.39) & `debian:12` (glibc 2.36) 容器安装/CLI/`ldd`/卸载全通过 |
| `.rpm` 安装包 | RPM `Requires`（`openssl-libs`、`libicu`、`mesa-libGL`、`systemd-udev` 等）+ `GLIBC_2.27` | **Fedora 38+ / RHEL 9 系兼容发行版** | ✅ 包构建与元数据校验通过；⏳ Fedora 45 真机安装/卸载待用户实机验证 |

### 6. 仓库卫生与最小备份
- `.gitignore` 已过滤全部构建生成物（`dist/`、`打包资源/dist/`、`打包资源/MSIX/build-msix/`、`src/desktop/wwwroot/`、`bin/`、`obj/`、`__pycache__/`）以及本地规划/图谱目录（`linux-doc/`、`.codegraph`）。
- 按项目约定，`打包资源/` 下的打包素材、图标源、元数据模板与构建脚本随仓库版本管理，所有构建产物全部过滤不入库。
- **最小备份**：保留 `打包资源/` 下除 `dist/` 外的全部文件（脚本、`linux/`、`icons/`、`PACKAGING.md`）即可在新环境一键复现完整构建。

---

## 五、踩坑台账

| 症状 | 原因 | 处理 |
| --- | --- | --- |
| Fedora 45 上直接装系统源 `dotnet-sdk-10.0` 编译，产物无法在 Ubuntu/Debian 运行 | Fedora source-built .NET 运行时会链接宿主机高版本 `GLIBC_2.40+` 符号 | 使用微软官方安装脚本隔离安装到 `$HOME/.local/share/dotnet-10`，实测最高符号压至 `GLIBC_2.27` |
| 安装 udev 规则后普通用户仍无法读写 `/dev/uinput`，必须手动加 `input` 组并注销重登 | 原规则文件名为 `99-hanvgamepad.rules`，排在 `73-seat-late.rules` 之后导致 `TAG+="uaccess"` 不生效 | 改为 `60-hanvgamepad.rules`（安装到 `/usr/lib/udev/rules.d/`，便携脚本写入 `/etc/udev/rules.d/`），并精确执行 `udevadm trigger --subsystem-match=misc --sysname-match=uinput` |
| Linux 下 Xbox 手柄 Back (Select) 键在游戏/Steam 中无响应或误识别 | `LinuxNative.BTN_SELECT` 原值误写为 `0x132`（`BTN_C`） | 修正为 `linux/input-event-codes.h` 标准值 `0x13A` |
| Linux 下左/右摇杆上下方向与游戏相反 | 前端按 XInput（上正下负）发送，Linux evdev `xpad` 约定上负下正 | `UinputVirtualPad` 写入 `ABS_Y` / `ABS_RY` 时经 `InvertAxisY` 取反，并对 `short.MinValue`（`-32768`）钳位至 `short.MaxValue`（`32767`）防溢出 |
| 原生 Fedora GNOME（无 AppIndicator 托盘扩展）点击主窗 `×` 后窗口消失且进程后台挂死找不回 | 关闭逻辑无条件 `Hide()` 到托盘，但会话中无 StatusNotifierWatcher 托盘宿主 | 检测 DBus `org.kde.StatusNotifierWatcher`；无托盘宿主时点 `×` 走正常退出，同时用 Unix Domain Socket (`$XDG_RUNTIME_DIR/hanvgamepad-desktop.sock`) 实现单实例唤起置前 |
| 桌面端二维码默认选中 `docker0`/`podman0`/`virbr0` 虚拟网段，手机扫码连不上 | `NetworkHelper` 未按 Linux 接口类型过滤容器/虚拟网桥并区分 Wi-Fi | Linux 分支过滤虚拟网桥接口，通过 `/sys/class/net/<if>/wireless` 与 `wl*` 识别 Wi-Fi，并按「有默认 IPv4 网关 → Wi-Fi → 有线 → 其他」排序 |
| 同一个 `.deb` 同时面向 Debian 12 与 Ubuntu 24.04 时 `libssl3`/`libicu` 包名不一致 | Ubuntu 24.04 引入 64 位 `time_t` 迁移（`libssl3t64`），且各版本 ICU 主版本号不同 | DEB `Depends` 使用替代依赖 `libssl3t64 \| libssl3` 与 `libicu76 \| libicu74 \| libicu72 \| libicu70`，已在 `ubuntu:24.04` 与 `debian:12` 双容器实测通过 |
| 本机开本地代理（如 `127.0.0.1:7890`）时，Podman 默认网络命名空间内 `apt-get update` 报 `Connection refused` | 容器继承了宿主机的 `http_proxy=127.0.0.1:7890`，但容器内 `127.0.0.1` 指向容器自身 | 执行 `podman run` 验包时加 `--network=host`（并在 Fedora SELinux 下对只读挂载加 `--security-opt label=disable` 避免修改宿主机文件标签） |
| RPM 构建时自动扫描自包含 `.NET` 原生 `.so` 可能注入跨发行版错误依赖 | `rpmbuild` 默认 `AutoReqProv` 会抓取 `/opt/HanVGamepad/*.so` 的私有依赖 | `.spec.in` 显式关闭 `AutoReqProv: no` 与 `__find_provides`/`__find_requires`，手动维护运行时 `Requires` 清单 |

---

## 六、出包后验证清单

### 已在本机实测通过（2026-12-30）

- [x] **构建期自动校验**：版本号（`1.0.0`）五处一致；目录展开形态（357 个 DLL，无单文件自解压）；`wwwroot/index.html`、`LICENSE`、`LICENSE-ORIGINAL`、`README.md` 齐全；零脏文件（无 `settings.json`/`layouts.json`/`server.log`/`*.pid`/`*.pdb`）。
- [x] **同目录共享运行时校验**：`打包资源/dist/linux-x64/HanVGamepad/` 下 `./hanvgamepad --help`、`./hanvgamepad driver status` 与 `./HanVGamepad.Desktop` 均正常启动无冲突。
- [x] **GLIBC 基线扫描**：全量 19 个 ELF 实测最高 `GLIBC_2.27`，零 `GLIBC_2.40+` 符号。
- [x] **便携包空格路径冒烟（T10）**：解压至 `/tmp/HanVGamepad Test/`，确认可执行位、前端资源、许可证齐全、零脏文件、`./hanvgamepad --help` / `driver status` / `./HanVGamepad.Desktop` 均正常且安装目录零写入，测后已清理。
- [x] **RPM 元数据与清单校验**：`rpm -qip`、`rpm -qpR`、`rpm -qlp` 均符合布局与运行时依赖预期（无构建工具混入）。
- [x] **DEB 容器实装验证（T12）**：
  - `podman` + `ubuntu:24.04`（`Ubuntu 24.04.5 LTS`，glibc 2.39）：`apt-get install -y` 全部依赖满足、`postinst` 零报错、13 档图标与 udev 规则就位、`/usr/bin/hanvgamepad --help` 与 `driver status` 退出码 `0`、`ldd` 校验 `HanVGamepad.Desktop`/`hanvgamepad`/`libSkiaSharp.so` 零缺库、`apt-get remove -y hanvgamepad` 卸载干净。
  - `podman` + `debian:12`（`Debian GNU/Linux 12 bookworm`，glibc 2.36）：以上全部检查项同样退出码 `0` 通过。

### 待用户实机验证（涉及 `sudo` / 桌面交互 / 真机手柄）

- [ ] **⏳ T11 · Fedora 45 真机 RPM 安装与卸载**：执行 `sudo dnf install ./打包资源/dist/packages/HanVGamepad-1.0.0-linux-x64.rpm`，验证 `/dev/uinput` ACL 权限立即生效（不注销不重启）、测试后执行 `sudo dnf remove hanvgamepad` 确认 `/opt/HanVGamepad` 清理干净且 `~/.config/HanVGamepad` 保留。
- [ ] **⏳ T11 · GNOME 桌面集成与单实例/无托盘验收**：验证应用菜单清晰图标、Dock 单图标归组（无双图标/无齿轮）、GNOME「软件」已安装页可见正确版本与日期、二次启动唤起原窗口置前、无托盘扩展下点 `×` 正常退出不藏入黑洞。
- [ ] **⏳ T11 · 虚拟手柄与手机局域网联调**：开启防火墙放行 `5000/tcp` 后手机扫码连接，在 `evtest` / Steam 控制器测试页重点回归 **Back (`BTN_SELECT 0x13a`)** 与 **左/右摇杆 Y 轴方向（上负下正）**，并测试多槽位增减与真实局域网 IP 二维码识别。
- [ ] **⏳ Ubuntu / Debian 桌面真机或 VM GUI 验证**：容器内已完成 `ldd` 与 CLI 验证，桌面窗口渲染、中/英/阿字体与托盘交互待在有图形界面的 Ubuntu 24.04 / Debian 12~13 实机上抽测。

---

## 七、目录清单

```text
打包资源/
├── PACKAGING.md                                      # 本打包文档（工具链、命令、契约、台账、验包清单）
├── linux-build.sh                                    # Linux 统一构建入口（前端 + 共享 .NET 10 + 三件套出包）
├── icons/
│   ├── app-512.png                                   # 唯一高分辨率图标源（来自 web-client/public/iconWeb.png）
│   ├── generate-linux-icons.py                       # 从 app-512.png 生成 13 档 hicolor PNG 的脚本
│   └── hicolor/<16..512>/apps/HanVGamepad.png        # 13 档标准桌面图标，供 RPM/DEB 与便携包消费
├── linux/
│   ├── hanvgamepad.desktop                           # Desktop Entry（StartupWMClass=HanVGamepad），供 RPM/DEB 消费
│   ├── io.github.lanzeweie.hanvgamepad.metainfo.xml  # AppStream 模板（含 @VERSION@/@DATE@），供 linux-build.sh 渲染
│   ├── 60-hanvgamepad.rules                          # uinput udev 规则（uaccess + input 组），供 RPM/DEB/便携包消费
│   ├── hanvgamepad.conf                              # modules-load.d 配置（开机加载 uinput），供 RPM/DEB/便携包消费
│   ├── setup-uinput.sh                               # 便携包用户手动配置/卸载 uinput 权限脚本（支持 --remove）
│   ├── hanvgamepad.service                           # 无头服务端可选 systemd 参考单元（随包放 share/linux/）
│   ├── hanvgamepad-firewalld.xml                     # 可选 firewalld 服务定义参考（TCP 5000，随包放 share/linux/）
│   └── rpm/
│       └── hanvgamepad.spec.in                       # RPM spec 模板，由 linux-build.sh 注入变量后交 rpmbuild 构建
└── dist/                                             # [生成物/已被 .gitignore 忽略/不备份]
    ├── linux-x64/HanVGamepad/                        # 单一上游组装目录（GUI + CLI 共享运行时）
    ├── rpmbuild/                                     # rpmbuild 隔离工作区
    ├── debbuild/                                     # dpkg-deb 隔离工作区
    └── packages/                                     # 最终三件套唯一输出目录（.tar.gz / .rpm / .deb）
```
