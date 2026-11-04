#!/usr/bin/env bash
#
#  update-versions.sh —— 检测 Geekbench 5/6/7 最新版本，生成 versions.tsv
#
#  由 GitHub Actions 每天定时执行，也在本地可跑：
#      bash scripts/update-versions.sh versions.tsv
#
#  versions.tsv 每行： 主版本 \t 架构 \t 文件名 \t 字节数 \t SHA-256
#  脚本 gb.sh 启动时会拉这个文件；拉不到就用内置表，所以这里挂了也不影响使用。
#

set -uo pipefail

CDN="https://cdn.geekbench.com"
OUT="${1:-versions.tsv}"
TMP="$(mktemp -d)"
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
    local pkg=$1
    curl -fsSL --max-time 20 "https://aur.archlinux.org/cgit/aur.git/plain/PKGBUILD?h=${pkg}" 2>/dev/null \
        | sed -n 's/^pkgver=//p' | head -1
}

##### 当前 tsv 里记录的版本（用于 AUR 没跟上时不至于倒退）#####
cur_ver() {
    [ -f "$OUT" ] || return 0
    awk -F'\t' -v v="$1" '$1==v {print $3; exit}' "$OUT" | sed -nE 's/.*Geekbench-([0-9][0-9.]*)-.*/\1/p'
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
    curl -fsIL --max-time 30 "$CDN/$1" 2>/dev/null | tr -d '\r' \
        | awk 'tolower($1)=="content-length:"{print $2}' | tail -1
}

##### 已记录过的哈希（同文件名同大小就复用，省得每次重下 2G）#####
known_sha() {
    [ -f "$OUT" ] || return 0
    awk -F'\t' -v f="$1" -v s="$2" '$3==f && $4==s {print $5; exit}' "$OUT"
}

rows=""
changed=0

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
            if [ -f "$OUT" ]; then
                old=$(awk -F'\t' -v v="$major" -v a="$arch" '$1==v && $2==a {print}' "$OUT")
                [ -n "$old" ] && rows="${rows}${old}"$'\n'
            fi
            continue
        fi

        sha=$(known_sha "$fname" "$size")
        if [ -z "$sha" ]; then
            log "  ${arch}: 下载计算 SHA-256（$((size/1024/1024))MB）"
            if ! curl -fsSL --max-time 1800 -o "$TMP/$fname" "$CDN/$fname"; then
                log "  ${arch}: 下载失败，跳过"
                continue
            fi
            sha=$(sha256sum "$TMP/$fname" | awk '{print $1}')
            rm -f "$TMP/$fname"
        fi
        rows="${rows}${major}"$'\t'"${arch}"$'\t'"${fname}"$'\t'"${size}"$'\t'"${sha}"$'\n'
    done
done

printf '%s' "$rows" > "$TMP/new.tsv"

if [ -f "$OUT" ] && diff -q "$TMP/new.tsv" "$OUT" >/dev/null 2>&1; then
    log "版本无变化"
    [ -n "${GITHUB_OUTPUT:-}" ] && echo "changed=false" >> "$GITHUB_OUTPUT"
    exit 0
fi

cp "$TMP/new.tsv" "$OUT"
log "versions.tsv 已更新："
column -t -s $'\t' "$OUT" 2>/dev/null | sed 's/^/  /' | cut -c1-120

[ -n "${GITHUB_OUTPUT:-}" ] && echo "changed=true" >> "$GITHUB_OUTPUT"
exit 0
