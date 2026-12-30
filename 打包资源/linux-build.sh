#!/usr/bin/env bash
set -euo pipefail

# HanVGamepad Linux 统一打包入口（与 打包资源/PACKAGING.md 规范对齐）
# 单一上游目录：打包资源/dist/<rid>/HanVGamepad/
# 最终产物目录：打包资源/dist/packages/

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
PACKAGING_DIR="$SCRIPT_DIR"
DIST_DIR="$PACKAGING_DIR/dist"
PACKAGES_DIR="$DIST_DIR/packages"

DESKTOP_CSPROJ="$ROOT_DIR/src/desktop/HanVGamepad.Desktop.csproj"
CLI_CSPROJ="$ROOT_DIR/src/cli/HanVGamepad.Cli.csproj"
WEB_DIR="$ROOT_DIR/web-client"
WWWROOT_DIR="$ROOT_DIR/src/desktop/wwwroot"
LINUX_ASSETS_DIR="$PACKAGING_DIR/linux"
ICONS_HICOLOR_DIR="$PACKAGING_DIR/icons/hicolor"

ICON_SIZES=(16 22 24 32 36 48 64 72 96 128 192 256 512)
BUILD_DATE="$(date +%Y-%m-%d)"

# 默认参数
VERSION_ARG=""
DO_CLEAN=0
SKIP_WEB=0
SKIP_PUBLISH=0
DO_PORTABLE=1
DO_RPM=0
DO_DEB=0
RID="linux-x64"
INCLUDE_SYMBOLS=0
INTERACTIVE=0

# 检测到的工具链
DOTNET_BIN=""

log() {
    printf '[linux-build] %s\n' "$*"
}

warn() {
    printf '[linux-build] 警告: %s\n' "$*" >&2
}

die() {
    printf '[linux-build] 错误: %s\n' "$*" >&2
    exit 1
}

usage() {
    cat <<'EOF'
用法: ./打包资源/linux-build.sh [选项]

使用单一共享的 .NET 10 运行时上游目录（打包资源/dist/<rid>/HanVGamepad/）构建
HanVGamepad Linux 版，并在 打包资源/dist/packages/ 下生成便携版 tar.gz、RPM
和/或 DEB 安装包。

在交互式终端中无参数运行时将启动交互式配置向导；传入任意参数则自动进入
非交互式构建（CI 模式）。

选项:
  --version <x.y.z>   构建前将版本号写回 Desktop 与 Cli 的 .csproj（单一真相源）。
                      若与 --skip-publish 同用且与当前版本不一致，将立即报错退出。
  --clean             构建前安全清理 打包资源/dist/ 目录。
  --skip-web          跳过前端 web-client 构建，直接复用 src/desktop/wwwroot。
  --skip-publish      跳过 dotnet publish，直接复用 打包资源/dist/<rid>/HanVGamepad/。
  --no-portable       跳过生成便携版 .tar.gz 压缩包。
  --rpm               使用 rpmbuild 构建 .rpm 安装包。
  --deb               使用 dpkg-deb 构建 .deb 安装包。
  --rid <rid>         目标运行时标识：linux-x64（默认）或 linux-arm64。
  --include-symbols   在输出产物中保留 .pdb 调试符号文件。
  -h, --help          显示此帮助信息并退出。

示例:
  ./打包资源/linux-build.sh
  ./打包资源/linux-build.sh --clean --rpm --deb
  ./打包资源/linux-build.sh --version 1.1.0 --rpm --deb
  ./打包资源/linux-build.sh --skip-web --skip-publish --rpm --deb --no-portable
EOF
}

parse_args() {
    if [ "$#" -eq 0 ] && [ -t 0 ]; then
        INTERACTIVE=1
        return
    fi

    while [ "$#" -gt 0 ]; do
        case "$1" in
            --version)
                [ "$#" -ge 2 ] || die "--version 需要提供一个参数（例如 1.2.0）"
                VERSION_ARG="$2"
                shift
                ;;
            --clean)
                DO_CLEAN=1
                ;;
            --skip-web)
                SKIP_WEB=1
                ;;
            --skip-publish)
                SKIP_PUBLISH=1
                ;;
            --no-portable)
                DO_PORTABLE=0
                ;;
            --rpm)
                DO_RPM=1
                ;;
            --deb)
                DO_DEB=1
                ;;
            --rid)
                [ "$#" -ge 2 ] || die "--rid 需要提供一个参数（linux-x64 或 linux-arm64）"
                RID="$2"
                shift
                ;;
            --include-symbols)
                INCLUDE_SYMBOLS=1
                ;;
            -h|--help)
                usage
                exit 0
                ;;
            *)
                die "未知选项: $1（可使用 --help 查看帮助）"
                ;;
        esac
        shift
    done
}

validate_rid() {
    case "$RID" in
        linux-x64|linux-arm64) ;;
        *) die "不支持的 --rid '$RID'，仅支持 'linux-x64' 或 'linux-arm64'。" ;;
    esac
}

validate_version_format() {
    local v="$1"
    if [[ ! "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        die "版本号格式无效：'$v'。期望三段式语义化版本号，例如 1.0.0。"
    fi
}

read_csproj_tag() {
    local csproj="$1"
    local tag="$2"
    python3 - "$csproj" "$tag" <<'PYEOF'
import re, sys
path, tag = sys.argv[1], sys.argv[2]
with open(path, "r", encoding="utf-8-sig") as f:
    text = f.read()
m = re.search(rf"<{tag}>\s*([^<\s]+)\s*</{tag}>", text)
print(m.group(1) if m else "")
PYEOF
}

write_csproj_version() {
    local csproj="$1"
    local ver3="$2"
    local ver4="${ver3}.0"

    python3 - "$csproj" "$ver3" "$ver4" <<'PYEOF'
import re, sys

path, ver3, ver4 = sys.argv[1], sys.argv[2], sys.argv[3]
with open(path, "r", encoding="utf-8") as f:
    raw = f.read()

has_bom = raw.startswith("\ufeff")
content = raw[1:] if has_bom else raw
newline = "\r\n" if "\r\n" in content else "\n"

def set_or_insert(text: str, tag: str, value: str, anchor: str = "Version") -> str:
    pattern = re.compile(rf"(<{tag}>)([^<]*)(</{tag}>)")
    if pattern.search(text):
        return pattern.sub(rf"\g<1>{value}\g<3>", text, count=1)
    anchor_pat = re.compile(rf"^([ \t]*)<{anchor}>[^<]*</{anchor}>", re.MULTILINE)
    m = anchor_pat.search(text)
    if m:
        indent = m.group(1)
        insert = f"{m.group(0)}{newline}{indent}<{tag}>{value}</{tag}>"
        return text[:m.start()] + insert + text[m.end():]
    pg_pat = re.compile(r"([ \t]*)<PropertyGroup>")
    m = pg_pat.search(text)
    if m:
        indent = m.group(1) + "  "
        insert = f"{m.group(0)}{newline}{indent}<{tag}>{value}</{tag}>"
        return text[:m.start()] + insert + text[m.end():]
    raise RuntimeError(f"Could not find <PropertyGroup> or <{anchor}> in {path}")

content = set_or_insert(content, "Version", ver3, "PropertyGroup")
content = set_or_insert(content, "AssemblyVersion", ver4, "Version")
content = set_or_insert(content, "FileVersion", ver4, "AssemblyVersion")

with open(path, "w", encoding="utf-8", newline="") as f:
    f.write(("\ufeff" if has_bom else "") + content)
PYEOF

    # 复读并校验写回结果
    local rv ra rf
    rv="$(read_csproj_tag "$csproj" "Version")"
    ra="$(read_csproj_tag "$csproj" "AssemblyVersion")"
    rf="$(read_csproj_tag "$csproj" "FileVersion")"
    if [ "$rv" != "$ver3" ] || [ "$ra" != "$ver4" ] || [ "$rf" != "$ver4" ]; then
        die "$csproj 版本号写回校验失败（读取到 Version='$rv', AssemblyVersion='$ra', FileVersion='$rf'）"
    fi
}

prompt_yn() {
    local prompt="$1"
    local default="$2" # y 或 n
    local reply=""
    if [ "$default" = "y" ]; then
        read -r -p "$prompt [Y/n]: " reply
        reply="${reply:-y}"
    else
        read -r -p "$prompt [y/N]: " reply
        reply="${reply:-n}"
    fi
    case "$reply" in
        [Yy]*) return 0 ;;
        *) return 1 ;;
    esac
}

run_interactive_wizard() {
    local current_ver
    current_ver="$(read_csproj_tag "$DESKTOP_CSPROJ" "Version")"
    [ -n "$current_ver" ] || die "无法从 $DESKTOP_CSPROJ 读取 <Version>"

    printf '\n=== HanVGamepad Linux 构建向导 ===\n'
    printf '当前单一真相源 (SSOT) 版本：%s\n\n' "$current_ver"

    local input_ver=""
    read -r -p "目标版本号（直接回车保持 $current_ver）: " input_ver
    if [ -n "$input_ver" ]; then
        validate_version_format "$input_ver"
        VERSION_ARG="$input_ver"
    fi

    if prompt_yn "构建前是否清理 打包资源/dist/ 目录?" "n"; then
        DO_CLEAN=1
    fi
    if prompt_yn "是否重新构建 web-client 前端?" "y"; then
        SKIP_WEB=0
    else
        SKIP_WEB=1
    fi
    if prompt_yn "是否执行 dotnet publish（GUI + CLI 共享运行时）?" "y"; then
        SKIP_PUBLISH=0
    else
        SKIP_PUBLISH=1
    fi
    if prompt_yn "是否生成便携版 .tar.gz?" "y"; then
        DO_PORTABLE=1
    else
        DO_PORTABLE=0
    fi
    if prompt_yn "是否生成 .rpm 安装包?" "y"; then
        DO_RPM=1
    else
        DO_RPM=0
    fi
    if prompt_yn "是否生成 .deb 安装包?" "y"; then
        DO_DEB=1
    else
        DO_DEB=0
    fi

    printf '\n%s\n' '--- 构建配置摘要 ---'
    printf '  目标版本:        %s\n' "${VERSION_ARG:-$current_ver}"
    printf '  目标架构 (RID):  %s\n' "$RID"
    printf '  清理 dist/:      %s\n' "$([ "$DO_CLEAN" -eq 1 ] && echo 是 || echo 否)"
    printf '  构建前端:        %s\n' "$([ "$SKIP_WEB" -eq 0 ] && echo 是 || echo 跳过)"
    printf '  dotnet publish:  %s\n' "$([ "$SKIP_PUBLISH" -eq 0 ] && echo 是 || echo 跳过)"
    printf '  便携版 tar.gz:   %s\n' "$([ "$DO_PORTABLE" -eq 1 ] && echo 是 || echo 否)"
    printf '  RPM 安装包:      %s\n' "$([ "$DO_RPM" -eq 1 ] && echo 是 || echo 否)"
    printf '  DEB 安装包:      %s\n' "$([ "$DO_DEB" -eq 1 ] && echo 是 || echo 否)"
    printf '  保留调试符号:    %s\n' "$([ "$INCLUDE_SYMBOLS" -eq 1 ] && echo 是 || echo 否)"
    printf '%s\n' '--------------------'

    if ! prompt_yn "确认开始构建?" "y"; then
        log "用户已取消构建。"
        exit 0
    fi
}

# 安全防呆：仅允许删除严格位于 打包资源/dist 内的路径（或在显式允许时删除 dist 本身）。
safe_rm_rf() {
    local target="$1"
    local allow_dist_root="${2:-0}"

    [ -n "$target" ] || die "safe_rm_rf: 目标路径为空"
    [ "$target" != "/" ] || die "safe_rm_rf: 拒绝删除根目录 /"
    [ ! -L "$target" ] || die "safe_rm_rf: 拒绝删除符号链接: $target"

    local dist_real target_real
    dist_real="$(realpath -m "$DIST_DIR")"
    target_real="$(realpath -m "$target")"

    if [ "$allow_dist_root" -eq 1 ] && [ "$target_real" = "$dist_real" ]; then
        if [ -e "$target" ]; then
            rm -rf -- "$target_real"
        fi
        return
    fi

    case "$target_real" in
        "$dist_real"/*)
            # 确保 dist_real 与 target_real 之间没有任何符号链接组件
            local check="$target_real"
            while [ "$check" != "$dist_real" ] && [ "$check" != "/" ]; do
                if [ -L "$check" ]; then
                    die "safe_rm_rf: 路径中包含符号链接，拒绝删除: $check"
                fi
                check="$(dirname "$check")"
            done
            if [ -e "$target_real" ]; then
                rm -rf -- "$target_real"
            fi
            ;;
        *)
            die "safe_rm_rf: 拒绝删除超出 $dist_real 范围的路径: $target_real"
            ;;
    esac
}

detect_dotnet() {
    local candidates=()
    if [ -n "${DOTNET_ROOT:-}" ]; then
        candidates+=("$DOTNET_ROOT/dotnet")
    fi
    if command -v dotnet >/dev/null 2>&1; then
        candidates+=("$(command -v dotnet)")
    fi
    candidates+=("$HOME/.local/share/dotnet-10/dotnet")
    candidates+=("$HOME/.dotnet/dotnet")

    local cand ver
    for cand in "${candidates[@]}"; do
        if [ -x "$cand" ]; then
            ver="$("$cand" --version 2>/dev/null || true)"
            if [[ "$ver" == 10.* ]]; then
                DOTNET_BIN="$cand"
                export DOTNET_ROOT="$(dirname "$cand")"
                export PATH="$DOTNET_ROOT:$PATH"
                log "使用 .NET SDK $ver（路径: $DOTNET_BIN）"
                return 0
            fi
        fi
    done

    cat >&2 <<'EOF'
[linux-build] 错误: 未检测到微软官方 .NET 10 SDK。
请使用以下命令将其隔离安装到用户目录（避免 Fedora 源码编译版引发的 glibc 兼容问题）：

  mkdir -p "$HOME/.local/share/dotnet-10"
  curl -fsSL https://dot.net/v1/dotnet-install.sh | bash -s -- --channel 10.0 --install-dir "$HOME/.local/share/dotnet-10"

安装完成后重新运行本脚本。
EOF
    exit 1
}

detect_toolchains() {
    if [ "$SKIP_WEB" -eq 0 ]; then
        command -v node >/dev/null 2>&1 || die "构建 web-client 需要 node（或传入 --skip-web 跳过）"
        command -v npm >/dev/null 2>&1 || die "构建 web-client 需要 npm（或传入 --skip-web 跳过）"
        log "使用 node $(node --version)、npm $(npm --version)"
    fi

    if [ "$SKIP_PUBLISH" -eq 0 ]; then
        detect_dotnet
    fi

    if [ "$DO_RPM" -eq 1 ]; then
        if ! command -v rpmbuild >/dev/null 2>&1; then
            if [ -x "$HOME/.local/share/rpmbuild/usr/bin/rpmbuild" ]; then
                export PATH="$HOME/.local/share/rpmbuild/usr/bin:$PATH"
            else
                die "未找到 rpmbuild，请安装 rpm-build 或将其解压至隔离目录。"
            fi
        fi
        log "使用 rpmbuild：$(command -v rpmbuild)"
    fi

    if [ "$DO_DEB" -eq 1 ]; then
        if ! command -v dpkg-deb >/dev/null 2>&1; then
            if [ -x "$HOME/.local/share/dpkg/usr/bin/dpkg-deb" ]; then
                export PATH="$HOME/.local/share/dpkg/usr/bin:$PATH"
            else
                die "未找到 dpkg-deb，请安装 dpkg 或将其解压至隔离目录。"
            fi
        fi
        log "使用 dpkg-deb：$(command -v dpkg-deb)"
    fi

    command -v python3 >/dev/null 2>&1 || die "缺少依赖工具：python3"
    command -v realpath >/dev/null 2>&1 || die "缺少依赖工具：realpath"
}

resolve_version() {
    [ -f "$DESKTOP_CSPROJ" ] || die "缺少文件: $DESKTOP_CSPROJ"
    [ -f "$CLI_CSPROJ" ] || die "缺少文件: $CLI_CSPROJ"

    local current_ver
    current_ver="$(read_csproj_tag "$DESKTOP_CSPROJ" "Version")"
    [ -n "$current_ver" ] || die "无法从 $DESKTOP_CSPROJ 读取 <Version>"

    if [ -n "$VERSION_ARG" ]; then
        validate_version_format "$VERSION_ARG"
        if [ "$SKIP_PUBLISH" -eq 1 ] && [ "$VERSION_ARG" != "$current_ver" ]; then
            die "--version '$VERSION_ARG' 与 $DESKTOP_CSPROJ 当前单一真相源版本 '$current_ver' 不一致，且已指定 --skip-publish。"
        fi
        if [ "$SKIP_PUBLISH" -eq 0 ]; then
            log "正在将单一真相源版本号更新为 $VERSION_ARG（四段式: ${VERSION_ARG}.0）..."
            write_csproj_version "$DESKTOP_CSPROJ" "$VERSION_ARG"
            write_csproj_version "$CLI_CSPROJ" "$VERSION_ARG"
        fi
        APP_VERSION="$VERSION_ARG"
    else
        APP_VERSION="$current_ver"
    fi

    log "已确定构建版本：$APP_VERSION（构建日期：$BUILD_DATE）"
}

build_web_client() {
    if [ "$SKIP_WEB" -eq 0 ]; then
        log "正在构建 web-client 前端..."
        (
            cd "$WEB_DIR"
            if [ ! -d node_modules ]; then
                if [ -f package-lock.json ]; then
                    npm ci
                else
                    npm install
                fi
            fi
            npm run build
        )
    else
        log "跳过 web-client 前端构建（--skip-web）。"
    fi

    [ -f "$WWWROOT_DIR/index.html" ] || die "前端构建步骤后仍缺少 $WWWROOT_DIR/index.html。"
}

publish_single_upstream() {
    local stage_dir="$DIST_DIR/$RID/HanVGamepad"

    if [ "$SKIP_PUBLISH" -eq 0 ]; then
        log "正在发布 Desktop + CLI 至共享运行时上游目录：$stage_dir"
        safe_rm_rf "$stage_dir"
        mkdir -p "$stage_dir"

        local publish_args=(
            -c Release
            -r "$RID"
            --self-contained true
            -p:PublishSingleFile=false
            -p:IncludeNativeLibrariesForSelfExtract=false
            -p:PublishTrimmed=false
            -p:PublishReadyToRun=false
        )
        if [ "$INCLUDE_SYMBOLS" -eq 0 ]; then
            publish_args+=(-p:DebugType=None -p:DebugSymbols=false)
        fi

        # 第 1 步：发布桌面端 GUI
        "$DOTNET_BIN" publish "$DESKTOP_CSPROJ" "${publish_args[@]}" -o "$stage_dir"

        # 第 2 步：将 CLI 发布到同一目录，共享 .NET 10 运行时
        "$DOTNET_BIN" publish "$CLI_CSPROJ" "${publish_args[@]}" -o "$stage_dir"

        # 复制许可协议与 README
        for f in LICENSE LICENSE-ORIGINAL README.md; do
            if [ -f "$ROOT_DIR/$f" ]; then
                cp -f "$ROOT_DIR/$f" "$stage_dir/$f"
            fi
        done

        # 为便携版用户复制 Linux 辅助配置资源
        mkdir -p "$stage_dir/share/linux"
        for f in 60-hanvgamepad.rules hanvgamepad.conf hanvgamepad.service hanvgamepad-firewalld.xml setup-uinput.sh; do
            if [ -f "$LINUX_ASSETS_DIR/$f" ]; then
                cp -f "$LINUX_ASSETS_DIR/$f" "$stage_dir/share/linux/$f"
            fi
        done
        chmod 0755 "$stage_dir/share/linux/setup-uinput.sh"

        # 复制兜底 PNG 图标
        mkdir -p "$stage_dir/icons"
        if [ -f "$ICONS_HICOLOR_DIR/256x256/apps/HanVGamepad.png" ]; then
            cp -f "$ICONS_HICOLOR_DIR/256x256/apps/HanVGamepad.png" "$stage_dir/icons/HanVGamepad.png"
        elif [ -f "$PACKAGING_DIR/icons/app-512.png" ]; then
            cp -f "$PACKAGING_DIR/icons/app-512.png" "$stage_dir/icons/HanVGamepad.png"
        fi

        if [ -f "$stage_dir/HanVGamepad.Desktop" ]; then
            chmod 0755 "$stage_dir/HanVGamepad.Desktop"
        fi
        if [ -f "$stage_dir/hanvgamepad" ]; then
            chmod 0755 "$stage_dir/hanvgamepad"
        fi

        if [ "$INCLUDE_SYMBOLS" -eq 0 ]; then
            find "$stage_dir" -type f -name '*.pdb' -delete
        fi
    else
        log "跳过 dotnet publish（--skip-publish）；复用目录 $stage_dir"
    fi

    verify_upstream "$stage_dir"
}

verify_upstream() {
    local stage_dir="$1"
    log "正在校验上游目录：$stage_dir"

    [ -d "$stage_dir" ] || die "未找到上游目录：$stage_dir"
    [ -x "$stage_dir/HanVGamepad.Desktop" ] || die "缺少可执行文件：$stage_dir/HanVGamepad.Desktop"
    [ -x "$stage_dir/hanvgamepad" ] || die "缺少可执行文件：$stage_dir/hanvgamepad"
    [ -f "$stage_dir/wwwroot/index.html" ] || die "缺少前端入口文件：$stage_dir/wwwroot/index.html"

    # 拒绝误产出单文件自解压格式
    local dll_count
    dll_count="$(find "$stage_dir" -maxdepth 1 -type f -name '*.dll' | wc -l | tr -d ' ')"
    if [ "$dll_count" -lt 20 ]; then
        die "$stage_dir 中仅发现 $dll_count 个 DLL 文件（期望 >= 20 个目录展开式程序集）"
    fi
    log "上游目录 DLL 数量：$dll_count"

    # 反向检查：禁止运行态脏文件混入
    local dirty
    dirty="$(find "$stage_dir" -type f \( -name 'settings.json' -o -name 'layouts.json' -o -name 'server.log' -o -name '*.pid' \))"
    if [ -n "$dirty" ]; then
        printf '%s\n' "$dirty" >&2
        die "上游目录中检测到运行态脏文件！"
    fi

    if [ "$INCLUDE_SYMBOLS" -eq 0 ]; then
        local pdbs
        pdbs="$(find "$stage_dir" -type f -name '*.pdb')"
        if [ -n "$pdbs" ]; then
            printf '%s\n' "$pdbs" >&2
            die "上游目录中存在未清理的 .pdb 文件（如需保留请传入 --include-symbols）。"
        fi
    fi

    # 若需构建 RPM/DEB，校验 13 档 hicolor 图标集是否齐全
    if [ "$DO_RPM" -eq 1 ] || [ "$DO_DEB" -eq 1 ]; then
        local s
        for s in "${ICON_SIZES[@]}"; do
            [ -f "$ICONS_HICOLOR_DIR/${s}x${s}/apps/HanVGamepad.png" ] || \
                die "缺少 hicolor 图标：$ICONS_HICOLOR_DIR/${s}x${s}/apps/HanVGamepad.png"
        done
    fi

    # 在宿主机架构匹配时执行轻量 CLI 冒烟测试
    local host_arch target_match=0
    host_arch="$(uname -m)"
    if [ "$RID" = "linux-x64" ] && [ "$host_arch" = "x86_64" ]; then
        target_match=1
    elif [ "$RID" = "linux-arm64" ] && [ "$host_arch" = "aarch64" ]; then
        target_match=1
    fi

    if [ "$target_match" -eq 1 ] && [ "$SKIP_PUBLISH" -eq 0 ]; then
        log "正在执行 CLI 冒烟检查..."
        "$stage_dir/hanvgamepad" --help >/dev/null || die "CLI 冒烟测试失败：hanvgamepad --help"
        "$stage_dir/hanvgamepad" driver status >/dev/null 2>&1 || \
            warn "hanvgamepad driver status 返回非零状态（若尚未配置 uinput 权限，此现象属于预期）。"
    fi
}

scan_glibc_baseline() {
    local stage_dir="$1"
    if ! command -v readelf >/dev/null 2>&1 || ! command -v file >/dev/null 2>&1; then
        warn "未找到 readelf 或 file，跳过 GLIBC 基线扫描。"
        return 0
    fi

    log "正在扫描全部 ELF 可执行文件与 .so 动态库的 GLIBC_* 符号基线..."
    local report
    report="$(
        python3 - "$stage_dir" <<'PYEOF'
import os, re, subprocess, sys

stage = sys.argv[1]
ver_re = re.compile(r"GLIBC_(\d+\.\d+(?:\.\d+)?)")
max_by_ver = {}

def ver_key(v: str):
    parts = [int(x) for x in v.split(".")]
    while len(parts) < 3:
        parts.append(0)
    return tuple(parts)

for root, _, files in os.walk(stage):
    for name in files:
        path = os.path.join(root, name)
        if not os.path.isfile(path) or os.path.islink(path):
            continue
        is_so = name.endswith(".so") or ".so." in name
        is_exec = os.access(path, os.X_OK)
        if not (is_so or is_exec):
            continue
        ft = subprocess.run(["file", "-b", path], capture_output=True, text=True).stdout
        if "ELF" not in ft:
            continue
        rv = subprocess.run(["readelf", "-V", path], capture_output=True, text=True, errors="ignore").stdout
        vers = set(ver_re.findall(rv))
        for v in vers:
            max_by_ver.setdefault(v, os.path.relpath(path, stage))

if not max_by_ver:
    print("未检测到 GLIBC 符号依赖")
    sys.exit(0)

ordered = sorted(max_by_ver.keys(), key=ver_key)
print("最高 10 个 GLIBC 版本：")
for v in ordered[-10:]:
    print(f"  GLIBC_{v}  （示例：{max_by_ver[v]}）")
highest = ordered[-1]
hk = ver_key(highest)
print(f"最高符号版本：GLIBC_{highest}（{max_by_ver[highest]}）")
if hk <= (2, 31, 0):
    print("兼容基线：Ubuntu 20.04+ / Debian 11+ / Fedora 36+")
elif hk <= (2, 35, 0):
    print("兼容基线：Ubuntu 22.04+ / Debian 12+ / Fedora 38+")
elif hk <= (2, 39, 0):
    print("兼容基线：Ubuntu 24.04+ / Debian 13+ / Fedora 40+")
else:
    print(f"兼容基线：需要 glibc >= {highest}（请确认目标发行版兼容性！）")
PYEOF
    )"
    printf '%s\n' "$report"
}

render_template() {
    local src="$1"
    local dst="$2"
    shift 2
    python3 - "$src" "$dst" "$@" <<'PYEOF'
import sys

src, dst = sys.argv[1], sys.argv[2]
pairs = sys.argv[3:]
with open(src, "r", encoding="utf-8") as f:
    text = f.read()
for i in range(0, len(pairs), 2):
    text = text.replace(pairs[i], pairs[i + 1])
with open(dst, "w", encoding="utf-8", newline="\n") as f:
    f.write(text)
PYEOF
}

build_portable_tarball() {
    local stage_dir="$1"
    local out_tar="$PACKAGES_DIR/HanVGamepad-${APP_VERSION}-${RID}-portable.tar.gz"
    log "正在生成便携版压缩包：$out_tar"
    mkdir -p "$PACKAGES_DIR"
    tar -C "$(dirname "$stage_dir")" -czf "$out_tar" "$(basename "$stage_dir")"
    ls -lh "$out_tar"
}

build_rpm_package() {
    local stage_dir="$1"
    local rpm_arch
    case "$RID" in
        linux-x64)   rpm_arch="x86_64" ;;
        linux-arm64) rpm_arch="aarch64" ;;
    esac

    local rpm_topdir="$DIST_DIR/rpmbuild"
    local spec_in="$LINUX_ASSETS_DIR/rpm/hanvgamepad.spec.in"
    local spec_out="$rpm_topdir/SPECS/hanvgamepad.spec"
    local metainfo_in="$LINUX_ASSETS_DIR/io.github.lanzeweie.hanvgamepad.metainfo.xml"
    local metainfo_out="$rpm_topdir/SOURCES/io.github.lanzeweie.hanvgamepad.metainfo.xml"
    local out_rpm="$PACKAGES_DIR/HanVGamepad-${APP_VERSION}-${RID}.rpm"

    [ -f "$spec_in" ] || die "缺少 RPM spec 模板：$spec_in"
    [ -f "$metainfo_in" ] || die "缺少 metainfo 模板：$metainfo_in"

    log "正在构建 RPM 安装包 ($rpm_arch)：$out_rpm"
    safe_rm_rf "$rpm_topdir"
    mkdir -p "$rpm_topdir"/{BUILD,BUILDROOT,RPMS,SOURCES,SPECS,SRPMS,TMP}
    mkdir -p "$PACKAGES_DIR"

    render_template "$metainfo_in" "$metainfo_out" \
        "@VERSION@" "$APP_VERSION" \
        "@DATE@" "$BUILD_DATE"

    render_template "$spec_in" "$spec_out" \
        "@VERSION@" "$APP_VERSION" \
        "@ARCH@" "$rpm_arch" \
        "@STAGE_DIR@" "$stage_dir" \
        "@PACKAGING_DIR@" "$PACKAGING_DIR"

    local rpm_defines=(
        --define "_topdir $rpm_topdir"
        --define "_tmppath $rpm_topdir/TMP"
    )
    local rpmbuild_path
    rpmbuild_path="$(command -v rpmbuild)"
    if [[ "$rpmbuild_path" != /usr/bin/* ]]; then
        local rpm_prefix
        rpm_prefix="$(cd "$(dirname "$rpmbuild_path")/.." && pwd)"
        if [ -x "$rpm_prefix/lib/rpm/check-files" ]; then
            rpm_defines+=(--define "__check_files $rpm_prefix/lib/rpm/check-files")
        fi
    fi

    TMPDIR="$rpm_topdir/TMP" rpmbuild -bb "${rpm_defines[@]}" "$spec_out"

    local built_rpm
    built_rpm="$(find "$rpm_topdir/RPMS" -type f -name '*.rpm' | head -n 1)"
    [ -n "$built_rpm" ] || die "rpmbuild 已完成，但在 $rpm_topdir/RPMS 下未找到生成的 .rpm 文件"

    cp -f "$built_rpm" "$out_rpm"
    ls -lh "$out_rpm"

    if command -v rpm >/dev/null 2>&1; then
        log "RPM 包信息 (rpm -qip)："
        rpm -qip "$out_rpm"
        log "RPM 包依赖 (rpm -qpR)："
        rpm -qpR "$out_rpm"
    fi
}

build_deb_package() {
    local stage_dir="$1"
    local deb_arch
    case "$RID" in
        linux-x64)   deb_arch="amd64" ;;
        linux-arm64) deb_arch="arm64" ;;
    esac

    local deb_work="$DIST_DIR/debbuild"
    local deb_root="$deb_work/hanvgamepad_${APP_VERSION}_${deb_arch}"
    local out_deb="$PACKAGES_DIR/HanVGamepad-${APP_VERSION}-${RID}.deb"
    local metainfo_in="$LINUX_ASSETS_DIR/io.github.lanzeweie.hanvgamepad.metainfo.xml"

    log "正在构建 DEB 安装包 ($deb_arch)：$out_deb"
    safe_rm_rf "$deb_work"
    mkdir -p "$deb_root/DEBIAN" "$PACKAGES_DIR"

    # 1. 统一应用安装目录树
    mkdir -p "$deb_root/opt/HanVGamepad"
    cp -a "$stage_dir/." "$deb_root/opt/HanVGamepad/"
    chmod 0755 "$deb_root/opt/HanVGamepad/HanVGamepad.Desktop"
    chmod 0755 "$deb_root/opt/HanVGamepad/hanvgamepad"

    # 2. 入口包装脚本
    mkdir -p "$deb_root/usr/bin"
    cat > "$deb_root/usr/bin/HanVGamepad" <<'EOF'
#!/bin/sh
exec /opt/HanVGamepad/HanVGamepad.Desktop "$@"
EOF
    chmod 0755 "$deb_root/usr/bin/HanVGamepad"

    cat > "$deb_root/usr/bin/hanvgamepad" <<'EOF'
#!/bin/sh
exec /opt/HanVGamepad/hanvgamepad "$@"
EOF
    chmod 0755 "$deb_root/usr/bin/hanvgamepad"

    # 3. 桌面入口与 AppStream 元数据
    mkdir -p "$deb_root/usr/share/applications" "$deb_root/usr/share/metainfo"
    install -m 0644 "$LINUX_ASSETS_DIR/hanvgamepad.desktop" \
        "$deb_root/usr/share/applications/hanvgamepad.desktop"
    render_template "$metainfo_in" \
        "$deb_root/usr/share/metainfo/io.github.lanzeweie.hanvgamepad.metainfo.xml" \
        "@VERSION@" "$APP_VERSION" \
        "@DATE@" "$BUILD_DATE"
    chmod 0644 "$deb_root/usr/share/metainfo/io.github.lanzeweie.hanvgamepad.metainfo.xml"

    # 4. 全部 13 档标准 hicolor PNG 图标
    local size
    for size in "${ICON_SIZES[@]}"; do
        mkdir -p "$deb_root/usr/share/icons/hicolor/${size}x${size}/apps"
        install -m 0644 "$ICONS_HICOLOR_DIR/${size}x${size}/apps/HanVGamepad.png" \
            "$deb_root/usr/share/icons/hicolor/${size}x${size}/apps/HanVGamepad.png"
    done

    # 5. udev 规则与内核模块自动加载配置
    mkdir -p "$deb_root/usr/lib/udev/rules.d" "$deb_root/usr/lib/modules-load.d"
    install -m 0644 "$LINUX_ASSETS_DIR/60-hanvgamepad.rules" \
        "$deb_root/usr/lib/udev/rules.d/60-hanvgamepad.rules"
    install -m 0644 "$LINUX_ASSETS_DIR/hanvgamepad.conf" \
        "$deb_root/usr/lib/modules-load.d/hanvgamepad.conf"

    # 6. 许可协议声明
    mkdir -p "$deb_root/usr/share/licenses/hanvgamepad"
    if [ -f "$stage_dir/LICENSE" ]; then
        install -m 0644 "$stage_dir/LICENSE" "$deb_root/usr/share/licenses/hanvgamepad/LICENSE"
    fi
    if [ -f "$stage_dir/LICENSE-ORIGINAL" ]; then
        install -m 0644 "$stage_dir/LICENSE-ORIGINAL" "$deb_root/usr/share/licenses/hanvgamepad/LICENSE-ORIGINAL"
    fi

    # 7. DEBIAN 包元数据
    local installed_size
    installed_size="$(du -sk --exclude=DEBIAN "$deb_root" | awk '{print $1}')"

    cat > "$deb_root/DEBIAN/control" <<EOF
Package: hanvgamepad
Version: ${APP_VERSION}
Section: utils
Priority: optional
Architecture: ${deb_arch}
Installed-Size: ${installed_size}
Maintainer: 涵涵大王 (lanzeweie) <lanzeweie@foxmail.com>
Homepage: https://github.com/lanzeweie/HanVGamepad
Depends: libc6, libstdc++6, libgcc-s1, zlib1g, libssl3t64 | libssl3, libicu76 | libicu74 | libicu72 | libicu70, libfontconfig1, libfreetype6, libx11-6, libice6, libsm6, libxi6, libxrandr2, libxcursor1, libxext6, libgl1, libegl1, udev
Recommends: fonts-noto-cjk
Description: HanVGamepad — turn any smartphone browser into a virtual PC gamepad
 HanVGamepad turns any smartphone browser into a responsive, low-latency
 virtual PC gamepad over your local network via Linux uinput.
 .
 Features:
  * Zero-install phone client (iOS Safari / Android Chrome / desktop browsers)
  * Low-latency SignalR + WebRTC DataChannel transport (< 30 ms on LAN)
  * 4 default slots, expandable up to 16 virtual Xbox 360 gamepads on Linux,
    with disconnect slot memory and optional password protection
  * Editable touch layout, sensitivity tuning, and Chinese/English/Arabic UI
  * Includes both desktop GUI (HanVGamepad) and headless CLI (hanvgamepad)
    under /opt/HanVGamepad, plus automatic uinput udev permissions
 .
 [中文说明]
 HanVGamepad 可将任意智能手机浏览器变成低延迟 PC 虚拟手柄。手机与电脑处于
 同一局域网时，浏览器扫码即可通过 Linux uinput 映射为原生 Xbox 360 虚拟手柄，
 无需在手机端安装 App。支持 WebRTC 低延迟传输（< 30ms）、默认 4 槽位且最多
 扩展至 16 路多人手柄、断线槽位记忆、密码保护、可自由拖拽触控布局与中/英/阿
 三语界面；内置桌面面板（HanVGamepad）与无头命令行（hanvgamepad），并自动
 配置 uinput 内核模块与普通用户 udev 权限。
EOF

    cat > "$deb_root/DEBIAN/postinst" <<'EOF'
#!/bin/sh
set -e

if [ "$1" = "configure" ]; then
    modprobe uinput 2>/dev/null || true
    udevadm control --reload-rules 2>/dev/null || true
    udevadm trigger --subsystem-match=misc --sysname-match=uinput 2>/dev/null || true
    gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor 2>/dev/null || true
    update-desktop-database -q /usr/share/applications 2>/dev/null || true
fi

exit 0
EOF
    chmod 0755 "$deb_root/DEBIAN/postinst"

    cat > "$deb_root/DEBIAN/postrm" <<'EOF'
#!/bin/sh
set -e

if [ "$1" = "remove" ] || [ "$1" = "purge" ]; then
    udevadm control --reload-rules 2>/dev/null || true
    udevadm trigger --subsystem-match=misc --sysname-match=uinput 2>/dev/null || true
    gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor 2>/dev/null || true
    update-desktop-database -q /usr/share/applications 2>/dev/null || true
fi

exit 0
EOF
    chmod 0755 "$deb_root/DEBIAN/postrm"

    dpkg-deb --build --root-owner-group -Zxz "$deb_root" "$out_deb"
    ls -lh "$out_deb"

    log "DEB 包信息 (dpkg-deb --info)："
    dpkg-deb --info "$out_deb"
}

main() {
    parse_args "$@"
    validate_rid

    if [ "$INTERACTIVE" -eq 1 ]; then
        run_interactive_wizard
    fi

    detect_toolchains
    resolve_version

    if [ "$DO_CLEAN" -eq 1 ]; then
        log "正在清理 $DIST_DIR ..."
        safe_rm_rf "$DIST_DIR" 1
    fi

    mkdir -p "$DIST_DIR" "$PACKAGES_DIR"

    build_web_client

    local stage_dir="$DIST_DIR/$RID/HanVGamepad"
    publish_single_upstream
    scan_glibc_baseline "$stage_dir"

    if [ "$DO_PORTABLE" -eq 1 ]; then
        build_portable_tarball "$stage_dir"
    fi
    if [ "$DO_RPM" -eq 1 ]; then
        build_rpm_package "$stage_dir"
    fi
    if [ "$DO_DEB" -eq 1 ]; then
        build_deb_package "$stage_dir"
    fi

    log "构建完成，产物输出目录：$PACKAGES_DIR"
    ls -lh "$PACKAGES_DIR"
}

main "$@"
