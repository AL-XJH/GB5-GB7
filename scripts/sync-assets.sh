#!/usr/bin/env bash
#
#  sync-assets.sh —— 按 versions.tsv 同步 Release 里的安装包
#  缺的上传，多余的（旧版本）删掉。在 GitHub Actions 里跑，也可本地跑（需已 gh auth）。
#
set -uo pipefail

TAG="${RELEASE_TAG:-v1}"
TSV="${1:-versions.tsv}"
REPO="${GITHUB_REPOSITORY:-AL-XJH/GB5-GB7}"
CDN="https://cdn.geekbench.com"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

log() { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*"; }

[ -s "$TSV" ] || { log "找不到 $TSV"; exit 1; }

# 确保 release 存在
if ! gh release view "$TAG" -R "$REPO" >/dev/null 2>&1; then
    gh release create "$TAG" -R "$REPO" --title "安装包镜像（自动滚动更新）" \
        --notes "由 GitHub Actions 每日检测 Geekbench 新版本并自动更新，脚本 gb.sh 从这里的 assets 下载。" >/dev/null
    log "已创建 release ${TAG}"
fi

mapfile -t have < <(gh release view "$TAG" -R "$REPO" --json assets -q '.assets[].name')
mapfile -t want < <(awk -F'\t' '{print $3}' "$TSV")

in_list() { local needle=$1; shift; local x; for x in "$@"; do [ "$x" = "$needle" ] && return 0; done; return 1; }

# 1. 上传缺失的
while IFS=$'\t' read -r major arch fname size sha; do
    [ -n "$fname" ] || continue
    if in_list "$fname" "${have[@]:-}"; then
        continue
    fi
    log "上传 ${fname}（$((size/1024/1024))MB）"
    # 断点续传 + 卡顿检测：连续 30 秒低于 50KB/s 就断开重试，最多 6 轮
    ok=0
    for try in 1 2 3 4 5 6; do
        have=$(stat -c%s "$TMP/$fname" 2>/dev/null || echo 0)
        log "  第 ${try} 轮，已有 $((have/1024/1024))MB"
        if curl -fsSL -C - --connect-timeout 10 --max-time 1800 \
                --speed-limit 51200 --speed-time 30 \
                -o "$TMP/$fname" "$CDN/$fname"; then ok=1; break; fi
        sleep 5
    done
    if [ "$ok" != 1 ]; then
        log "  下载失败（已试 ${try} 轮），跳过"
        continue
    fi
    got=$(sha256sum "$TMP/$fname" | awk '{print $1}')
    if [ "$got" != "$sha" ]; then
        log "  校验不符（期望 ${sha:0:12}… 实际 ${got:0:12}…），跳过"
        rm -f "$TMP/$fname"
        continue
    fi
    gh release upload "$TAG" "$TMP/$fname" -R "$REPO" --clobber >/dev/null && log "  已上传"
    rm -f "$TMP/$fname"
done < "$TSV"

# 2. 删掉不再需要的（旧版本安装包）
for name in "${have[@]:-}"; do
    [ -n "$name" ] || continue
    if ! in_list "$name" "${want[@]}"; then
        log "删除过期资产 ${name}"
        gh release delete-asset "$TAG" "$name" -R "$REPO" -y >/dev/null 2>&1 || log "  删除失败（忽略）"
    fi
done

log "同步完成："
gh release view "$TAG" -R "$REPO" --json assets -q '.assets[] | "  \(.name)  \(.size)"'
