#!/usr/bin/env bash
#
#  gb.sh  —  Geekbench 5 / 6 / 7 服务器一键测试脚本
#
#  用法（一条命令，国内国外通用）：
#    bash <(curl -sL https://gh-proxy.com/https://raw.githubusercontent.com/AL-XJH/GB5-GB7/main/gb.sh)
#
#  自动更新：GitHub Actions 每天检测新版本，更新 versions.tsv 并同步 Release 安装包
#    · 不区分国内外：两级测速（并发探活 + 6 秒 / 16MB 持续抽样），按持续速度排序，失败自动降级
#    · 下载源 = 官方 CDN + GitHub Release + 多个公开 GitHub 加速站
#    · 断点续传 + 动态卡顿检测（按实测速度的 1/4 设下限，最低 50KB/s，连续 20 秒不达标即换源）
#    · 下载后强制校验字节数与 SHA-256，不一致立刻删掉换源重下
#

if [ -z "${BASH_VERSION:-}" ]; then
    echo "错误：请使用 bash 运行本脚本（例如：bash gb.sh）" >&2
    exit 1
fi
if [ "${BASH_VERSINFO[0]:-0}" -lt 4 ]; then
    echo "错误：需要 Bash 4.0 及以上版本（当前 ${BASH_VERSION}）" >&2
    exit 1
fi

SCRIPT_VERSION="v1.2.0"
BUILD_DATE="2026-12-07"

REPO="AL-XJH/GB5-GB7"
RELEASE_TAG="v1"
CDN="https://cdn.geekbench.com"

# 公开 GitHub 加速站：运行时逐个测速，快的排前面，挂的自动排到最后
ACCELERATORS="
https://gh-proxy.com
https://gh-proxy.org
https://ghfast.top
https://ghproxy.net
"

# ---- 版本号（升级版本时：这里 + _gb_meta 里的大小/SHA-256 一起改）----
GB5_VER="5.5.1"
GB6_VER="6.7.1"
GB7_VER="7.1.0"

# ---- 运行期变量 ----
WORK_DIR="$PWD/.gb-bench-cache"
KEEP_FILES=0
KEEP_DIR=0
ASSUME_YES=0
SKIP_SWAP=0
DIRECT_ONLY=0
SELECTED_VERS=""
SCORE_URL=""
SWAP_ADDED=""
ARCH=""
SUDO=""
USE_COLOR=0
SUMMARY_FILE=""
RUN_OK=""
RUN_FAIL=""
CLEANUP_SCORE_DIR=""
CPU_SUMMARY=""

# 避免小数点被欧陆 locale 变成逗号，同时保持 UTF-8 字符处理正常
export LC_NUMERIC=C

##### 颜色 #####
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
    USE_COLOR=1
fi
_c()      { if [ "$USE_COLOR" = 1 ]; then printf '\033[%sm%s\033[0m\n' "$1" "$2"; else printf '%s\n' "$2"; fi; }
_c_err()  { if [ -t 2 ] && [ -z "${NO_COLOR:-}" ]; then printf '\033[%sm%s\033[0m\n' "$1" "$2" >&2; else printf '%s\n' "$2" >&2; fi; }
_red()    { _c "1;31" "$1"; }
_green()  { _c "1;32" "$1"; }
_yellow() { _c "1;33" "$1"; }
_blue()   { _c "1;36" "$1"; }
_gray()   { _c "0;90" "$1"; }
_gray_err(){ _c_err "0;90" "$1"; }

##### 排版辅助（兼容中文双倍宽与跨终端）#####
# 计算终端显示列宽（ASCII 计 1 列，常见中文/全角 3 字节 UTF-8 计 2 列）
_disp_width() {
    local s=$1 total ascii non_ascii old_lc=${LC_ALL:-}
    LC_ALL=C
    total=${#s}
    ascii=$(printf '%s' "$s" | tr -cd '\000-\177')
    non_ascii=$(( total - ${#ascii} ))
    if [ -n "$old_lc" ]; then LC_ALL="$old_lc"; else unset LC_ALL; fi
    printf '%d\n' $(( ${#ascii} + (non_ascii / 3) * 2 ))
}

_repeat_char() {
    local ch=$1 n=$2 i=0 out=""
    [ "$n" -le 0 ] && return 0
    while [ "$i" -lt "$n" ]; do
        out="${out}${ch}"
        i=$((i + 1))
    done
    printf '%s' "$out"
}

_pad_right() {
    local s=$1 target=$2 w pad
    w=$(_disp_width "$s")
    pad=$((target - w))
    [ "$pad" -lt 0 ] && pad=0
    printf '%s%*s' "$s" "$pad" ""
}

_banner_row() {
    local left=$1 right=$2 lw rw gap
    lw=$(_disp_width "$left")
    rw=$(_disp_width "$right")
    gap=$((60 - lw - rw))
    [ "$gap" -lt 2 ] && gap=2
    printf '%s%*s%s\n' "$left" "$gap" "" "$right"
}

##### 横幅 #####
_banner() {
    local line1 line2
    line1=$(_banner_row "  Geekbench 5 / 6 / 7  服务器一键测试" "${SCRIPT_VERSION}  ")
    line2=$(_banner_row "  GB5 ${GB5_VER}  |  GB6 ${GB6_VER}  |  GB7 ${GB7_VER}" "${BUILD_DATE}  ")
    echo
    _blue "════════════════════════════════════════════════════════════"
    _blue "$line1"
    _gray "$line2"
    _blue "════════════════════════════════════════════════════════════"
    echo
}

##### 帮助 #####
_usage() {
    cat <<EOF
用法: bash gb.sh [选项]

  -v, --version LIST   要测的版本：5 / 6 / 7 / all，可逗号组合（如 5,7）
                       不指定时交互选择；非交互环境默认 6
  -d, --direct         只用官方 CDN / GitHub 直连，不走加速站
  -S, --score URL      只读取某个在线结果页的分数（不跑测试）
  -s, --skip-swap      跳过内存 / Swap 检测
  -k, --keep           保留安装包与解压目录（默认测完全部删除）
  -y, --yes            全部自动确认（非交互）
  -h, --help           显示本帮助

示例:
  bash gb.sh                 交互选择版本
  bash gb.sh -v 7            只测 GB7
  bash gb.sh -v all -y       5/6/7 全测，全自动
  bash gb.sh -v 6 -d         只走直连，不用加速站

下载源: 官方 CDN + GitHub Release + 公开加速站（启动时并发测速，自动排序）
默认跑完清理干净，本机不留任何文件（-k 可保留并支持下次复用缓存）
EOF
}

##### 参数解析 #####
_need_arg() {
    if [ "$2" -lt 2 ] || [ -z "${3:-}" ]; then
        _red "参数 ${1} 缺少值"
        echo
        _usage
        exit 1
    fi
}

_parse_args() {
    while [ $# -gt 0 ]; do
        case "$1" in
            -v|--version)
                _need_arg "$1" "$#" "${2:-}"
                SELECTED_VERS="$2"; shift 2 ;;
            --version=*)
                SELECTED_VERS="${1#*=}"
                [ -n "$SELECTED_VERS" ] || { _red "参数 --version= 不能为空"; exit 1; }
                shift ;;
            -d|--direct)    DIRECT_ONLY=1; shift ;;
            -S|--score)
                _need_arg "$1" "$#" "${2:-}"
                SCORE_URL="$2"; shift 2 ;;
            --score=*)
                SCORE_URL="${1#*=}"
                [ -n "$SCORE_URL" ] || { _red "参数 --score= 不能为空"; exit 1; }
                shift ;;
            -s|--skip-swap) SKIP_SWAP=1; shift ;;
            -k|--keep)      KEEP_FILES=1; shift ;;
            -y|--yes)       ASSUME_YES=1; shift ;;
            -h|--help)      _usage; exit 0 ;;
            *) _red "未知参数：$1"; echo; _usage; exit 1 ;;
        esac
    done
}

##### 交互读取（兼容 bash <(curl ...) 与无控制终端场景）#####
_has_tty() { (exec < /dev/tty) 2>/dev/null; }
_is_tty()  { [ -t 0 ] && _has_tty; }

_read() {
    local __var=$1 __prompt=$2 __def=${3:-}
    printf '%s' "$__prompt"
    if _has_tty; then
        IFS= read -r "$__var" < /dev/tty || printf -v "$__var" '%s' "$__def"
    else
        IFS= read -r "$__var" || printf -v "$__var" '%s' "$__def"
    fi
    [ -z "${!__var}" ] && printf -v "$__var" '%s' "$__def"
    return 0
}

##### 选择版本 #####
_pick_versions() {
    case "$SELECTED_VERS" in
        "") ;;
        all|ALL) SELECTED_VERS="5 6 7"; return 0 ;;
        *) SELECTED_VERS=$(printf '%s' "$SELECTED_VERS" | tr ',' ' '); return 0 ;;
    esac

    if ! _is_tty || [ "$ASSUME_YES" = 1 ]; then
        SELECTED_VERS="6"
        return 0
    fi

    echo "  请选择要运行的 Geekbench 版本："
    echo
    echo "    1) Geekbench 5   (${GB5_VER} · 老平台对照)"
    echo "    2) Geekbench 6   (${GB6_VER} · 当前主流)"
    echo "    3) Geekbench 7   (${GB7_VER} · 最新标准)"
    echo "    4) 全部测试      (5 + 6 + 7)"
    echo

    local choice
    while true; do
        _read choice "  请输入序号 [1-4，默认 2]: " "2"
        case "$choice" in
            1|5) SELECTED_VERS="5"; break ;;
            2|6) SELECTED_VERS="6"; break ;;
            3|7) SELECTED_VERS="7"; break ;;
            4|all|ALL) SELECTED_VERS="5 6 7"; break ;;
            *) _red "  无效选项：${choice}，请输入 1-4（或版本号 5/6/7）" ;;
        esac
    done
    echo
}

##### 版本列表校验 #####
_validate_versions() {
    local v out=""
    for v in $SELECTED_VERS; do
        case "$v" in
            5|6|7) out="$out $v" ;;
            *) _red "无效版本：$v（只支持 5 / 6 / 7 / all）"; exit 1 ;;
        esac
    done
    SELECTED_VERS=$(printf '%s\n' $out | sort -u | tr '\n' ' ' | sed 's/ *$//')
    [ -z "$SELECTED_VERS" ] && { _red "未选择任何版本"; exit 1; }
}

##### 系统与架构 #####
_check_os() {
    local os
    os=$(uname -s 2>/dev/null || echo "")
    if [ "$os" != "Linux" ]; then
        _red "只支持 Linux 系统（当前 ${os:-未知}）"
        exit 1
    fi
}

_check_arch() {
    local bits=""
    if _have getconf; then
        bits=$(getconf LONG_BIT 2>/dev/null || true)
        if [ -n "$bits" ] && [ "$bits" != "64" ]; then
            _red "只支持 64 位系统（当前 $(uname -m)）"
            exit 1
        fi
    fi
    case "$(uname -m)" in
        x86_64|amd64)  ARCH="x86_64";  _blue "  系统架构：x86_64" ;;
        aarch64|arm64) ARCH="aarch64"; _blue "  系统架构：aarch64（ARM 预览版）" ;;
        riscv64)       ARCH="riscv64"; _blue "  系统架构：riscv64（RISC-V 预览版）" ;;
        *) _red "不支持的架构：$(uname -m)（仅 x86_64 / aarch64 / riscv64）"; exit 1 ;;
    esac
}

##### 动态版本表（运行时从仓库拉 versions.tsv，拉不到就用内置表）#####
declare -A GB_META=()
VERSIONS_SRC="内置兜底"

_load_versions() {
    local u data major arch fname size sha v f nv
    local -a urls=()
    if [ "$DIRECT_ONLY" = 1 ]; then
        urls=("https://raw.githubusercontent.com/${REPO}/main/versions.tsv")
    else
        # 优先使用已验证稳定的加速站与直连，缩短阻塞等待
        for u in https://gh-proxy.org https://gh-proxy.com https://ghfast.top; do
            urls+=("${u}/https://raw.githubusercontent.com/${REPO}/main/versions.tsv")
        done
        urls+=("https://raw.githubusercontent.com/${REPO}/main/versions.tsv")
    fi

    for u in "${urls[@]}"; do
        data=$(curl -fsSL --max-time 5 --connect-timeout 3 "$u" 2>/dev/null) || continue
        data=$(printf '%s' "$data" | tr -d '\r')
        [ -n "$data" ] || continue
        printf '%s\n' "$data" | awk -F'\t' '
            NF==5 && $1 ~ /^[567]$/ && $4 ~ /^[0-9]+$/ && $5 ~ /^[0-9a-fA-F]{64}$/ { ok=1 }
            END { exit !ok }
        ' || continue
        while IFS=$'\t' read -r major arch fname size sha; do
            case "$major" in 5|6|7) ;; *) continue ;; esac
            [[ "$size" =~ ^[0-9]+$ ]] || continue
            [[ "$sha" =~ ^[0-9a-fA-F]{64}$ ]] || continue
            GB_META["${major}:${arch}"]="${fname} ${size} ${sha}"
        done <<< "$data"
        for v in 5 6 7; do
            f=${GB_META["${v}:${ARCH:-x86_64}"]:-${GB_META["${v}:x86_64"]:-}}
            [ -n "$f" ] || continue
            f=${f%% *}
            nv=$(printf '%s' "$f" | sed -nE 's/.*Geekbench-([0-9][0-9.]*)-Linux.*/\1/p')
            [ -n "$nv" ] && printf -v "GB${v}_VER" '%s' "$nv"
        done
        VERSIONS_SRC="在线"
        return 0
    done
    return 1
}

##### 元数据：文件名 字节数 sha256 #####
_gb_meta() {
    local key="$1:$ARCH"
    if [ -n "${GB_META[$key]:-}" ]; then
        printf '%s\n' "${GB_META[$key]}"
        return 0
    fi
    case "$key" in
        5:x86_64)  echo "Geekbench-${GB5_VER}-Linux.tar.gz 93199992 32037e55c3dc8f360fe16b7fbb188d31387ea75980e48d8cf028330e3239c404" ;;
        5:aarch64) echo "Geekbench-${GB5_VER}-LinuxARMPreview.tar.gz 111581640 9eb3ca9ec32abf0ebe1c64002b19108bfea53c411c6b556b0c2689514b8cbd6f" ;;
        5:riscv64) echo "Geekbench-${GB5_VER}-LinuxRISCVPreview.tar.gz 90517700 65070301ccedd33bfd4797a19e9d28991fe719cc38570dbc445b8355a5b9bc64" ;;
        6:x86_64)  echo "Geekbench-${GB6_VER}-Linux.tar.gz 228093838 0ddca977deb6d9db4bd866485f9408e72e2869d0dea0737b18d4bfe472858ace" ;;
        6:aarch64) echo "Geekbench-${GB6_VER}-LinuxARMPreview.tar.gz 192088662 6e59acb83e6dea3671e2e295365fc37c40fdd280cdbddd50acf248910e14a0e3" ;;
        6:riscv64) echo "Geekbench-${GB6_VER}-LinuxRISCVPreview.tar.gz 224502681 4c1c8d78baaa1eb9eb2dc5ff99e5cdcba12fbde6dfd3fc569d4a2177f4f08809" ;;
        7:x86_64)  echo "Geekbench-${GB7_VER}-Linux.tar.gz 484515924 411b72a9c851b69e6f91d390649d419e2e625f475e3983880169651ca27a8672" ;;
        7:aarch64) echo "Geekbench-${GB7_VER}-LinuxARMPreview.tar.gz 419635785 bb6abc61a68a9b33fecf1f3c0b800050dd76e93666a13eaabfa52cbd26ad3319" ;;
        7:riscv64) echo "Geekbench-${GB7_VER}-LinuxRISCVPreview.tar.gz 461236273 4817e35d5e943d8d006fa7c63a69d2aeb9e9eab8d5faa676915f2cbe9ee1ffc3" ;;
        *) return 1 ;;
    esac
}

_mem_need() { case "$1" in 5) echo 1280 ;; 6) echo 2048 ;; 7) echo 4096 ;; esac; }

##### 体积显示 #####
_hr() {
    if command -v numfmt >/dev/null 2>&1; then
        numfmt --to=iec --suffix=B "$1" 2>/dev/null || echo "${1}B"
    else
        awk -v s="$1" 'BEGIN{split("B KiB MiB GiB TiB",u," ");i=1;while(s>=1024&&i<5){s/=1024;i++}printf "%.1f%s\n",s,u[i]}'
    fi
}

_fmt_dur() {
    local d=$1
    if [ "$d" -ge 60 ]; then
        printf '%d 分 %d 秒' $((d / 60)) $((d % 60))
    else
        printf '%d 秒' "$d"
    fi
}

##### 依赖与权限 #####
_have() { command -v "$1" >/dev/null 2>&1; }

_init_priv() {
    if [ "$(id -u)" -eq 0 ]; then
        SUDO=""
    elif _have sudo; then
        SUDO="sudo"
    else
        SUDO=""
    fi
}

_can_elevate() {
    [ "$(id -u)" -eq 0 ] || [ -n "$SUDO" ]
}

_ensure_deps() {
    local c missing="" pkgs=""
    for c in curl tar gzip sha256sum; do _have "$c" || missing="$missing $c"; done
    if [ -n "$missing" ]; then
        if ! _can_elevate; then
            _red "缺少依赖：${missing}（非 root 且无 sudo，请手动安装后重试）"
            exit 1
        fi
        _yellow "  缺少依赖：${missing}，尝试自动安装…"
        case " $missing " in *" curl "*) pkgs="$pkgs curl" ;; esac
        case " $missing " in *" tar "*)  pkgs="$pkgs tar" ;; esac
        case " $missing " in *" gzip "*) pkgs="$pkgs gzip" ;; esac
        case " $missing " in *" sha256sum "*) pkgs="$pkgs coreutils" ;; esac
        if _have apt-get; then
            $SUDO env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq $pkgs 2>/dev/null \
                || { $SUDO apt-get update -qq && $SUDO env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq $pkgs; }
        elif _have dnf;    then $SUDO dnf install -y $pkgs
        elif _have yum;    then $SUDO yum install -y $pkgs
        elif _have apk;    then $SUDO apk add --no-cache $pkgs
        elif _have pacman; then $SUDO pacman -Sy --noconfirm $pkgs
        else _red "无法自动安装，请手动安装：$missing"; exit 1; fi
    fi
    for c in curl tar gzip sha256sum awk sed grep; do
        _have "$c" || { _red "缺少命令 $c，请安装后重试"; exit 1; }
    done
}

##### 候选下载源（未排序）#####
_pool() {
    local f=$1 rel acc
    rel="https://github.com/${REPO}/releases/download/${RELEASE_TAG}/${f}"
    if [ "$DIRECT_ONLY" = 1 ]; then
        printf '%s\n%s\n' "$rel" "$CDN/$f"
        return 0
    fi
    for acc in $ACCELERATORS; do
        printf '%s/%s\n' "$acc" "$rel"
    done
    printf '%s\n%s\n' "$rel" "$CDN/$f"
}

##### 单源测速：抽一小段算持续速度（输出字节/秒，失败为 0）#####
_probe() {
    local url=$1 maxb=${2:-196607} maxt=${3:-5} out code size time ctype
    # 不设 --max-filesize，避免不支持 Range 的代理因返回完整 Content-Length 而被直接误杀
    out=$(curl -sL --max-time "$maxt" --connect-timeout 4 \
               -r "0-${maxb}" \
               -o /dev/null -w '%{http_code} %{size_download} %{time_total} %{content_type}' "$url" 2>/dev/null)
    read -r code size time ctype <<< "$out"
    size=${size%.*}
    size=${size:-0}
    case "$code" in 200|206) ;; *) echo 0; return 0 ;; esac
    case "${ctype,,}" in
        text/html*|text/plain*|application/json*|application/xml*)
            echo 0; return 0 ;;
    esac
    [ "$size" -gt 0 ] 2>/dev/null || { echo 0; return 0; }
    # 若服务器返回 200 完整响应却瞬间结束且远小于抽样阈值，说明返回了异常小文件/错误页
    if [ "$code" = "200" ] && [ "$size" -lt "$maxb" ] && awk -v t="${time:-0}" -v m="$maxt" 'BEGIN{exit !(t < m - 0.5)}'; then
        echo 0; return 0
    fi
    awk -v s="$size" -v t="${time:-0}" 'BEGIN{ if (t <= 0) t = 0.001; printf "%.0f\n", s/t }'
}

##### 两级测速：并发探活 + 前 3 名顺序抽 6 秒 / 16MB 看持续速度 #####
# 输出：<字节/秒>|<URL>，按速度从快到慢
_rank_sources() {
    local fname=$1 cache="$WORK_DIR/.src-order.${fname}"
    if [ -s "$cache" ]; then cat "$cache"; return 0; fi

    local -a pool=()
    local u
    while IFS= read -r u; do [ -n "$u" ] && pool+=("$u"); done < <(_pool "$fname")
    [ ${#pool[@]} -eq 0 ] && return 1

    # 第一轮：并发 192KB 探活，把挂掉 / 超时 / 403 / 错误页先剔掉
    local tmpd="$WORK_DIR/.probe.$$"
    mkdir -p "$tmpd" || return 1
    local i=0
    for u in "${pool[@]}"; do
        i=$((i + 1))
        ( _probe "$u" 196607 5 > "$tmpd/$i" 2>/dev/null ) &
    done
    wait

    local -a stage1=()
    i=0
    for u in "${pool[@]}"; do
        i=$((i + 1))
        local sp=0
        [ -s "$tmpd/$i" ] && sp=$(awk 'NR==1{print $1+0}' "$tmpd/$i")
        stage1+=("${sp}|$u")
    done
    rm -rf "$tmpd"

    # 第二轮：对前 3 名顺序抽 16MB / 6 秒（并发会互相抢带宽，测出来不准）
    local -a ranked=() dead=()
    local line sp1 url sp2 n=0
    while IFS='|' read -r sp1 url; do
        if [ "${sp1:-0}" -le 0 ]; then
            dead+=("0|$url")   # 探活失败的排到最后，仍然保留一次机会
            continue
        fi
        n=$((n + 1))
        if [ "$n" -le 3 ]; then
            sp2=$(_probe "$url" 16777215 6)
            ranked+=("${sp2:-0}|${sp1}|$url")
        else
            # 没进第二轮的，按第一轮成绩折算排在后面
            ranked+=("$(( sp1 / 4 ))|${sp1}|$url")
        fi
    done < <(printf '%s\n' "${stage1[@]}" | sort -t'|' -k1,1nr)

    if [ ${#ranked[@]} -eq 0 ]; then
        printf '%s\n' "${pool[@]}" | while IFS= read -r u; do printf '0|%s\n' "$u"; done > "$cache"
        cat "$cache"
        return 0
    fi

    printf '%s\n' "${ranked[@]}" | sort -t'|' -k1,1nr | while IFS='|' read -r key sp1 url; do
        printf '%s|%s\n' "$key" "$url"
    done > "$cache"
    [ ${#dead[@]} -gt 0 ] && printf '%s\n' "${dead[@]}" >> "$cache"

    cat "$cache"
}

##### 工具：文件大小与 gzip 头检查 #####
_file_size() {
    local f=$1
    if stat -c%s "$f" >/dev/null 2>&1; then
        stat -c%s "$f"
    else
        wc -c < "$f" | tr -d ' '
    fi
}

_is_gzip_head() {
    local f=$1 magic=""
    [ -s "$f" ] || return 1
    if _have od; then
        magic=$(od -An -tx1 -N2 "$f" 2>/dev/null | tr -d ' \n')
        [ "$magic" = "1f8b" ]
        return $?
    fi
    gzip -t "$f" >/dev/null 2>&1
}

##### 校验 #####
_verify_pkg() {
    local f=$1 want_size=$2 want_sha=$3 quiet=${4:-0} err=""
    [ -s "$f" ] || err="文件不存在或为空"
    if [ -z "$err" ]; then
        local got_size
        got_size=$(_file_size "$f" 2>/dev/null || echo 0)
        if [ -n "$want_size" ] && [ "$got_size" != "$want_size" ]; then
            err="大小不符：期望 $(_hr "$want_size")，实际 $(_hr "$got_size")"
        fi
    fi
    if [ -z "$err" ]; then
        local got_sha
        got_sha=$(sha256sum "$f" 2>/dev/null | awk '{print $1}')
        [ "$got_sha" != "$want_sha" ] && err="SHA-256 不符：期望 ${want_sha:0:16}…，实际 ${got_sha:0:16}…"
    fi
    if [ -n "$err" ]; then
        [ "$quiet" = 0 ] && _red "  $err"
        return 1
    fi
    return 0
}

##### 单源下载 #####
_curl_dl() {
    local url=$1 dest=$2 limit=${3:-51200}
    local -a opts=(-f -L --connect-timeout 10 --max-time 7200
                   --speed-limit "$limit" --speed-time 20
                   --continue-at - -o "$dest")
    if [ -t 2 ]; then opts+=(--progress-bar); else opts+=(-sS); fi
    curl "${opts[@]}" "$url"
}

##### 多源下载（先摊开测速结果，再按动态下限速度降级）#####
_download() {
    local fname=$1 fsize=$2 fsha=$3 dest=$4
    _gray "  正在测速筛选下载源（约 5~15 秒）…"
    local -a urls=() sps=()
    local u sp
    while IFS='|' read -r sp u; do
        [ -n "$u" ] && { urls+=("$u"); sps+=("${sp:-0}"); }
    done < <(_rank_sources "$fname")
    local total=${#urls[@]} i=1 rc last_rc=0 idx=0

    [ "$total" -eq 0 ] && { _red "  没有可用下载源"; return 1; }

    _blue "  测速结果（前 3 名 6 秒 / 16MB 持续抽样）："
    idx=0
    while [ "$idx" -lt "$total" ]; do
        local h nm spd_txt
        h=$(printf '%s' "${urls[idx]}" | awk -F/ '{print $3}')
        if [ "$h" = "cdn.geekbench.com" ]; then nm="官方 CDN"; else nm="$h"; fi
        if [ "${sps[idx]:-0}" -gt 0 ]; then
            spd_txt="$(_hr "${sps[idx]}")/s"
        else
            spd_txt="不通"
        fi
        printf '    %-2d %s  %s\n' "$((idx + 1))" "$(_pad_right "$nm" 22)" "$spd_txt"
        idx=$((idx + 1))
    done
    echo

    idx=0
    for u in "${urls[@]}"; do
        local host label lim spd had_partial=0
        host=$(printf '%s' "$u" | awk -F/ '{print $3}')
        if [ "$host" = "cdn.geekbench.com" ]; then label="官方 CDN"; else label="$host"; fi
        spd=${sps[idx]:-0}
        idx=$((idx + 1))

        # 按该源实测速度的 1/4 设动态下限，限幅 [50KB/s, 1MB/s]；未测出速度时用 50KB/s
        if [ "$spd" -gt 0 ]; then
            lim=$(( spd / 4 ))
            [ "$lim" -lt 51200 ] && lim=51200
            [ "$lim" -gt 1048576 ] && lim=1048576
        else
            lim=51200
        fi

        # 续传前确认已有分片是有效 gzip，避免把 200 HTML 错误页拼进安装包
        if [ -s "$dest" ] && ! _is_gzip_head "$dest"; then
            _yellow "    检测到残留分片非 gzip 格式，已清理重下"
            rm -f "$dest"
        fi
        [ -s "$dest" ] && had_partial=1

        _blue "  源 ${i}/${total}：${label}"
        [ "$had_partial" = 1 ] && _gray "    续传已有分片 $(_hr "$(_file_size "$dest")") / $(_hr "$fsize")"
        _gray "    目标 $(_hr "$fsize")，低于 $(_hr "$lim")/s 持续 20 秒即换源"

        rc=0
        local attempt
        for attempt in 1 2; do
            _curl_dl "$u" "$dest" "$lim"; rc=$?
            [ $rc -eq 0 ] && break
            case $rc in
                22) _red "    该源无此文件或拒绝访问（HTTP 错误），换源"; break ;;
                33) _gray "    该源不支持断点续传，从头下载"; rm -f "$dest"; had_partial=0 ;;
                6|7) _red "    域名解析 / 连接失败，换源"; break ;;
                18) _yellow "    传输中断（分片保留），重试 ${attempt}/2"; sleep 2 ;;
                28) _yellow "    速度掉到 $(_hr "$lim")/s 以下，换源（分片保留）"; break ;;
                *)  _yellow "    curl 退出码 $rc，重试 ${attempt}/2"; sleep 2 ;;
            esac
        done

        if [ $rc -eq 0 ]; then
            if _verify_pkg "$dest" "$fsize" "$fsha" 1; then
                _green "  ✓ 下载完成，大小与 SHA-256 校验通过"
                return 0
            fi
            _red "    校验不通过，删掉重下"
            rm -f "$dest"
        else
            _red "    源 ${i}/${total} 失败（退出码 ${rc}）"
            # 如果之前已经下了一半有效分片（非本次产生），不因当前源 404/502(rc=22) 而销毁旧分片
            if [ $rc -eq 22 ] && [ "$had_partial" = 0 ]; then
                rm -f "$dest"
            elif [ -s "$dest" ]; then
                if _is_gzip_head "$dest"; then
                    _gray "    已保留分片 $(_hr "$(_file_size "$dest")")，下一个源接着续传"
                else
                    rm -f "$dest"
                fi
            fi
        fi
        last_rc=$rc
        i=$((i + 1))
    done

    _red "  所有下载源均失败（最后退出码 ${last_rc}）"
    echo "  可手动下载后放到 ${WORK_DIR}，再重跑本脚本（可自动校验复用）："
    echo "    curl -fL -C - -o '${fname}' '${CDN}/${fname}'"
    echo "    curl -fL -C - -o '${fname}' 'https://gh-proxy.com/https://github.com/${REPO}/releases/download/${RELEASE_TAG}/${fname}'"
    return 1
}

##### 磁盘 #####
_check_disk() {
    local need_kb=$1 free_kb fstype
    free_kb=$(df -Pk "$WORK_DIR" 2>/dev/null | awk 'NR==2{print $4}')
    fstype=$(df -PT "$WORK_DIR" 2>/dev/null | awk 'NR==2{print $2}')
    if [ "$fstype" = "tmpfs" ] || [ "$fstype" = "ramfs" ]; then
        _yellow "  提示：当前工作目录位于内存盘 (${fstype})，占用空间将直接消耗可用内存"
    fi
    if [ -n "$free_kb" ] && [ "$free_kb" -lt "$need_kb" ]; then
        _yellow "  提示：剩余磁盘 $(_hr $((free_kb * 1024)))，本版本约需 $(_hr $((need_kb * 1024)))"
    fi
}

##### 内存读取（直接读 /proc/meminfo，兼容 BusyBox 与所有 Linux 发行版）#####
_read_mem_mb() {
    awk '
        /^MemTotal:/     { t=$2 }
        /^MemAvailable:/ { a=$2 }
        /^MemFree:/      { f=$2 }
        /^Buffers:/      { b=$2 }
        /^Cached:/       { c=$2 }
        /^SwapFree:/     { s=$2 }
        END {
            if (a == "" && f != "") a = f + b + c
            printf "%d %d %d\n", int(t/1024), int(a/1024), int(s/1024)
        }
    ' /proc/meminfo 2>/dev/null
}

##### Swap #####
_drop_temp_swap() {
    if [ -n "$SWAP_ADDED" ]; then
        $SUDO swapoff "$WORK_DIR/swapfile" 2>/dev/null || true
        rm -f "$WORK_DIR/swapfile"
        SWAP_ADDED=""
    fi
}

_add_swap() {
    local need_mb=$1 avail_mb=$2
    local fstype
    fstype=$(df -PT "$WORK_DIR" 2>/dev/null | awk 'NR==2{print $2}')
    if [ "$fstype" = "tmpfs" ] || [ "$fstype" = "ramfs" ]; then
        _yellow "  ! 工作目录位于 ${fstype}，不支持创建 Swap 文件，跳过"
        return 1
    fi
    if ! _can_elevate; then
        _yellow "  ! 非 root 且无 sudo，无法挂载临时 Swap"
        return 1
    fi

    # 若上一轮已挂过临时 Swap，先安全卸载再重新按当前缺口计算，避免内核泄漏已删除的 swapfile
    _drop_temp_swap
    local _t _a swap_mb
    read -r _t _a swap_mb < <(_read_mem_mb)
    swap_mb=${swap_mb:-0}

    local add=$((need_mb - avail_mb - swap_mb + 256))
    [ "$add" -lt 256 ] && add=256
    local file="$WORK_DIR/swapfile"
    _yellow "  正在添加 ${add}MiB 临时 Swap（测试结束自动移除）…"
    if ! $SUDO fallocate -l "${add}M" "$file" 2>/dev/null; then
        $SUDO dd if=/dev/zero of="$file" bs=1M count="$add" >/dev/null 2>&1 \
            || { _red "  创建 Swap 文件失败"; rm -f "$file"; return 1; }
    fi
    $SUDO chmod 600 "$file"
    $SUDO mkswap "$file" >/dev/null 2>&1 || { _red "  mkswap 失败"; $SUDO rm -f "$file"; return 1; }
    if $SUDO swapon "$file" 2>/dev/null; then SWAP_ADDED=1; return 0; fi
    _red "  swapon 失败"; $SUDO rm -f "$file"; return 1
}

_check_swap() {
    [ "$SKIP_SWAP" = 1 ] && { _gray "  已跳过内存检测（-s）"; return 0; }
    local need_mb mem_mb avail_mb swap_mb total
    need_mb=$(_mem_need "$1")
    read -r mem_mb avail_mb swap_mb < <(_read_mem_mb)
    mem_mb=${mem_mb:-0}; avail_mb=${avail_mb:-0}; swap_mb=${swap_mb:-0}
    total=$((avail_mb + swap_mb))
    _gray "  内存：总计 ${mem_mb}MiB | 可用 ${avail_mb}MiB + 空闲 Swap ${swap_mb}MiB（GB${1} 建议 ≥ ${need_mb}MiB）"
    if [ "$total" -ge "$need_mb" ]; then return 0; fi

    if [ "$ASSUME_YES" = 1 ] || ! _is_tty; then
        _add_swap "$need_mb" "$avail_mb" && _green "  ✓ 已临时增加 Swap" \
            || _yellow "  ! Swap 添加失败，继续测试（可能 OOM 或分数偏低）"
        return 0
    fi

    echo "  当前可用资源 ${total}MiB（GB${1} 建议 ≥ ${need_mb}MiB），可能 OOM 或分数偏低。"
    echo "    1) 自动添加临时 Swap（测完自动移除，推荐）"
    echo "    2) 直接开跑，不加 Swap"
    local choice
    _read choice "  请选择 [默认 1]: " "1"
    [ "$choice" = "2" ] && return 0
    _add_swap "$need_mb" "$avail_mb" && _green "  ✓ 已临时增加 Swap" || _yellow "  ! Swap 添加失败"
    return 0
}

##### 运行 #####
_run_bench() {
    local dir=$1 launcher=$2 out=$3 rc
    if echo "" | grep --line-buffered "" >/dev/null 2>&1 && echo "" | sed -u '' >/dev/null 2>&1; then
        ( cd "$dir" && exec ./"$launcher" --cpu ) 2>&1 \
            | tee "$out" \
            | grep --line-buffered -vE '^\[[0-9]+/[0-9]+:(WARNING|ERROR)\]' \
            | sed -u 's/\r$//'
    else
        ( cd "$dir" && exec ./"$launcher" --cpu ) 2>&1 \
            | tee "$out" \
            | awk '!/^\[[0-9]+\/[0-9]+:(WARNING|ERROR)\]/{ sub(/\r$/, ""); print; fflush() }'
    fi
    rc=${PIPESTATUS[0]}
    return $rc
}

##### 解析与 URL 编码 #####
_parse_scores() {
    awk '
        { gsub(/\r/, "") }
        /^(Geekbench [0-9]+ Score|Benchmark Summary)/ { inblk=1; next }
        inblk && /Single-Core Score/ { s=$NF }
        inblk && /Multi-Core Score/  { m=$NF }
        END { if (s != "") printf "%s %s\n", s, (m==""?"-":m) }
    ' "$1"
}

_parse_links() {
    local url claim
    url=$(tr -d '\r' < "$1" | grep -oE 'https://browser\.geekbench\.com/v[0-9]+/cpu/[0-9]+' | head -1)
    claim=$(tr -d '\r' < "$1" | grep -oE 'https://browser\.geekbench\.com/v[0-9]+/cpu/[0-9]+/claim\?key=[0-9]+' | head -1)
    printf '%s|%s\n' "$url" "$claim"
}

_parse_cpu_name() {
    awk '{ gsub(/\r/, "") } /^[[:space:]]+Name[[:space:]]/{sub(/^[[:space:]]+Name[[:space:]]+/,""); sub(/[[:space:]]+$/,""); print; exit}' "$1"
}

_url_encode() {
    LC_ALL=C awk -v s="$1" 'BEGIN {
        for (i = 0; i < 256; i++) ord[sprintf("%c", i)] = i
        out = ""
        n = length(s)
        for (i = 1; i <= n; i++) {
            c = substr(s, i, 1)
            if (c ~ /^[A-Za-z0-9._~-]$/) out = out c
            else out = out sprintf("%%%02X", ord[c])
        }
        print out
    }'
}

##### 终端没给分数时（GB5/GB6 只输出链接），去在线页面取 #####
# 三级兜底：直连页面 → microlink（CSS 选择器服务端抓取）→ r.jina.ai 文本镜像
_fetch_scores_microlink() {
    local url=$1 enc out s m
    enc=$(_url_encode "$url")
    out=$(curl -s --max-time 40 --connect-timeout 8 \
        "https://api.microlink.io/?url=${enc}&meta=false&data.s.selector=.score&data.s.attr=text&data.m.selector=.score-container%3Anth-of-type%282%29%20.score&data.m.attr=text" \
        2>/dev/null)
    case "$out" in *'"status":"success"'*) ;; *) return 1 ;; esac
    s=$(printf '%s' "$out" | grep -oE '"s"[[:space:]]*:[[:space:]]*"?[0-9,]+"?' | head -1 | tr -cd '0-9')
    m=$(printf '%s' "$out" | grep -oE '"m"[[:space:]]*:[[:space:]]*"?[0-9,]+"?' | head -1 | tr -cd '0-9')
    [ -n "$s" ] && [ -n "$m" ] && { printf '%s %s\n' "$s" "$m"; return 0; }
    return 1
}

_fetch_scores_via_reader() {
    local url=$1 txt attempt
    for attempt in 1 2; do
        txt=$(curl -s --max-time 60 --connect-timeout 10 "https://r.jina.ai/${url}" 2>/dev/null)
        [ -n "$txt" ] && break
        sleep 2
    done
    [ -n "$txt" ] || return 1
    printf '%s\n' "$txt" | awk -F'|' '
        /^\| *Single-Core Score/ { s=$3; gsub(/[^0-9]/, "", s) }
        /^\| *Multi-Core Score/  { m=$3; gsub(/[^0-9]/, "", m) }
        END { if (s != "" && m != "") print s " " m }
    '
}

_fetch_online_scores() {
    local url=$1 tmpdir=${2:-$WORK_DIR}
    local html="$tmpdir/.page.html" out s m
    local ua="Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    # 去掉 /claim?... 后缀，确保抓取页面正文
    url=$(printf '%s' "$url" | sed -E 's#/claim(\?.*)?$##')
    rm -f "$html"
    if curl -fsSL --max-time 20 --connect-timeout 8 -A "$ua" \
            -H 'Accept: text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8' \
            -H 'Accept-Language: en-US,en;q=0.9' --compressed \
            -o "$html" "$url" 2>/dev/null && [ -s "$html" ]; then
        out=$(grep -oE "class=['\"]score['\"][^>]*>[[:space:]]*[0-9]+" "$html" 2>/dev/null \
              | grep -oE '[0-9]+$' | head -2 | tr '\n' ' ' | sed 's/ *$//')
        rm -f "$html"
        read -r s m <<< "$out"
        if [ -n "$s" ] && [ -n "$m" ]; then
            printf '%s %s\n' "$s" "$m"
            return 0
        fi
    fi
    rm -f "$html"
    _gray_err "  直连页面被拦，改用第三方抓取服务…"
    out=$(_fetch_scores_microlink "$url")
    [ -n "$out" ] && { printf '%s\n' "$out"; return 0; }
    out=$(_fetch_scores_via_reader "$url")
    [ -n "$out" ] && { printf '%s\n' "$out"; return 0; }
    return 1
}

##### 失败原因提示 #####
_show_fail_hint() {
    local log=$1 ver=${2:-5} rc=${3:-0}
    local oom=""
    if _have dmesg; then
        oom=$(dmesg 2>/dev/null | tail -40 | grep -iE 'killed process|out of memory' | tail -1 || true)
        if [ -z "$oom" ] && _can_elevate && [ -n "$SUDO" ]; then
            oom=$($SUDO -n dmesg 2>/dev/null | tail -40 | grep -iE 'killed process|out of memory' | tail -1 || true)
        fi
    fi
    if [ -n "$oom" ]; then
        _red "  内核日志显示内存不足：${oom}"
        _gray "  建议：加 Swap（去掉 -s 让脚本自动加）或换更大内存的机器"
    fi
    if [ "$rc" -eq 255 ]; then
        _red "  退出码 255：子进程被杀或启动失败（配合上面内核日志看，通常是 OOM）"
    elif [ "$rc" -gt 128 ] && [ "$rc" -lt 160 ]; then
        local sig=$((rc - 128))
        case "$sig" in
            9)  _red "  退出码 ${rc}：进程被 SIGKILL 杀掉，基本可以确定是内存不足（OOM）" ;;
            11) _red "  退出码 ${rc}：段错误（SIGSEGV）" ;;
            15) _red "  退出码 ${rc}：被 SIGTERM 终止" ;;
            *)  _red "  退出码 ${rc}：被信号 ${sig} 终止" ;;
        esac
    fi
    local mem avail _swap
    read -r mem avail _swap < <(_read_mem_mb)
    [ "${mem:-0}" -gt 0 ] && _gray "  总内存 ${mem}MiB，当前可用 ${avail}MiB（GB${ver} 建议 ≥ $(_mem_need "$ver")MiB 可用）"
    _gray "  完整日志：${log}（已保留，排查完 rm -rf \"${WORK_DIR}\" 清掉即可）"
}

##### 单版本 #####
_do_one() {
    local ver=$1
    local meta fname fsize fsha folder launcher
    meta=$(_gb_meta "$ver") || { _red "内部错误：缺 GB${ver}/${ARCH} 元数据"; return 1; }
    read -r fname fsize fsha <<< "$meta"
    folder="${fname%.tar.gz}"
    launcher="geekbench${ver}"

    echo
    _blue "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    _blue "  Geekbench ${ver}   ${fname}"
    _blue "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

    _check_disk $(( (fsize / 1024) * 3 ))

    if _verify_pkg "$WORK_DIR/$fname" "$fsize" "$fsha" 1 2>/dev/null; then
        _green "  ✓ 本地已有安装包，校验通过，跳过下载"
    else
        rm -f "$WORK_DIR/$fname"
        _download "$fname" "$fsize" "$fsha" "$WORK_DIR/$fname" || return 1
    fi

    rm -rf "${WORK_DIR:?}/$folder"
    _gray "  解压安装包…"
    tar -xzf "$WORK_DIR/$fname" -C "$WORK_DIR" || { _red "  解压失败，文件可能损坏"; rm -f "$WORK_DIR/$fname"; return 1; }
    [ -x "$WORK_DIR/$folder/$launcher" ] || { _red "  未找到可执行文件 ${launcher}"; return 1; }

    # 非保留模式下解压完立刻删压缩包，避免连测 5/6/7 时多份大包堆积占用磁盘
    if [ "$KEEP_FILES" = 0 ]; then
        rm -f "$WORK_DIR/$fname"
    fi

    _check_swap "$ver"

    local threads
    threads=$(nproc 2>/dev/null || grep -c '^processor' /proc/cpuinfo 2>/dev/null || echo '?')
    echo
    _yellow "  ▶ 测试开始（${threads} 线程）："
    echo
    local t0 t1 dur
    t0=$(date +%s)
    local bench_rc
    _run_bench "$WORK_DIR/$folder" "$launcher" "$WORK_DIR/result-gb${ver}.txt"
    bench_rc=$?

    local scores single multi links url claim cpu k
    links=$(_parse_links "$WORK_DIR/result-gb${ver}.txt")
    url=${links%%|*}
    claim=${links##*|}
    scores=$(_parse_scores "$WORK_DIR/result-gb${ver}.txt")

    if [ "$bench_rc" -ne 0 ]; then
        _red "  测试进程异常退出（退出码 ${bench_rc}）"
        echo "  ── 输出末尾 ──────────────────────────────────────────────"
        tail -12 "$WORK_DIR/result-gb${ver}.txt" 2>/dev/null | sed 's/^/    /'
        echo "  ──────────────────────────────────────────────────────────"
        if [ -n "$url" ]; then
            _yellow "  但结果已上传成功，继续读取分数"
        elif [ -n "$scores" ]; then
            _yellow "  未成功上传（可能无 IPv4 出口），但已取得本地分数"
        else
            KEEP_DIR=1
            _red "  没有拿到分数或结果链接，按失败处理"
            _show_fail_hint "$WORK_DIR/result-gb${ver}.txt" "$ver" "$bench_rc"
            return 1
        fi
    fi
    t1=$(date +%s); dur=$((t1 - t0))

    if [ -z "$scores" ] && [ -n "$url" ]; then
        _gray "  程序未直接打印分数，改从在线页面读取…"
        scores=$(_fetch_online_scores "$url")
    fi
    read -r single multi <<< "$scores"
    cpu=$(_parse_cpu_name "$WORK_DIR/result-gb${ver}.txt")
    [ -n "$cpu" ] && CPU_SUMMARY="${cpu} (${threads} 线程)"

    local dur_str title dashes
    dur_str=$(_fmt_dur "$dur")
    title="Geekbench ${ver} 结果"
    dashes=$(_repeat_char "─" $((58 - 4 - $(_disp_width "$title"))))

    echo
    _green "  ╭─ ${title} ${dashes}"
    printf "  │ 单核  %-10s 多核  %s\n" "${single:--}" "${multi:--}"
    printf "  │ 耗时  %s\n" "$dur_str"
    [ -n "$cpu" ]   && printf "  │ 硬件  %s (%s 线程)\n" "$cpu" "$threads"
    [ -n "$url" ]   && printf "  │ 在线  %s\n" "$url"
    [ -n "$claim" ] && printf "  │ 认领  %s\n" "$claim"
    if [ -n "$cpu" ]; then
        k="v${ver}_cpu"
        printf "  │ 对比  https://browser.geekbench.com/search?k=%s&q=%s\n" "$k" "$(_url_encode "$cpu")"
    fi
    _green "  ╰─────────────────────────────────────────────────────────"
    if [ -z "$single" ] && [ -n "$url" ]; then
        _gray "  （本机访问 Geekbench Browser 被拦截，分数点在线链接查看）"
    fi

    printf '%s\t%s\t%s\t%s\t%s\n' \
        "$ver" "${single:--}" "${multi:--}" "$dur_str" "${url:--}" >> "$SUMMARY_FILE"

    if [ "$KEEP_FILES" = 0 ]; then
        rm -rf "${WORK_DIR:?}/$folder"
        _gray "  已清理解压目录"
    fi
    return 0
}

##### 清理 #####
_cleanup() {
    _drop_temp_swap
    if [ -n "$CLEANUP_SCORE_DIR" ] && [ -d "$CLEANUP_SCORE_DIR" ]; then
        rm -rf "${CLEANUP_SCORE_DIR:?}"
    fi
    if [ "$KEEP_FILES" = 0 ] && [ "$KEEP_DIR" = 0 ] && [ -n "$WORK_DIR" ] && [ -d "$WORK_DIR" ]; then
        rm -rf "${WORK_DIR:?}"
    fi
}

##### 清理工作目录中的临时残留（保留已下载压缩包供 -k 缓存复用）#####
_prep_workdir() {
    mkdir -p "$WORK_DIR" || { _red "无法创建工作目录 $WORK_DIR"; exit 1; }
    rm -rf "${WORK_DIR:?}"/.probe.* "$WORK_DIR"/.src-order.* \
           "$WORK_DIR/.summary.txt" "$WORK_DIR/.page.html" \
           "$WORK_DIR"/result-gb*.txt
}

##### 主流程 #####
_main() {
    _parse_args "$@"

    if [ -n "$SCORE_URL" ]; then
        _have curl || { _red "缺少 curl 命令，请先安装"; exit 1; }
        _have awk  || { _red "缺少 awk 命令，请先安装"; exit 1; }
        _have sed  || { _red "缺少 sed 命令，请先安装"; exit 1; }
        CLEANUP_SCORE_DIR=$(mktemp -d) || exit 1
        _banner
        _blue "  读取在线分数：${SCORE_URL}"
        local sc ver single multi
        sc=$(_fetch_online_scores "$SCORE_URL" "$CLEANUP_SCORE_DIR")
        ver=$(printf '%s' "$SCORE_URL" | sed -nE 's#.*/v([0-9]+)/cpu/.*#\1#p')
        read -r single multi <<< "$sc"
        if [ -n "$single" ] && [ -n "$multi" ]; then
            echo
            _green "  Geekbench ${ver:-?}   单核 ${single}   多核 ${multi}"
            echo
            exit 0
        fi
        _red "  取不到：本机访问 Geekbench Browser 被拦，文本镜像也不通"
        _gray "  换个网络（手机热点 / 其它机器）再执行这条命令即可："
        _gray "    bash gb.sh --score ${SCORE_URL}"
        exit 1
    fi

    _banner
    _init_priv
    _check_os
    _ensure_deps
    _check_arch

    _gray "  正在检查版本表…"
    if _have curl; then
        _load_versions || true
    fi
    _blue "  版本表：${VERSIONS_SRC}（GB5 ${GB5_VER} / GB6 ${GB6_VER} / GB7 ${GB7_VER}）"

    _pick_versions
    _validate_versions

    _blue "  测试版本：$(printf '%s' "$SELECTED_VERS" | tr ' ' ',')"
    if [ "$DIRECT_ONLY" = 1 ]; then
        _blue "  下载源：仅直连（官方 CDN / GitHub）"
    else
        _blue "  下载源：官方 CDN + GitHub + 4 个公开加速站（测速排序）"
    fi

    _prep_workdir

    SUMMARY_FILE="$WORK_DIR/.summary.txt"
    : > "$SUMMARY_FILE"

    local v ok_count=0
    for v in $SELECTED_VERS; do
        if _do_one "$v"; then
            RUN_OK="$RUN_OK $v"
            ok_count=$((ok_count + 1))
        else
            RUN_FAIL="$RUN_FAIL $v"
        fi
    done

    echo
    if [ "$ok_count" -ge 2 ] || [ -n "$RUN_FAIL" ]; then
        _blue "══════════════════════════ 汇总对比 ══════════════════════════"
        [ -n "$CPU_SUMMARY" ] && _gray "  设备：${CPU_SUMMARY} | 架构：${ARCH}"
        if [ -s "$SUMMARY_FILE" ]; then
            echo
            printf "  %s %s %s %s %s\n" \
                "$(_pad_right "版本" 6)" "$(_pad_right "单核" 10)" "$(_pad_right "多核" 10)" "$(_pad_right "耗时" 13)" "在线链接"
            printf "  %s %s %s %s %s\n" \
                "$(_pad_right "----" 6)" "$(_pad_right "--------" 10)" "$(_pad_right "--------" 10)" "$(_pad_right "-----------" 13)" "----------------------------"
            while IFS=$'\t' read -r sv ss sm sd su; do
                printf "  %s %s %s %s %s\n" \
                    "$(_pad_right "GB${sv}" 6)" "$(_pad_right "$ss" 10)" "$(_pad_right "$sm" 10)" "$(_pad_right "$sd" 13)" "$su"
            done < "$SUMMARY_FILE"
        fi
        [ -n "$RUN_FAIL" ] && { echo; _red "  失败版本：$(printf '%s' "$RUN_FAIL" | sed 's/^ *//; s/ *$//; s/ /,/g')"; }
        echo
    fi

    if [ "$KEEP_FILES" = 1 ] && [ -d "$WORK_DIR" ]; then
        _gray "  已保留缓存文件：$WORK_DIR（下次运行将自动校验复用）"
    elif [ "$KEEP_DIR" = 1 ] && [ -d "$WORK_DIR" ]; then
        _gray "  测试失败，现场已保留：$WORK_DIR（含 result-gb*.txt）"
    else
        _gray "  已清理临时文件，本机无残留"
    fi
    echo
}

trap '_cleanup' EXIT
trap 'exit 130' INT TERM
_main "$@"
