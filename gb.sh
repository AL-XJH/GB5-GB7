#!/usr/bin/env bash
#
#  gb.sh  —  Geekbench 5 / 6 / 7 服务器一键测试脚本
#
#  用法（一条命令，国内国外通用）：
#    bash <(curl -sL https://gh-proxy.com/https://raw.githubusercontent.com/AL-XJH/GB5-GB7/main/gb.sh)
#
#  自动更新：GitHub Actions 每天检测新版本，更新 versions.tsv 并同步 Release 安装包
#    · 不区分国内外：两级测速（并发探活 + 3MB 持续抽样），按持续速度排序，快的先用，失败自动降级
#    · 下载源 = 官方 CDN + GitHub Release + 多个公开 GitHub 加速站
#    · 断点续传 + 卡顿检测（30 秒低于 50KB/s 立即换源）
#    · 下载后强制校验字节数与 SHA-256，不一致立刻删掉换源重下
#

SCRIPT_VERSION="v1.1.6"
BUILD_DATE="2026-11-04"

REPO="AL-XJH/GB5-GB7"
RELEASE_TAG="v1"
CDN="https://cdn.geekbench.com"

# 公开 GitHub 加速站：运行时逐个测速，快的排前面，挂的自动排到最后
ACCELERATORS="
https://gh-proxy.com
https://gh-proxy.org
https://ghfast.top
https://ghproxy.cn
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

##### 颜色 #####
[ -t 1 ] && USE_COLOR=1
_c() { if [ "$USE_COLOR" = 1 ]; then printf '\033[%sm%s\033[0m\n' "$1" "$2"; else printf '%s\n' "$2"; fi; }
_red()    { _c "1;31" "$1"; }
_green()  { _c "1;32" "$1"; }
_yellow() { _c "1;33" "$1"; }
_blue()   { _c "1;36" "$1"; }
_gray()   { _c "0;90" "$1"; }

##### 横幅 #####
_banner() {
    echo
    _blue "═════════════════════════════════════════════════════"
    _blue "   Geekbench 5 / 6 / 7  服务器一键测试   ${SCRIPT_VERSION}"
    _blue "═════════════════════════════════════════════════════"
    _gray "   GB5 ${GB5_VER}     GB6 ${GB6_VER}     GB7 ${GB7_VER}     ${BUILD_DATE}"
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
默认跑完清理干净，本机不留任何文件（-k 可保留）
EOF
}

##### 参数解析 #####
_parse_args() {
    while [ $# -gt 0 ]; do
        case "$1" in
            -v|--version)   SELECTED_VERS="${2:-}"; shift 2 ;;
            -d|--direct)    DIRECT_ONLY=1; shift ;;
            -S|--score)     SCORE_URL="${2:-}"; shift 2 ;;
            -s|--skip-swap) SKIP_SWAP=1; shift ;;
            -k|--keep)      KEEP_FILES=1; shift ;;
            -y|--yes)       ASSUME_YES=1; shift ;;
            -h|--help)      _usage; exit 0 ;;
            *) _red "未知参数：$1"; echo; _usage; exit 1 ;;
        esac
    done
}

##### 交互读取（兼容 bash <(curl ...) 场景）#####
_read() {
    local __var=$1 __prompt=$2 __def=${3:-}
    printf '%s' "$__prompt"
    if [ -r /dev/tty ]; then
        IFS= read -r "$__var" < /dev/tty || printf -v "$__var" '%s' "$__def"
    else
        IFS= read -r "$__var" || printf -v "$__var" '%s' "$__def"
    fi
    [ -z "${!__var}" ] && printf -v "$__var" '%s' "$__def"
    return 0
}

_is_tty() { [ -t 0 ] && [ -r /dev/tty ]; }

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

    clear 2>/dev/null || true
    _banner
    echo "  请选择要运行的 Geekbench 版本："
    echo
    echo "    1) Geekbench 5"
    echo "    2) Geekbench 6"
    echo "    3) Geekbench 7"
    echo "    4) 全部"
    echo
    local choice
    _read choice "  请输入序号 [默认 2]: " "2"
    echo
    case "$choice" in
        1) SELECTED_VERS="5" ;;
        3) SELECTED_VERS="7" ;;
        4) SELECTED_VERS="5 6 7" ;;
        *) SELECTED_VERS="6" ;;
    esac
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
    SELECTED_VERS=$(printf '%s\n' $out | sort -u | tr '\n' ' ')
    [ -z "$SELECTED_VERS" ] && { _red "未选择任何版本"; exit 1; }
}

##### 架构 #####
_check_arch() {
    if [ "$(getconf LONG_BIT 2>/dev/null)" != "64" ]; then
        _red "只支持 64 位系统（当前 $(uname -m)）"
        exit 1
    fi
    case "$(uname -m)" in
        x86_64|amd64)  ARCH="x86_64";  _blue "架构：x86_64" ;;
        aarch64|arm64) ARCH="aarch64"; _blue "架构：aarch64（ARM 预览版）" ;;
        riscv64)       ARCH="riscv64"; _blue "架构：riscv64（RISC-V 预览版）" ;;
        *) _red "不支持的架构：$(uname -m)（仅 x86_64 / aarch64 / riscv64）"; exit 1 ;;
    esac
}

##### 动态版本表（运行时从仓库拉 versions.tsv，拉不到就用内置表）#####
declare -A GB_META=()
VERSIONS_SRC="内置"

_load_versions() {
    local u data major arch fname size sha v f nv
    local -a urls=("https://raw.githubusercontent.com/${REPO}/main/versions.tsv")
    if [ "$DIRECT_ONLY" = 0 ]; then
        for u in https://gh-proxy.com https://ghfast.top https://ghproxy.cn; do
            urls+=("${u}/https://raw.githubusercontent.com/${REPO}/main/versions.tsv")
        done
    fi
    for u in "${urls[@]}"; do
        data=$(curl -fsSL --max-time 8 --connect-timeout 5 "$u" 2>/dev/null) || continue
        [ -n "$data" ] || continue
        printf '%s\n' "$data" | awk -F'\t' 'NF==5 && $1 ~ /^[567]$/ {ok=1} END{exit !ok}' || continue
        while IFS=$'\t' read -r major arch fname size sha; do
            [ -n "${major:-}" ] || continue
            [ -n "${sha:-}" ] || continue
            GB_META["${major}:${arch}"]="${fname} ${size} ${sha}"
        done <<< "$data"
        for v in 5 6 7; do
            f=${GB_META["${v}:x86_64"]:-}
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
        numfmt --to=iec --suffix=B "$1" 2>/dev/null || echo "$1B"
    else
        awk -v s="$1" 'BEGIN{split("B KB MB GB TB",u," ");i=1;while(s>=1024&&i<5){s/=1024;i++}printf "%.1f%s\n",s,u[i]}'
    fi
}

##### 依赖 #####
_have() { command -v "$1" >/dev/null 2>&1; }

_ensure_deps() {
    local c missing="" pkgs=""
    for c in curl tar gzip sha256sum; do _have "$c" || missing="$missing $c"; done
    if [ -n "$missing" ]; then
        _yellow "缺少依赖：$missing，尝试自动安装"
        case " $missing " in *" curl "*) pkgs="$pkgs curl" ;; esac
        case " $missing " in *" tar "*)  pkgs="$pkgs tar" ;; esac
        case " $missing " in *" gzip "*) pkgs="$pkgs gzip" ;; esac
        case " $missing " in *" sha256sum "*) pkgs="$pkgs coreutils" ;; esac
        if _have apt-get; then $SUDO env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq $pkgs
        elif _have dnf;   then $SUDO dnf install -y $pkgs
        elif _have yum;   then $SUDO yum install -y $pkgs
        elif _have apk;   then $SUDO apk add --no-cache $pkgs
        elif _have pacman; then $SUDO pacman -Sy --noconfirm $pkgs
        else _red "无法自动安装，请手动安装：$missing"; exit 1; fi
    fi
    for c in curl tar gzip sha256sum awk sed grep free; do
        _have "$c" || { _red "缺少命令 $c，请安装后重试"; exit 1; }
    done
}

_check_priv() {
    if [ "$(id -u)" -eq 0 ]; then SUDO=""
    elif _have sudo; then SUDO="sudo"
    else _red "非 root 且无 sudo：无法添加 Swap，请用 root 运行"; exit 1; fi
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
    local url=$1 maxb=${2:-196607} maxt=${3:-5} out code size time
    out=$(curl -sL --max-time "$maxt" --connect-timeout 4 \
               -r "0-${maxb}" --max-filesize $(( maxb * 2 )) \
               -o /dev/null -w '%{http_code} %{size_download} %{time_total}' "$url" 2>/dev/null)
    code=${out%% *}
    size=$(printf '%s' "$out" | awk '{print $2+0}')
    time=$(printf '%s' "$out" | awk '{print $3+0}')
    case "$code" in 200|206) ;; *) echo 0; return 0 ;; esac
    [ "$size" -gt 0 ] || { echo 0; return 0; }
    awk -v s="$size" -v t="$time" 'BEGIN{ if (t <= 0) t = 1; printf "%d\n", s/t }'
}

##### 两级测速：并发探活 + 前几名顺序抽 8 秒 / 24MB 看持续速度 #####
# 输出：<字节/秒>|<URL>，按速度从快到慢
_rank_sources() {
    local fname=$1 cache="$WORK_DIR/.src-order.${fname}"
    if [ -s "$cache" ]; then cat "$cache"; return 0; fi

    local -a pool=()
    local u
    while IFS= read -r u; do [ -n "$u" ] && pool+=("$u"); done < <(_pool "$fname")
    [ ${#pool[@]} -eq 0 ] && return 1

    # 第一轮：并发 192KB 探活，把挂掉 / 超时 / 403 的先剔掉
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
        stage1+=("$(printf '%09d' "$sp")|$u")
    done
    rm -rf "$tmpd"

    # 第二轮：对前 3 名顺序抽 16MB / 6 秒（并发会互相抢带宽，测出来不准）
    local -a ranked=() dead=()
    local line sp1 url sp2 n=0
    while IFS= read -r line; do
        sp1=${line%%|*}
        url=${line#*|}
        if [ "$((10#$sp1))" -le 0 ]; then
            dead+=("0|$url")   # 探活失败的排到最后，仍然保留一次机会
            continue
        fi
        n=$((n + 1))
        if [ "$n" -le 3 ]; then
            sp2=$(_probe "$url" 16777215 6)
            ranked+=("$(printf '%012d' "${sp2:-0}")|${sp1}|$url")
        else
            # 没进第二轮的，按第一轮成绩折算，排在后面
            ranked+=("$(printf '%012d' "$(( 10#$sp1 / 4 ))")|${sp1}|$url")
        fi
    done < <(printf '%s\n' "${stage1[@]}" | sort -r)

    if [ ${#ranked[@]} -eq 0 ]; then
        printf '%s\n' "${pool[@]}" | while IFS= read -r u; do printf '0|%s\n' "$u"; done > "$cache"
        cat "$cache"
        return 0
    fi

    printf '%s\n' "${ranked[@]}" | sort -r | while IFS='|' read -r key sp1 url; do
        printf '%d|%s\n' "$((10#$key))" "$url"
    done > "$cache"
    [ ${#dead[@]} -gt 0 ] && printf '%s\n' "${dead[@]}" >> "$cache"

    cat "$cache"
}

##### 校验 #####
_verify_pkg() {
    local f=$1 want_size=$2 want_sha=$3 quiet=${4:-0} err=""
    [ -s "$f" ] || err="文件不存在或为空"
    if [ -z "$err" ]; then
        local got_size
        got_size=$(stat -c%s "$f" 2>/dev/null || echo 0)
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

##### 多源下载（先摊开测速结果，再按速度降级）#####
_download() {
    local fname=$1 fsize=$2 fsha=$3 dest=$4
    local -a urls=() sps=()
    local u sp
    while IFS='|' read -r sp u; do
        [ -n "$u" ] && { urls+=("$u"); sps+=("${sp:-0}"); }
    done < <(_rank_sources "$fname")
    local total=${#urls[@]} i=1 rc last_rc=0 idx=0 floor=204800

    [ "$total" -eq 0 ] && { _red "  没有可用下载源"; return 1; }

    _blue "  测速结果（各源 6 秒持续抽样）："
    idx=0
    while [ "$idx" -lt "$total" ]; do
        local h nm
        h=$(printf '%s' "${urls[idx]}" | awk -F/ '{print $3}')
        if [ "$h" = "cdn.geekbench.com" ]; then nm="官方 CDN"; else nm="$h"; fi
        if [ "${sps[idx]:-0}" -gt 0 ]; then
            printf '    %-2d %-24s %s\n' "$((idx + 1))" "$nm" "$(_hr "${sps[idx]}")/s"
        else
            printf '    %-2d %-24s %s\n' "$((idx + 1))" "$nm" "不通"
        fi
        idx=$((idx + 1))
    done
    echo

    idx=0
    for u in "${urls[@]}"; do
        local host label lim spd
        host=$(printf '%s' "$u" | awk -F/ '{print $3}')
        if [ "$host" = "cdn.geekbench.com" ]; then label="官方 CDN"; else label="$host"; fi
        spd=${sps[idx]:-0}
        lim=$floor
        idx=$((idx + 1))

        _blue "  源 ${i}/${total}：${label}"
        [ -s "$dest" ] && _gray "    续传已有分片 $(_hr "$(stat -c%s "$dest")") / $(_hr "$fsize")"
        _gray "    目标 $(_hr "$fsize")，低于 $(_hr "$lim")/s 持续 20 秒即换源"

        rc=0
        local attempt
        for attempt in 1 2; do
            _curl_dl "$u" "$dest" "$lim"; rc=$?
            [ $rc -eq 0 ] && break
            case $rc in
                22) _red "    该源无此文件或拒绝访问（HTTP 错误），换源"; break ;;
                33) _gray "    该源不支持续传，从头下载"; rm -f "$dest" ;;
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
            if [ $rc -eq 22 ]; then
                rm -f "$dest"
            elif [ -s "$dest" ]; then
                _gray "    已保留分片 $(_hr "$(stat -c%s "$dest")")，下一个源接着续传"
            fi
        fi
        last_rc=$rc
        # 全都慢的时候逐步放宽下限，避免把所有源都判死后一个都下不完
        floor=$(( floor / 2 ))
        [ "$floor" -lt 51200 ] && floor=51200
        i=$((i + 1))
    done

    _red "  所有下载源均失败（最后退出码 ${last_rc}）"
    echo "  可手动下载后放到 ${WORK_DIR}，再重跑本脚本："
    echo "    curl -fL -C - -o '${fname}' '${CDN}/${fname}'"
    echo "    curl -fL -C - -o '${fname}' 'https://gh-proxy.com/https://github.com/${REPO}/releases/download/${RELEASE_TAG}/${fname}'"
    return 1
}

##### 磁盘 #####
_check_disk() {
    local need_kb=$1 free_kb
    free_kb=$(df -Pk "$WORK_DIR" 2>/dev/null | awk 'NR==2{print $4}')
    [ -z "$free_kb" ] && return 0
    if [ "$free_kb" -lt "$need_kb" ]; then
        _yellow "  提示：剩余 $(_hr $((free_kb * 1024)))，本版本约需 $(_hr $((need_kb * 1024)))"
    fi
}

##### Swap #####
_add_swap() {
    local need_mb=$1 avail_mb=$2 swap_mb=$3
    local add=$((need_mb - avail_mb - swap_mb + 256))
    [ "$add" -lt 256 ] && add=256
    local file="$WORK_DIR/swapfile"
    rm -f "$file"
    _yellow "  正在添加 ${add}MiB Swap（测试结束自动移除）…"
    if ! fallocate -l "${add}M" "$file" 2>/dev/null; then
        dd if=/dev/zero of="$file" bs=1M count="$add" status=none || { _red "  创建 Swap 文件失败"; return 1; }
    fi
    chmod 600 "$file"
    mkswap "$file" >/dev/null 2>&1 || { _red "  mkswap 失败"; rm -f "$file"; return 1; }
    if swapon "$file" 2>/dev/null; then SWAP_ADDED=1; return 0; fi
    _red "  swapon 失败"; rm -f "$file"; return 1
}

_check_swap() {
    [ "$SKIP_SWAP" = 1 ] && { _gray "  已跳过内存检测（-s）"; return 0; }
    local need_mb mem_mb avail_mb swap_mb total
    need_mb=$(_mem_need "$1")
    mem_mb=$(free -m | awk '/^Mem:/{print $2}')
    avail_mb=$(free -m | awk '/^Mem:/{print $7}')
    swap_mb=$(free -m | awk '/^Swap:/{print $4}')
    [ -z "$avail_mb" ] && avail_mb=$(( mem_mb / 2 ))
    [ -z "$swap_mb" ] && swap_mb=0
    total=$((avail_mb + swap_mb))
    _gray "  总内存 ${mem_mb}MiB，当前可用 ${avail_mb}MiB + 空闲 Swap ${swap_mb}MiB（GB${1} 建议 ≥ ${need_mb}MiB）"
    if [ "$total" -ge "$need_mb" ]; then return 0; fi

    if [ "$ASSUME_YES" = 1 ] || ! _is_tty; then
        _add_swap "$need_mb" "$avail_mb" "$swap_mb" && _green "  ✓ 已临时增加 Swap" \
            || _yellow "  ! Swap 添加失败，继续测试（可能 OOM 或分数偏低）"
        return 0
    fi

    echo "  可用内存 ${avail_mb}MiB（GB${1} 建议 ≥ ${need_mb}MiB），可能 OOM 或分数偏低。"
    echo "    1) 自动添加临时 Swap（测完移除，推荐）"
    echo "    2) 直接测，不管"
    local choice
    _read choice "  请选择 [默认 1]: " "1"
    [ "$choice" = "2" ] && return 0
    _add_swap "$need_mb" "$avail_mb" "$swap_mb" && _green "  ✓ 已临时增加 Swap" || _yellow "  ! Swap 添加失败"
    return 0
}

##### 运行 #####
_run_bench() {
    local dir=$1 launcher=$2 out=$3 rc
    ( cd "$dir" && exec ./"$launcher" --cpu ) 2>&1 \
        | tee "$out" \
        | grep --line-buffered -vE '^\[[0-9]+/[0-9]+:(WARNING|ERROR)\]' \
        | sed -u 's/\r$//'
    rc=${PIPESTATUS[0]}
    return $rc
}

##### 解析 #####
_parse_scores() {
    awk '
        /^(Geekbench [0-9]+ Score|Benchmark Summary)/ { inblk=1; next }
        inblk && /Single-Core Score/ { s=$NF }
        inblk && /Multi-Core Score/  { m=$NF }
        END { if (s != "") printf "%s %s\n", s, (m==""?"-":m) }
    ' "$1"
}

_parse_links() {
    local url claim
    url=$(grep -oE 'https://browser\.geekbench\.com/v[0-9]+/cpu/[0-9]+' "$1" | head -1)
    claim=$(grep -oE 'https://browser\.geekbench\.com/v[0-9]+/cpu/[0-9]+/claim\?key=[0-9]+' "$1" | head -1)
    printf '%s|%s\n' "$url" "$claim"
}

_parse_cpu_name() {
    awk '/^[[:space:]]+Name[[:space:]]/{sub(/^[[:space:]]+Name[[:space:]]+/,""); sub(/[[:space:]]+$/,""); print; exit}' "$1"
}

##### 终端没给分数时（GB5/GB6 只输出链接），去在线页面取 #####
# 三级兜底：直连页面 → microlink（CSS 选择器服务端抓取）→ r.jina.ai 文本镜像
_fetch_scores_microlink() {
    local url=$1 enc out s m
    enc=$(printf '%s' "$url" | sed -e 's/%/%25/g' -e 's/:/%3A/g' -e 's#/#%2F#g' -e 's/?/%3F/g' -e 's/&/%26/g' -e 's/=/%3D/g')
    out=$(curl -s --max-time 40 --connect-timeout 8 \
        "https://api.microlink.io/?url=${enc}&meta=false&data.s.selector=.score&data.s.attr=text&data.m.selector=.score-container%3Anth-of-type%282%29%20.score&data.m.attr=text" \
        2>/dev/null)
    case "$out" in *'"status":"success"'*) ;; *) return 1 ;; esac
    s=$(printf '%s' "$out" | grep -oE '"s":[0-9]+' | head -1 | grep -oE '[0-9]+')
    m=$(printf '%s' "$out" | grep -oE '"m":[0-9]+' | head -1 | grep -oE '[0-9]+')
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
    local url=$1 html="$WORK_DIR/.page.html" out
    local ua="Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    rm -f "$html"
    if ! curl -fsSL --max-time 25 --connect-timeout 8 -A "$ua" \
            -H 'Accept: text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8' \
            -H 'Accept-Language: en-US,en;q=0.9' --compressed \
            -o "$html" "$url" 2>/dev/null; then
        wget -q -4 -U "$ua" -O "$html" "$url" 2>/dev/null || true
    fi
    if [ -s "$html" ]; then
        out=$(grep -oE "class=['\"]score['\"][^>]*>[[:space:]]*[0-9]+" "$html" 2>/dev/null \
              | grep -oE '[0-9]+$' | head -2 | tr '\n' ' ' | sed 's/ $//')
        rm -f "$html"
        [ -n "$out" ] && { printf '%s\n' "$out"; return 0; }
    fi
    printf '\033[0;90m%s\033[0m\n' "  直连页面被拦，改用第三方抓取服务…" >&2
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
    if command -v dmesg >/dev/null 2>&1; then
        oom=$(dmesg 2>/dev/null | tail -40 | grep -iE 'killed process|out of memory' | tail -1)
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
    local mem avail
    mem=$(free -m 2>/dev/null | awk '/^Mem:/{print $2}')
    avail=$(free -m 2>/dev/null | awk '/^Mem:/{print $7}')
    [ -n "$mem" ] && _gray "  总内存 ${mem}MiB，当前可用 ${avail}MiB（GB${ver} 建议 ≥ $(_mem_need "$ver")MiB 可用）"
    _gray "  完整日志：${log}（已保留，排查完 rm -rf \"${WORK_DIR}\" 清掉即可）"
}

##### 单版本 #####
_do_one() {
    local ver=$1
    local meta fname fsize fsha folder launcher
    meta=$(_gb_meta "$ver") || { _red "内部错误：缺 GB${ver}/${ARCH} 元数据"; return 1; }
    fname=$(printf '%s' "$meta" | awk '{print $1}')
    fsize=$(printf '%s' "$meta" | awk '{print $2}')
    fsha=$(printf '%s' "$meta" | awk '{print $3}')
    folder="${fname%.tar.gz}"
    launcher="geekbench${ver}"

    echo
    _blue "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    _blue "  Geekbench ${ver}   ${fname}"
    _blue "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

    _check_disk $(( (fsize / 1024) * 3 ))

    if _verify_pkg "$WORK_DIR/$fname" "$fsize" "$fsha" 1 2>/dev/null; then
        _green "  本地已有安装包，校验通过，跳过下载"
    else
        rm -f "$WORK_DIR/$fname"
        _yellow "  下载中…"
        _download "$fname" "$fsize" "$fsha" "$WORK_DIR/$fname" || return 1
    fi

    rm -rf "${WORK_DIR:?}/$folder"
    _gray "  解压中…"
    tar -xzf "$WORK_DIR/$fname" -C "$WORK_DIR" || { _red "  解压失败，文件可能损坏"; rm -f "$WORK_DIR/$fname"; return 1; }
    [ -x "$WORK_DIR/$folder/$launcher" ] || { _red "  未找到可执行文件 ${launcher}"; return 1; }

    _check_swap "$ver"

    echo
    _yellow "  测试开始（$(nproc 2>/dev/null || echo '?') 线程）："
    echo
    local t0 t1 dur
    t0=$(date +%s)
    local bench_rc
    _run_bench "$WORK_DIR/$folder" "$launcher" "$WORK_DIR/result-gb${ver}.txt"
    bench_rc=$?
    if [ "$bench_rc" -ne 0 ]; then
        _red "  测试进程异常退出（退出码 ${bench_rc}）"
        echo "  ── 输出末尾 ──────────────────────────────────"
        tail -12 "$WORK_DIR/result-gb${ver}.txt" 2>/dev/null | sed 's/^/    /'
        echo "  ─────────────────────────────────────────────"
        if grep -qE 'browser\.geekbench\.com/v[0-9]+/cpu/[0-9]+' "$WORK_DIR/result-gb${ver}.txt"; then
            _yellow "  但结果已上传成功，继续取分数"
        else
            KEEP_DIR=1
            _red "  没有拿到结果链接，按失败处理"
            _show_fail_hint "$WORK_DIR/result-gb${ver}.txt" "$ver" "$bench_rc"
            return 1
        fi
    fi
    t1=$(date +%s); dur=$((t1 - t0))

    local scores single multi links url claim cpu k
    links=$(_parse_links "$WORK_DIR/result-gb${ver}.txt")
    url=${links%%|*}
    claim=${links##*|}
    scores=$(_parse_scores "$WORK_DIR/result-gb${ver}.txt")
    if [ -z "$scores" ] && [ -n "$url" ]; then
        _gray "  程序未输出分数，改从在线页面读取…"
        scores=$(_fetch_online_scores "$url")
    fi
    single=$(printf '%s' "$scores" | awk '{print $1}')
    multi=$(printf '%s' "$scores" | awk '{print $2}')
    cpu=$(_parse_cpu_name "$WORK_DIR/result-gb${ver}.txt")

    echo
    _green "  ┌─ Geekbench ${ver} 结果 ──────────────────────────────────"
    printf "  │ 单核  %-8s   多核  %s\n" "${single:--}" "${multi:--}"
    printf "  │ 耗时  %d 分 %d 秒\n" $((dur / 60)) $((dur % 60))
    [ -n "$url" ] && printf "  │ 在线  %s\n" "$url"
    [ -n "$claim" ] && printf "  │ 认领  %s\n" "$claim"
    if [ -n "$cpu" ]; then
        k="v${ver}_cpu"
        printf "  │ 对比  https://browser.geekbench.com/search?k=%s&q=%s\n" "$k" "$(printf '%s' "$cpu" | sed 's/ /%20/g')"
    fi
    _green "  └──────────────────────────────────────────────────────────"
    if [ -z "$single" ] && [ -n "$url" ]; then
        _gray "  （本机访问 Geekbench Browser 被拦截，分数点在线链接看）"
    fi

    {
        echo "[Geekbench ${ver}]  $(date '+%F %T %Z')"
        echo "  单核 ${single:--}   多核 ${multi:--}   用时 ${dur}s   架构 ${ARCH}"
        [ -n "$url" ] && echo "  ${url}"
        echo
    } >> "$SUMMARY_FILE"

    if [ "$KEEP_FILES" = 0 ]; then
        rm -rf "${WORK_DIR:?}/$folder"
        _gray "  已清理解压目录"
    fi
    return 0
}

##### 清理 #####
_cleanup() {
    if [ -n "$SWAP_ADDED" ]; then
        swapoff "$WORK_DIR/swapfile" 2>/dev/null
        rm -f "$WORK_DIR/swapfile"
    fi
    [ -n "${LC_ALL:-}" ] && unset LC_ALL
    if [ "$KEEP_FILES" = 0 ] && [ "$KEEP_DIR" = 0 ] && [ -n "$WORK_DIR" ] && [ -d "$WORK_DIR" ]; then
        rm -rf "${WORK_DIR:?}"
    fi
}

##### 主流程 #####
_main() {
    _parse_args "$@"

    _have curl && _load_versions

    if [ -n "$SCORE_URL" ]; then
        mkdir -p "$WORK_DIR" || exit 1
        clear 2>/dev/null || true
        _banner
        _blue "读取在线分数：$SCORE_URL"
        local sc ver
        sc=$(_fetch_online_scores "$SCORE_URL")
        ver=$(printf '%s' "$SCORE_URL" | sed -n 's#.*/v\([0-9]\+\)/cpu/.*#\1#p')
        if [ -n "$sc" ]; then
            printf '\n  Geekbench %s   单核 %s   多核 %s\n\n' "${ver:-?}" "${sc%% *}" "${sc##* }"
            exit 0
        fi
        _red "  取不到：本机访问 Geekbench Browser 被拦，文本镜像也不通"
        _gray "  换个网络（手机热点 / 其它机器）再执行这条命令即可："
        _gray "    bash gb.sh --score ${SCORE_URL}"
        exit 1
    fi

    clear 2>/dev/null || true
    _banner

    _check_priv
    _ensure_deps
    _check_arch
    _pick_versions
    _validate_versions

    _blue "版本：$(printf '%s' "$SELECTED_VERS" | tr ' ' ',' | sed 's/,$//')    版本表：${VERSIONS_SRC}"
    if [ "$DIRECT_ONLY" = 1 ]; then
        _blue "下载源：仅直连（官方 CDN / GitHub）"
    else
        _blue "下载源：官方 CDN + GitHub + 5 个公开加速站，测速后自动排序"
    fi

    rm -rf "${WORK_DIR:?}"
    mkdir -p "$WORK_DIR" || { _red "无法创建工作目录 $WORK_DIR"; exit 1; }

    if [ -z "${LC_ALL:-}" ] && locale -a 2>/dev/null | grep -qx "C"; then export LC_ALL=C; fi

    SUMMARY_FILE="$WORK_DIR/.summary.txt"
    : > "$SUMMARY_FILE"

    local v
    for v in $SELECTED_VERS; do
        if _do_one "$v"; then RUN_OK="$RUN_OK $v"; else RUN_FAIL="$RUN_FAIL $v"; fi
    done

    echo
    _blue "════════════════════ 汇总 ════════════════════"
    [ -s "$SUMMARY_FILE" ] && cat "$SUMMARY_FILE"
    [ -n "$RUN_FAIL" ] && _red "  失败版本：$(printf '%s' "$RUN_FAIL" | sed 's/^ *//; s/ *$//; s/ /,/g')"
    if [ "$KEEP_FILES" = 1 ] && [ -d "$WORK_DIR" ]; then
        _gray "  已保留临时文件：$WORK_DIR"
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
