#!/usr/bin/env bash
#
#  update-versions.sh —— 检测 Geekbench 5/6/7 最新版本，生成 versions.tsv
#
#  由 GitHub Actions 每天定时执行，也在本地可跑：
#      bash scripts/update-versions.sh versions.tsv
#
#  versions.tsv 每行： 主版本 \t 架构 \t 文件名 \t 字节数 \t SHA-256
#  可通过 CACHE_DIR 指定下载缓存目录，供后续 sync-assets.sh 复用安装包。
#

set -uo pipefail

CDN="https://cdn.geekbench.com"
OUT="${1:-versions.tsv}"
TMP="$(mktemp -d)"
CACHE_DIR="${CACHE_DIR:-$TMP}"
mkdir -p "$CACHE_DIR"
trap 'rm -rf "$TMP"' EXIT

log() { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*"; }

##### 各主版本对应的 AUR 包（AUR 跟官方发布跟得很紧，且不吃 Cloudflare 拦截）#####
aur_pkg() {
    case "$1" in
        5) echo geekbench5 ;;
        6) echo geekbench6 ;;
        7) echo geekbench ;;
    esac
}

aur_ver() {
    local pkg=$1 ver
    ver=$(curl -fsSL --max-time 20 "https://aur.archlinux.org/cgit/aur.git/plain/PKGBUILD?h=${pkg}" 2>/dev/null \
        | tr -d '\r' | sed -n 's/^pkgver=//p' | head -1 | tr -d "\"'[:space:]")
    if [[ "$ver" =~ ^[0-9]+(\.[0-9]+)+$ ]]; then
        printf '%s\n' "$ver"
    fi
}

##### 当前 tsv 里记录的版本（用于 AUR 没跟上时不至于倒退）#####
cur_ver() {
    [ -f "$OUT" ] || return 0
    tr -d '\r' < "$OUT" \
        | awk -F'\t' -v v="$1" '$1==v {print $3; exit}' \
        | sed -nE 's/.*Geekbench-([0-9][0-9.]*)-.*/\1/p'
}

##### 取某个主版本+架构的旧记录 #####
old_row() {
    [ -f "$OUT" ] || return 0
    tr -d '\r' < "$OUT" | awk -F'\t' -v v="$1" -v a="$2" '$1==v && $2==a {print; exit}'
}

##### 某架构对应的文件名后缀 #####
arch_suffix() {
    case "$1" in
        x86_64)  echo "-Linux.tar.gz" ;;
        aarch64) echo "-LinuxARMPreview.tar.gz" ;;
        riscv64) echo "-LinuxRISCVPreview.tar.gz" ;;
    esac
}

##### 版本号比较：$1 > $2 返回 0 #####
ver_gt() {
    [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -1)" = "$1" ]
}

##### CDN 上是否存在，返回字节数（不存在返回空）#####
cdn_size() {
    local sz
    sz=$(curl -fsIL --max-time 30 "$CDN/$1" 2>/dev/null | tr -d '\r' \
        | awk 'tolower($1)=="content-length:"{print $2}' | tail -1)
    if [[ "$sz" =~ ^[0-9]+$ ]] && [ "$sz" -gt 0 ]; then
        printf '%s\n' "$sz"
    fi
}

##### 已记录过的哈希（同文件名同大小就复用，省得每次重下）#####
known_sha() {
    [ -f "$OUT" ] || return 0
    tr -d '\r' < "$OUT" | awk -F'\t' -v f="$1" -v s="$2" '$3==f && $4==s {print $5; exit}'
}

##### 带断点续传和卡顿重试的下载 #####
download_cdn() {
    local fname=$1 dest=$2 want_size=$3
    local try cur_bytes
    for try in 1 2 3 4 5 6; do
        cur_bytes=$(stat -c%s "$dest" 2>/dev/null || echo 0)
        if [ "$cur_bytes" = "$want_size" ]; then
            return 0
        fi
        log "  下载尝试 ${try}/6（已有 $((cur_bytes / 1024 / 1024))MB）"
        if curl -fsSL -C - --connect-timeout 10 --max-time 1800 \
                --speed-limit 51200 --speed-time 30 \
                -o "$dest" "$CDN/$fname"; then
            cur_bytes=$(stat -c%s "$dest" 2>/dev/null || echo 0)
            [ "$cur_bytes" = "$want_size" ] && return 0
            log "  大小不符（期望 ${want_size}，实际 ${cur_bytes}），删掉重试"
            rm -f "$dest"
        fi
        sleep 5
    done
    return 1
}

rows=""

for major in 5 6 7; do
    pkg=$(aur_pkg "$major")
    remote=$(aur_ver "$pkg")
    local_cur=$(cur_ver "$major")
    ver=""

    if [ -n "$remote" ] && [ -n "$(cdn_size "Geekbench-${remote}$(arch_suffix x86_64)")" ]; then
        ver="$remote"
    fi
    # AUR 没跟到（或查不到）就用现有版本
    if [ -z "$ver" ]; then ver="$local_cur"; fi
    # 两个都有时取大的
    if [ -n "$remote" ] && [ -n "$local_cur" ] && ver_gt "$local_cur" "$ver"; then
        ver="$local_cur"
    fi

    if [ -z "$ver" ]; then
        log "GB${major}: 拿不到版本号，跳过"
        continue
    fi
    log "GB${major}: 最新 ${ver}$( [ -n "$local_cur" ] && [ "$ver" != "$local_cur" ] && echo "（原 ${local_cur}）" )"

    for arch in x86_64 aarch64 riscv64; do
        fname="Geekbench-${ver}$(arch_suffix "$arch")"
        size=$(cdn_size "$fname")
        if [ -z "$size" ]; then
            log "  ${arch}: CDN 上没有 ${fname}，沿用旧记录"
            old=$(old_row "$major" "$arch")
            [ -n "$old" ] && rows="${rows}${old}"$'\n'
            continue
        fi

        sha=$(known_sha "$fname" "$size")
        if [ -z "$sha" ]; then
            log "  ${arch}: 下载计算 SHA-256（$((size/1024/1024))MB）"
            if ! download_cdn "$fname" "$CACHE_DIR/$fname" "$size"; then
                log "  ${arch}: 下载失败，沿用旧记录避免丢行"
                rm -f "$CACHE_DIR/$fname"
                old=$(old_row "$major" "$arch")
                [ -n "$old" ] && rows="${rows}${old}"$'\n'
                continue
            fi
            sha=$(sha256sum "$CACHE_DIR/$fname" | awk '{print $1}')
            # 若未使用外部 CACHE_DIR（即缓存就在 TMP），测完即删省磁盘
            if [ "$CACHE_DIR" = "$TMP" ]; then
                rm -f "$CACHE_DIR/$fname"
            fi
        fi
        rows="${rows}${major}"$'\t'"${arch}"$'\t'"${fname}"$'\t'"${size}"$'\t'"${sha}"$'\n'
    done
done

if [ -z "$rows" ]; then
    log "未生成任何有效版本行，保持原文件不动"
    [ -n "${GITHUB_OUTPUT:-}" ] && echo "changed=false" >> "$GITHUB_OUTPUT"
    exit 1
fi

printf '%s' "$rows" > "$TMP/new.tsv"

if [ -f "$OUT" ] && diff -q <(tr -d '\r' < "$OUT") "$TMP/new.tsv" >/dev/null 2>&1; then
    log "版本无变化"
    [ -n "${GITHUB_OUTPUT:-}" ] && echo "changed=false" >> "$GITHUB_OUTPUT"
    exit 0
fi

cp "$TMP/new.tsv" "$OUT"
log "versions.tsv 已更新："
column -t -s $'\t' "$OUT" 2>/dev/null | sed 's/^/  /' | cut -c1-120

[ -n "${GITHUB_OUTPUT:-}" ] && echo "changed=true" >> "$GITHUB_OUTPUT"
exit 0
