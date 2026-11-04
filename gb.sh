#!/usr/bin/env bash
#
#  gb.sh  —  Geekbench 5 / 6 / 7 服务器一键测试脚本
#
#  直连：      bash <(curl -sL https://raw.githubusercontent.com/AL-XJH/gb5-gb7/main/gb.sh)
#  国内加速：  bash <(curl -sL https://example.invalid/https://raw.githubusercontent.com/AL-XJH/gb5-gb7/main/gb.sh)
#
#  设计要点：
#    · 自动判断所在地区：国外优先 GitHub / 官方 CDN 直连，国内优先 example.invalid 加速
#    · 每个安装包多源自动降级 + 断点续传 + 卡顿检测（30 秒低于 50KB/s 立即换源）
#    · 下载后强制校验文件大小与 SHA-256，不一致立刻换源重下
#    · 安装包缓存在本地，重跑不用重新下载
#

SCRIPT_VERSION="v1.0.0"
BUILD_DATE="2026-11-04"

REPO="AL-XJH/gb5-gb7"
RELEASE_TAG="v1"
PROXY="${GB_PROXY:-https://example.invalid}"
CDN="https://cdn.geekbench.com"

# ---- 版本号（升级版本时：这里 + _gb_meta 里的大小/SHA-256 一起改）----
GB5_VER="5.5.1"
GB6_VER="6.7.1"
GB7_VER="7.1.0"

# ---- 运行期变量 ----
WORK_DIR="$PWD/.gb-bench-cache"
KEEP_FILES=0
CLEAN_CACHE=0
ASSUME_YES=0
SKIP_SWAP=0
FORCED_MODE=""
SELECTED_VERS=""
SWAP_ADDED=""
REGION=""
REGION_SRC=""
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
    _blue "╔═══════════════════════════════════════════════════════════╗"
    _blue "║       Geekbench 5 / 6 / 7  服务器一键测试  ${SCRIPT_VERSION}      ║"
    _blue "╚═══════════════════════════════════════════════════════════╝"
    _gray "   GB5 ${GB5_VER}     GB6 ${GB6_VER}     GB7 ${GB7_VER}       ${BUILD_DATE}"
    echo
}

##### 帮助 #####
_usage() {
    cat <<EOF
用法: bash gb.sh [选项]

  -v, --version LIST   要测的版本：5 / 6 / 7 / all，可逗号组合（如 5,7）
                       不指定时交互选择；非交互环境默认 6
  -d, --direct         强制直连（GitHub / 官方 CDN），不走加速
  -p, --proxy          强制走加速（${PROXY}）
  -s, --skip-swap      跳过内存 / Swap 检测
  -k, --keep           保留解压目录（默认测完删除，安装包始终缓存）
  -c, --clean          测试前清空安装包缓存
  -y, --yes            全部自动确认（非交互）
  -h, --help           显示本帮助

示例:
  bash gb.sh                 交互选择版本
  bash gb.sh -v 7            只测 GB7
  bash gb.sh -v all -y       5/6/7 全测，全自动
  GB_REGION=CN bash gb.sh    强制按国内线路取源（调试用）

安装包缓存: ${WORK_DIR}
EOF
}

##### 参数解析 #####
_parse_args() {
    while [ $# -gt 0 ]; do
        case "$1" in
            -v|--version)   SELECTED_VERS="${2:-}"; shift 2 ;;
            -d|--direct)    FORCED_MODE="direct"; shift ;;
            -p|--proxy)     FORCED_MODE="proxy"; shift ;;
            -s|--skip-swap) SKIP_SWAP=1; shift ;;
            -k|--keep)      KEEP_FILES=1; shift ;;
            -c|--clean)     CLEAN_CACHE=1; shift ;;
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

    clear
    _banner
    echo "  请选择要运行的 Geekbench 版本："
    echo
    echo "    1) Geekbench 5   ${GB5_VER}    老平台对照（已停更）"
    echo "    2) Geekbench 6   ${GB6_VER}    当前主流，引用最多的分数"
    echo "    3) Geekbench 7   ${GB7_VER}    2026 新标准，分数与 GB6 不可直接比较"
    echo "    4) 全部           5 → 6 → 7（须下载约 1.5G，耗时较长）"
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

##### 元数据：文件名 字节数 sha256 #####
_gb_meta() {
    case "$1:$ARCH" in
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

##### 内存需求 MB #####
_mem_need() { case "$1" in 5) echo 1280 ;; 6) echo 2048 ;; 7) echo 4096 ;; esac; }

##### 地区判断 #####
_detect_region() {
    if [ -n "${GB_REGION:-}" ]; then
        REGION=$(printf '%s' "$GB_REGION" | tr 'a-z' 'A-Z'); REGION_SRC="环境变量 GB_REGION"; return 0
    fi
    local loc="" u
    for u in "https://www.qualcomm.cn/cdn-cgi/trace" "https://www.cloudflare.com/cdn-cgi/trace" "https://1.1.1.1/cdn-cgi/trace"; do
        loc=$(curl -s --max-time 6 --connect-timeout 4 "$u" 2>/dev/null | awk -F= '/^loc=/{print $2; exit}')
        if [ -n "$loc" ]; then REGION=$(printf '%s' "$loc" | tr 'a-z' 'A-Z'); REGION_SRC=$(printf '%s' "$u" | awk -F/ '{print $3}'); return 0; fi
    done
    loc=$(curl -s --max-time 6 --connect-timeout 4 "https://ipinfo.io/country" 2>/dev/null | tr -d '[:space:]')
    if [ -n "$loc" ] && [ ${#loc} -eq 2 ]; then REGION=$(printf '%s' "$loc" | tr 'a-z' 'A-Z'); REGION_SRC="ipinfo.io"; return 0; fi
    if curl -s -o /dev/null --max-time 6 --connect-timeout 4 "https://raw.githubusercontent.com/${REPO}/main/README.md"; then
        REGION="XX"
    else
        REGION="CN"
    fi
    REGION_SRC="连通性推测"
}

_region_label() { if [ "$REGION" = "CN" ]; then echo "中国大陆 → 优先加速线路"; else echo "${REGION} → 优先直连线路"; fi; }

##### 下载源列表 #####
_sources() {
    local f=$1
    local rel="https://github.com/${REPO}/releases/download/${RELEASE_TAG}/${f}"
    local prel="${PROXY}/${rel}"
    if [ "$FORCED_MODE" = "proxy" ]; then
        printf '%s\n%s\n%s\n' "$prel" "$CDN/$f" "$rel"
    elif [ "$FORCED_MODE" = "direct" ]; then
        printf '%s\n%s\n%s\n' "$rel" "$CDN/$f" "$prel"
    elif [ "$REGION" = "CN" ]; then
        printf '%s\n%s\n%s\n' "$prel" "$CDN/$f" "$rel"
    else
        printf '%s\n%s\n%s\n' "$rel" "$CDN/$f" "$prel"
    fi
}

##### 人类可读体积 #####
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
        _have "$c" || { _red "缺少命令 $c，退出（请手动安装后重试）"; exit 1; }
    done
}

_check_priv() {
    if [ "$(id -u)" -eq 0 ]; then SUDO=""
    elif _have sudo; then SUDO="sudo"
    else _red "非 root 且无 sudo：无法添加 Swap，请用 root 运行"; exit 1; fi
}

##### 校验 #####
_verify_pkg() { # 文件 期望大小 期望sha 静默(1/0)
    local f=$1 want_size=$2 want_sha=$3 quiet=${4:-0}
    local err=""
    [ -s "$f" ] || err="文件不存在或为空"
    if [ -z "$err" ]; then
        local got_size
        got_size=$(stat -c%s "$f" 2>/dev/null || echo 0)
        [ -n "$want_size" ] && [ "$got_size" != "$want_size" ] && err="大小不符：期望 $(_hr "$want_size")，实际 $(_hr "$got_size")"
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
    local url=$1 dest=$2
    local -a opts=(-f -L --connect-timeout 10 --max-time 7200
                   --speed-limit 51200 --speed-time 30
                   --continue-at - -o "$dest")
    if [ -t 2 ]; then opts+=(--progress-bar); else opts+=(-sS); fi
    curl "${opts[@]}" "$url"
}

##### 多源下载 #####
_download() {
    local fname=$1 fsize=$2 fsha=$3 dest=$4
    local -a urls=()
    local i=1 url rc last_rc=0 total
    while IFS= read -r url; do urls+=("$url"); done < <(_sources "$fname")
    total=${#urls[@]}

    for url in "${urls[@]}"; do
        local host label
        host=$(printf '%s' "$url" | awk -F/ '{print $3}')
        if [ "$host" = "example.invalid" ]; then label="GitHub 加速 ${PROXY#*/}"; else label="$host"; fi
        _blue "  源 ${i}/${total}：${label}"
        [ -s "$dest" ] && _gray "    续传已有分片 $(_hr "$(stat -c%s "$dest")") / $(_hr "$fsize")"
        _gray "    目标 $(_hr "$fsize")"

        rc=0
        local attempt
        for attempt in 1 2; do
            _curl_dl "$url" "$dest"; rc=$?
            [ $rc -eq 0 ] && break
            case $rc in
                22) _red "    该源无此文件或拒绝访问（HTTP 错误），换源"; break ;;
                33) _gray "    该源不支持续传，从头下载"; rm -f "$dest" ;;
                6|7) _red "    域名解析/连接失败"; break ;;
                18) _yellow "    传输中断（分片保留），重试 ${attempt}/2"; sleep 2 ;;
                28) _yellow "    连接超时或速度过低（分片保留），重试 ${attempt}/2"; sleep 2 ;;
                *)  _yellow "    curl 退出码 $rc，重试 ${attempt}/2"; sleep 2 ;;
            esac
        done

        if [ $rc -eq 0 ] && _verify_pkg "$dest" "$fsize" "$fsha" 1; then
            _green "  ✓ 下载完成，大小与 SHA-256 校验通过"
            return 0
        fi
        last_rc=$rc
        [ $rc -ne 0 ] && _red "    源 ${i}/${total} 失败（退出码 ${rc}）"
        rm -f "$dest"
        i=$((i + 1))
    done

    _red "  所有下载源均失败（最后退出码 ${last_rc}）"
    echo "  可手动下载后放到 ${WORK_DIR} 再重跑本脚本："
    echo "    直连：curl -fL -C - -o '${fname}' '${CDN}/${fname}'"
    echo "    加速：curl -fL -C - -o '${fname}' '${PROXY}/https://github.com/${REPO}/releases/download/${RELEASE_TAG}/${fname}'"
    return 1
}

##### 磁盘空间 #####
_check_disk() {
    local need_kb=$1 dir=$2 free_kb
    free_kb=$(df -Pk "$dir" 2>/dev/null | awk 'NR==2{print $4}')
    [ -z "$free_kb" ] && return 0
    if [ "$free_kb" -lt "$need_kb" ]; then
        _yellow "  提示：${dir} 剩余 $(_hr $((free_kb * 1024)))，本版本约需 $(_hr $((need_kb * 1024)))"
    fi
}

##### Swap #####
_add_swap() {
    local need_mb=$1 mem_mb=$2 swap_mb=$3
    local add=$((need_mb - mem_mb - swap_mb))
    [ "$add" -lt 128 ] && add=128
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
    local need_mb mem_mb swap_mb total
    need_mb=$(_mem_need "$1")
    mem_mb=$(free -m | awk '/^Mem:/{print $2}')
    swap_mb=$(free -m | awk '/^Swap:/{print $2}')
    total=$((mem_mb + swap_mb))
    _gray "  内存 ${mem_mb}MiB + Swap ${swap_mb}MiB（建议 ≥ ${need_mb}MiB）"
    [ "$total" -ge "$need_mb" ] && return 0

    if [ "$ASSUME_YES" = 1 ] || ! _is_tty; then
        _add_swap "$need_mb" "$mem_mb" "$swap_mb" && _green "  ✓ 已临时增加 Swap" \
            || _yellow "  ! Swap 添加失败，继续测试（可能 OOM 或分数偏低）"
        return 0
    fi

    echo "  内存偏小，可能 OOM 或分数偏低。"
    echo "    1) 自动添加临时 Swap（测完移除，推荐）"
    echo "    2) 直接测，不管"
    local choice
    _read choice "  请选择 [默认 1]: " "1"
    [ "$choice" = "2" ] && return 0
    _add_swap "$need_mb" "$mem_mb" "$swap_mb" && _green "  ✓ 已临时增加 Swap" || _yellow "  ! Swap 添加失败"
    return 0
}

##### 运行 #####
_run_bench() {
    local dir=$1 launcher=$2 out=$3
    local rc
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

    _check_disk $(( (fsize / 1024) * 3 )) "$WORK_DIR"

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
    if ! _run_bench "$WORK_DIR/$folder" "$launcher" "$WORK_DIR/result-gb${ver}.txt"; then
        _red "  测试异常退出，完整输出见 $WORK_DIR/result-gb${ver}.txt"
        [ "$KEEP_FILES" = 0 ] && rm -rf "${WORK_DIR:?}/$folder"
        return 1
    fi
    t1=$(date +%s); dur=$((t1 - t0))

    local scores single multi links url claim cpu k
    scores=$(_parse_scores "$WORK_DIR/result-gb${ver}.txt")
    single=$(printf '%s' "$scores" | awk '{print $1}')
    multi=$(printf '%s' "$scores" | awk '{print $2}')
    links=$(_parse_links "$WORK_DIR/result-gb${ver}.txt")
    url=${links%%|*}
    claim=${links##*|}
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

    {
        echo "[Geekbench ${ver}]  $(date '+%F %T %Z')"
        echo "  单核 ${single:--}   多核 ${multi:--}   用时 ${dur}s   架构 ${ARCH}"
        [ -n "$url" ] && echo "  ${url}"
        echo
    } >> "$SUMMARY_FILE"

    if [ "$KEEP_FILES" = 0 ]; then
        rm -rf "${WORK_DIR:?}/$folder"
        _gray "  已清理解压目录（安装包保留缓存，重跑免下载）"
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
    if [ "$KEEP_FILES" = 0 ] && [ -n "$WORK_DIR" ] && [ -d "$WORK_DIR" ]; then
        find "$WORK_DIR" -maxdepth 1 -type d -name 'Geekbench-*-Linux*' -exec rm -rf {} + 2>/dev/null
    fi
}

##### 主流程 #####
_main() {
    _parse_args "$@"
    clear
    _banner

    _check_priv
    _ensure_deps
    _check_arch
    _detect_region
    _pick_versions
    _validate_versions

    _blue "地区：$(_region_label)（来源：${REGION_SRC}）"
    if [ -n "$FORCED_MODE" ]; then _blue "线路：强制 ${FORCED_MODE}"; else _blue "线路：自动切换"; fi
    _blue "版本：$(printf '%s' "$SELECTED_VERS" | tr ' ' ',')"
    echo

    mkdir -p "$WORK_DIR" || { _red "无法创建工作目录 $WORK_DIR"; exit 1; }
    if [ "$CLEAN_CACHE" = 1 ]; then
        _yellow "清空缓存：$WORK_DIR"
        rm -rf "${WORK_DIR:?}"/*
    fi

    if [ -z "${LC_ALL:-}" ] && locale -a 2>/dev/null | grep -qx "C"; then export LC_ALL=C; fi

    SUMMARY_FILE="$PWD/geekbench-$(date +%Y%m%d-%H%M%S).txt"
    : > "$SUMMARY_FILE"

    local v
    for v in $SELECTED_VERS; do
        if _do_one "$v"; then RUN_OK="$RUN_OK $v"; else RUN_FAIL="$RUN_FAIL $v"; fi
    done

    echo
    _blue "════════════════════ 汇总 ════════════════════"
    if [ -s "$SUMMARY_FILE" ]; then cat "$SUMMARY_FILE"; fi
    [ -n "$RUN_FAIL" ] && _red "  失败版本：$(printf '%s' "$RUN_FAIL" | tr ' ' ',')"
    _gray "  结果文件：$SUMMARY_FILE"
    if [ -d "$WORK_DIR" ] && [ "$KEEP_FILES" = 0 ]; then
        _gray "  安装包缓存：$WORK_DIR（$(_hr "$(du -sb "$WORK_DIR" 2>/dev/null | awk '{print $1+0}')")，加 -c 可清空）"
    fi
    echo
}

trap '_cleanup' EXIT
trap 'exit 130' INT TERM
_main "$@"
