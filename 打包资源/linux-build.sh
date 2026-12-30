#!/usr/bin/env bash
set -euo pipefail

# HanVGamepad Linux unified packaging entry point (aligned with 打包资源/PACKAGING.md)
# Single upstream: 打包资源/dist/<rid>/HanVGamepad/
# Final artifacts: 打包资源/dist/packages/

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

# Defaults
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

# Detected toolchain
DOTNET_BIN=""

log() {
    printf '[linux-build] %s\n' "$*"
}

warn() {
    printf '[linux-build] WARNING: %s\n' "$*" >&2
}

die() {
    printf '[linux-build] ERROR: %s\n' "$*" >&2
    exit 1
}

usage() {
    cat <<'EOF'
Usage: ./打包资源/linux-build.sh [OPTIONS]

Build HanVGamepad for Linux using a single shared .NET 10 runtime upstream
directory (打包资源/dist/<rid>/HanVGamepad/) and package into portable tar.gz,
RPM, and/or DEB under 打包资源/dist/packages/.

When invoked with no arguments on an interactive TTY, runs an interactive
configuration wizard. Passing any option runs non-interactively (CI mode).

Options:
  --version <x.y.z>   Write version back to Desktop & Cli .csproj (SSOT) before build.
                      Fails immediately if combined with --skip-publish and mismatched.
  --clean             Safely remove 打包资源/dist/ before building.
  --skip-web          Skip web-client build and reuse src/desktop/wwwroot.
  --skip-publish      Skip dotnet publish and reuse 打包资源/dist/<rid>/HanVGamepad/.
  --no-portable       Skip generating portable .tar.gz archive.
  --rpm               Build .rpm package via rpmbuild.
  --deb               Build .deb package via dpkg-deb.
  --rid <rid>         Target runtime identifier: linux-x64 (default) or linux-arm64.
  --include-symbols   Keep .pdb debug symbol files in output.
  -h, --help          Show this help message and exit.

Examples:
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
                [ "$#" -ge 2 ] || die "--version requires an argument (e.g. 1.2.0)"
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
                [ "$#" -ge 2 ] || die "--rid requires an argument (linux-x64 or linux-arm64)"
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
                die "Unknown option: $1 (try --help)"
                ;;
        esac
        shift
    done
}

validate_rid() {
    case "$RID" in
        linux-x64|linux-arm64) ;;
        *) die "Unsupported --rid '$RID'. Expected 'linux-x64' or 'linux-arm64'." ;;
    esac
}

validate_version_format() {
    local v="$1"
    if [[ ! "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        die "Invalid version format '$v'. Expected three-part semver like 1.0.0."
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

    # Re-read and verify
    local rv ra rf
    rv="$(read_csproj_tag "$csproj" "Version")"
    ra="$(read_csproj_tag "$csproj" "AssemblyVersion")"
    rf="$(read_csproj_tag "$csproj" "FileVersion")"
    if [ "$rv" != "$ver3" ] || [ "$ra" != "$ver4" ] || [ "$rf" != "$ver4" ]; then
        die "Version write-back verification failed for $csproj (got Version='$rv', AssemblyVersion='$ra', FileVersion='$rf')"
    fi
}

prompt_yn() {
    local prompt="$1"
    local default="$2" # y or n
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
    [ -n "$current_ver" ] || die "Could not read <Version> from $DESKTOP_CSPROJ"

    printf '\n=== HanVGamepad Linux Build Wizard ===\n'
    printf 'Current SSOT version: %s\n\n' "$current_ver"

    local input_ver=""
    read -r -p "Target version (Enter to keep $current_ver): " input_ver
    if [ -n "$input_ver" ]; then
        validate_version_format "$input_ver"
        VERSION_ARG="$input_ver"
    fi

    if prompt_yn "Clean 打包资源/dist/ before building?" "n"; then
        DO_CLEAN=1
    fi
    if prompt_yn "Rebuild web-client frontend?" "y"; then
        SKIP_WEB=0
    else
        SKIP_WEB=1
    fi
    if prompt_yn "Run dotnet publish (GUI + CLI shared runtime)?" "y"; then
        SKIP_PUBLISH=0
    else
        SKIP_PUBLISH=1
    fi
    if prompt_yn "Build portable .tar.gz?" "y"; then
        DO_PORTABLE=1
    else
        DO_PORTABLE=0
    fi
    if prompt_yn "Build .rpm package?" "y"; then
        DO_RPM=1
    else
        DO_RPM=0
    fi
    if prompt_yn "Build .deb package?" "y"; then
        DO_DEB=1
    else
        DO_DEB=0
    fi

    printf '\n--- Configuration Summary ---\n'
    printf '  Version:         %s\n' "${VERSION_ARG:-$current_ver}"
    printf '  RID:             %s\n' "$RID"
    printf '  Clean dist/:     %s\n' "$([ "$DO_CLEAN" -eq 1 ] && echo yes || echo no)"
    printf '  Build web:       %s\n' "$([ "$SKIP_WEB" -eq 0 ] && echo yes || echo skip)"
    printf '  dotnet publish:  %s\n' "$([ "$SKIP_PUBLISH" -eq 0 ] && echo yes || echo skip)"
    printf '  Portable tar.gz: %s\n' "$([ "$DO_PORTABLE" -eq 1 ] && echo yes || echo no)"
    printf '  RPM package:     %s\n' "$([ "$DO_RPM" -eq 1 ] && echo yes || echo no)"
    printf '  DEB package:     %s\n' "$([ "$DO_DEB" -eq 1 ] && echo yes || echo no)"
    printf '  Include symbols: %s\n' "$([ "$INCLUDE_SYMBOLS" -eq 1 ] && echo yes || echo no)"
    printf '-----------------------------\n'

    if ! prompt_yn "Proceed with build?" "y"; then
        log "Aborted by user."
        exit 0
    fi
}

# Safety guard: only allow deleting paths strictly inside 打包资源/dist (or dist itself when explicitly allowed).
safe_rm_rf() {
    local target="$1"
    local allow_dist_root="${2:-0}"

    [ -n "$target" ] || die "safe_rm_rf: empty target path"
    [ "$target" != "/" ] || die "safe_rm_rf: refusing to remove /"
    [ ! -L "$target" ] || die "safe_rm_rf: refusing to remove symlink: $target"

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
            # Ensure no symlink component sits between dist_real and target_real
            local check="$target_real"
            while [ "$check" != "$dist_real" ] && [ "$check" != "/" ]; do
                if [ -L "$check" ]; then
                    die "safe_rm_rf: refusing to remove path containing symlink component: $check"
                fi
                check="$(dirname "$check")"
            done
            if [ -e "$target_real" ]; then
                rm -rf -- "$target_real"
            fi
            ;;
        *)
            die "safe_rm_rf: refusing to remove path outside $dist_real: $target_real"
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
                log "Using .NET SDK $ver at $DOTNET_BIN"
                return 0
            fi
        fi
    done

    cat >&2 <<'EOF'
[linux-build] ERROR: Microsoft .NET 10 SDK was not found.
Install it into an isolated user directory (avoids Fedora source-built glibc issues):

  mkdir -p "$HOME/.local/share/dotnet-10"
  curl -fsSL https://dot.net/v1/dotnet-install.sh | bash -s -- --channel 10.0 --install-dir "$HOME/.local/share/dotnet-10"

Then re-run this script.
EOF
    exit 1
}

detect_toolchains() {
    if [ "$SKIP_WEB" -eq 0 ]; then
        command -v node >/dev/null 2>&1 || die "node is required to build web-client (or pass --skip-web)"
        command -v npm >/dev/null 2>&1 || die "npm is required to build web-client (or pass --skip-web)"
        log "Using node $(node --version), npm $(npm --version)"
    fi

    if [ "$SKIP_PUBLISH" -eq 0 ]; then
        detect_dotnet
    fi

    if [ "$DO_RPM" -eq 1 ]; then
        if ! command -v rpmbuild >/dev/null 2>&1; then
            if [ -x "$HOME/.local/share/rpmbuild/usr/bin/rpmbuild" ]; then
                export PATH="$HOME/.local/share/rpmbuild/usr/bin:$PATH"
            else
                die "rpmbuild not found. Install rpm-build or unpack it into an isolated prefix."
            fi
        fi
        log "Using rpmbuild at $(command -v rpmbuild)"
    fi

    if [ "$DO_DEB" -eq 1 ]; then
        if ! command -v dpkg-deb >/dev/null 2>&1; then
            if [ -x "$HOME/.local/share/dpkg/usr/bin/dpkg-deb" ]; then
                export PATH="$HOME/.local/share/dpkg/usr/bin:$PATH"
            else
                die "dpkg-deb not found. Install dpkg or unpack it into an isolated prefix."
            fi
        fi
        log "Using dpkg-deb at $(command -v dpkg-deb)"
    fi

    command -v python3 >/dev/null 2>&1 || die "python3 is required"
    command -v realpath >/dev/null 2>&1 || die "realpath is required"
}

resolve_version() {
    [ -f "$DESKTOP_CSPROJ" ] || die "Missing $DESKTOP_CSPROJ"
    [ -f "$CLI_CSPROJ" ] || die "Missing $CLI_CSPROJ"

    local current_ver
    current_ver="$(read_csproj_tag "$DESKTOP_CSPROJ" "Version")"
    [ -n "$current_ver" ] || die "Could not read <Version> from $DESKTOP_CSPROJ"

    if [ -n "$VERSION_ARG" ]; then
        validate_version_format "$VERSION_ARG"
        if [ "$SKIP_PUBLISH" -eq 1 ] && [ "$VERSION_ARG" != "$current_ver" ]; then
            die "--version '$VERSION_ARG' conflicts with current SSOT version '$current_ver' in $DESKTOP_CSPROJ while --skip-publish is set."
        fi
        if [ "$SKIP_PUBLISH" -eq 0 ]; then
            log "Updating SSOT version to $VERSION_ARG (4-part: ${VERSION_ARG}.0)..."
            write_csproj_version "$DESKTOP_CSPROJ" "$VERSION_ARG"
            write_csproj_version "$CLI_CSPROJ" "$VERSION_ARG"
        fi
        APP_VERSION="$VERSION_ARG"
    else
        APP_VERSION="$current_ver"
    fi

    log "Resolved version: $APP_VERSION (date: $BUILD_DATE)"
}

build_web_client() {
    if [ "$SKIP_WEB" -eq 0 ]; then
        log "Building web-client frontend..."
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
        log "Skipping web-client build (--skip-web)."
    fi

    [ -f "$WWWROOT_DIR/index.html" ] || die "Missing $WWWROOT_DIR/index.html after web build step."
}

publish_single_upstream() {
    local stage_dir="$DIST_DIR/$RID/HanVGamepad"

    if [ "$SKIP_PUBLISH" -eq 0 ]; then
        log "Publishing Desktop + CLI into shared runtime upstream: $stage_dir"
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

        # Step 1: Desktop GUI
        "$DOTNET_BIN" publish "$DESKTOP_CSPROJ" "${publish_args[@]}" -o "$stage_dir"

        # Step 2: CLI into the SAME directory to share the .NET 10 runtime
        "$DOTNET_BIN" publish "$CLI_CSPROJ" "${publish_args[@]}" -o "$stage_dir"

        # Copy licenses and README
        for f in LICENSE LICENSE-ORIGINAL README.md; do
            if [ -f "$ROOT_DIR/$f" ]; then
                cp -f "$ROOT_DIR/$f" "$stage_dir/$f"
            fi
        done

        # Copy Linux helper assets for portable users
        mkdir -p "$stage_dir/share/linux"
        for f in 60-hanvgamepad.rules hanvgamepad.conf hanvgamepad.service hanvgamepad-firewalld.xml setup-uinput.sh; do
            if [ -f "$LINUX_ASSETS_DIR/$f" ]; then
                cp -f "$LINUX_ASSETS_DIR/$f" "$stage_dir/share/linux/$f"
            fi
        done
        chmod 0755 "$stage_dir/share/linux/setup-uinput.sh"

        # Copy fallback PNG icon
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
        log "Skipping dotnet publish (--skip-publish); reusing $stage_dir"
    fi

    verify_upstream "$stage_dir"
}

verify_upstream() {
    local stage_dir="$1"
    log "Verifying upstream directory: $stage_dir"

    [ -d "$stage_dir" ] || die "Upstream directory not found: $stage_dir"
    [ -x "$stage_dir/HanVGamepad.Desktop" ] || die "Missing executable: $stage_dir/HanVGamepad.Desktop"
    [ -x "$stage_dir/hanvgamepad" ] || die "Missing executable: $stage_dir/hanvgamepad"
    [ -f "$stage_dir/wwwroot/index.html" ] || die "Missing frontend entry: $stage_dir/wwwroot/index.html"

    # Reject accidental single-file self-extract output
    local dll_count
    dll_count="$(find "$stage_dir" -maxdepth 1 -type f -name '*.dll' | wc -l | tr -d ' ')"
    if [ "$dll_count" -lt 20 ]; then
        die "Expected >= 20 DLL files in $stage_dir (directory-expanded publish), found $dll_count"
    fi
    log "Upstream DLL count: $dll_count"

    # Reverse dirty-file check
    local dirty
    dirty="$(find "$stage_dir" -type f \( -name 'settings.json' -o -name 'layouts.json' -o -name 'server.log' -o -name '*.pid' \))"
    if [ -n "$dirty" ]; then
        printf '%s\n' "$dirty" >&2
        die "Dirty runtime files detected inside upstream directory!"
    fi

    if [ "$INCLUDE_SYMBOLS" -eq 0 ]; then
        local pdbs
        pdbs="$(find "$stage_dir" -type f -name '*.pdb')"
        if [ -n "$pdbs" ]; then
            printf '%s\n' "$pdbs" >&2
            die "Unexpected .pdb files found in upstream directory (use --include-symbols to keep them)."
        fi
    fi

    # Verify hicolor icon set exists if we are going to build RPM/DEB
    if [ "$DO_RPM" -eq 1 ] || [ "$DO_DEB" -eq 1 ]; then
        local s
        for s in "${ICON_SIZES[@]}"; do
            [ -f "$ICONS_HICOLOR_DIR/${s}x${s}/apps/HanVGamepad.png" ] || \
                die "Missing hicolor icon: $ICONS_HICOLOR_DIR/${s}x${s}/apps/HanVGamepad.png"
        done
    fi

    # Lightweight CLI smoke check on matching host architecture
    local host_arch target_match=0
    host_arch="$(uname -m)"
    if [ "$RID" = "linux-x64" ] && [ "$host_arch" = "x86_64" ]; then
        target_match=1
    elif [ "$RID" = "linux-arm64" ] && [ "$host_arch" = "aarch64" ]; then
        target_match=1
    fi

    if [ "$target_match" -eq 1 ] && [ "$SKIP_PUBLISH" -eq 0 ]; then
        log "Running CLI smoke check..."
        "$stage_dir/hanvgamepad" --help >/dev/null || die "CLI smoke test failed: hanvgamepad --help"
        "$stage_dir/hanvgamepad" driver status >/dev/null 2>&1 || \
            warn "hanvgamepad driver status returned non-zero (expected if uinput permissions are not yet configured)."
    fi
}

scan_glibc_baseline() {
    local stage_dir="$1"
    if ! command -v readelf >/dev/null 2>&1 || ! command -v file >/dev/null 2>&1; then
        warn "readelf or file not found; skipping GLIBC baseline scan."
        return 0
    fi

    log "Scanning GLIBC_* symbol baseline across ELF binaries and .so libraries..."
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
    print("NO_GLIBC_FOUND")
    sys.exit(0)

ordered = sorted(max_by_ver.keys(), key=ver_key)
print("TOP10:")
for v in ordered[-10:]:
    print(f"  GLIBC_{v}  (e.g. {max_by_ver[v]})")
highest = ordered[-1]
hk = ver_key(highest)
print(f"HIGHEST: GLIBC_{highest} ({max_by_ver[highest]})")
if hk <= (2, 31, 0):
    print("BASELINE: Ubuntu 20.04+ / Debian 11+ / Fedora 36+")
elif hk <= (2, 35, 0):
    print("BASELINE: Ubuntu 22.04+ / Debian 12+ / Fedora 38+")
elif hk <= (2, 39, 0):
    print("BASELINE: Ubuntu 24.04+ / Debian 13+ / Fedora 40+")
else:
    print(f"BASELINE: Requires glibc >= {highest} (verify target distro compatibility!)")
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
    log "Building portable tarball: $out_tar"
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

    [ -f "$spec_in" ] || die "Missing RPM spec template: $spec_in"
    [ -f "$metainfo_in" ] || die "Missing metainfo template: $metainfo_in"

    log "Building RPM package ($rpm_arch): $out_rpm"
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
    [ -n "$built_rpm" ] || die "rpmbuild finished without producing an .rpm under $rpm_topdir/RPMS"

    cp -f "$built_rpm" "$out_rpm"
    ls -lh "$out_rpm"

    if command -v rpm >/dev/null 2>&1; then
        log "RPM info (rpm -qip):"
        rpm -qip "$out_rpm"
        log "RPM requires (rpm -qpR):"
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

    log "Building DEB package ($deb_arch): $out_deb"
    safe_rm_rf "$deb_work"
    mkdir -p "$deb_root/DEBIAN" "$PACKAGES_DIR"

    # 1. Unified application tree
    mkdir -p "$deb_root/opt/HanVGamepad"
    cp -a "$stage_dir/." "$deb_root/opt/HanVGamepad/"
    chmod 0755 "$deb_root/opt/HanVGamepad/HanVGamepad.Desktop"
    chmod 0755 "$deb_root/opt/HanVGamepad/hanvgamepad"

    # 2. Entry wrappers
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

    # 3. Desktop Entry and AppStream metadata
    mkdir -p "$deb_root/usr/share/applications" "$deb_root/usr/share/metainfo"
    install -m 0644 "$LINUX_ASSETS_DIR/hanvgamepad.desktop" \
        "$deb_root/usr/share/applications/hanvgamepad.desktop"
    render_template "$metainfo_in" \
        "$deb_root/usr/share/metainfo/io.github.lanzeweie.hanvgamepad.metainfo.xml" \
        "@VERSION@" "$APP_VERSION" \
        "@DATE@" "$BUILD_DATE"
    chmod 0644 "$deb_root/usr/share/metainfo/io.github.lanzeweie.hanvgamepad.metainfo.xml"

    # 4. All 13 standard hicolor PNG icon sizes
    local size
    for size in "${ICON_SIZES[@]}"; do
        mkdir -p "$deb_root/usr/share/icons/hicolor/${size}x${size}/apps"
        install -m 0644 "$ICONS_HICOLOR_DIR/${size}x${size}/apps/HanVGamepad.png" \
            "$deb_root/usr/share/icons/hicolor/${size}x${size}/apps/HanVGamepad.png"
    done

    # 5. udev rule and modules-load configuration
    mkdir -p "$deb_root/usr/lib/udev/rules.d" "$deb_root/usr/lib/modules-load.d"
    install -m 0644 "$LINUX_ASSETS_DIR/60-hanvgamepad.rules" \
        "$deb_root/usr/lib/udev/rules.d/60-hanvgamepad.rules"
    install -m 0644 "$LINUX_ASSETS_DIR/hanvgamepad.conf" \
        "$deb_root/usr/lib/modules-load.d/hanvgamepad.conf"

    # 6. License notices
    mkdir -p "$deb_root/usr/share/licenses/hanvgamepad"
    if [ -f "$stage_dir/LICENSE" ]; then
        install -m 0644 "$stage_dir/LICENSE" "$deb_root/usr/share/licenses/hanvgamepad/LICENSE"
    fi
    if [ -f "$stage_dir/LICENSE-ORIGINAL" ]; then
        install -m 0644 "$stage_dir/LICENSE-ORIGINAL" "$deb_root/usr/share/licenses/hanvgamepad/LICENSE-ORIGINAL"
    fi

    # 7. DEBIAN metadata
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

    log "DEB info (dpkg-deb --info):"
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
        log "Cleaning $DIST_DIR ..."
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

    log "Build completed. Output directory: $PACKAGES_DIR"
    ls -lh "$PACKAGES_DIR"
}

main "$@"
