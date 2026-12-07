#!/usr/bin/env bash
#
#  sync-assets.sh —— 按 versions.tsv 同步 Release 里的安装包
#  缺的上传，多余的（旧版本）删掉。在 GitHub Actions 里跑，也可本地跑（需已 gh auth）。
#  支持通过 CACHE_DIR 复用 update-versions.sh 已下载的安装包。
#
set -uo pipefail

TAG="${RELEASE_TAG:-v1}"
TSV="${1:-versions.tsv}"
REPO="${GITHUB_REPOSITORY:-AL-XJH/GB5-GB7}"
CDN="https://cdn.geekbench.com"
TMP="$(mktemp -d)"
CACHE_DIR="${CACHE_DIR:-$TMP}"
mkdir -p "$CACHE_DIR"
trap 'rm -rf "$TMP"' EXIT

log() { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*"; }

[ -s "$TSV" ] || { log "找不到 $TSV"; exit 1; }

# 确保 release 存在
if ! gh release view "$TAG" -R "$REPO" >/dev/null 2>&1; then
    gh release create "$TAG" -R "$REPO" --title "安装包镜像（自动滚动更新）" \
        --notes "由 GitHub Actions 每日检测 Geekbench 新版本并自动更新，脚本 gb.sh 从这里的 assets 下载。" >/dev/null \
        || { log "创建 release ${TAG} 失败"; exit 1; }
    log "已创建 release ${TAG}"
fi

mapfile -t have < <(gh release view "$TAG" -R "$REPO" --json assets -q '.assets[].name')
mapfile -t want < <(tr -d '\r' < "$TSV" | awk -F'\t' 'NF>=5 && $3!="" {print $3}')

[ ${#want[@]} -gt 0 ] || { log "${TSV} 中没有有效安装包记录，中止同步"; exit 1; }

in_list() { local needle=$1; shift; local x; for x in "$@"; do [ "$x" = "$needle" ] && return 0; done; return 1; }

failed=0

# 1. 上传缺失的
while IFS=$'\t' read -r major arch fname size sha; do
    fname=${fname%$'\r'}
    sha=${sha%$'\r'}
    [ -n "$fname" ] || continue
    if in_list "$fname" "${have[@]:-}"; then
        continue
    fi
    log "同步 ${fname}（$((size/1024/1024))MB）"
    pkg="$CACHE_DIR/$fname"

    # 若缓存目录已有且校验通过，直接复用，免去重复下载
    need_dl=1
    if [ -s "$pkg" ]; then
        cur_bytes=$(stat -c%s "$pkg" 2>/dev/null || echo 0)
        if [ "$cur_bytes" = "$size" ]; then
            got=$(sha256sum "$pkg" | awk '{print $1}')
            if [ "$got" = "$sha" ]; then
                log "  复用已下载缓存（校验通过）"
                need_dl=0
            else
                rm -f "$pkg"
            fi
        fi
    fi

    if [ "$need_dl" = 1 ]; then
        # 断点续传 + 卡顿检测：连续 30 秒低于 50KB/s 就断开重试，最多 6 轮
        ok=0
        for try in 1 2 3 4 5 6; do
            cur_bytes=$(stat -c%s "$pkg" 2>/dev/null || echo 0)
            log "  第 ${try}/6 轮，已有 $((cur_bytes/1024/1024))MB"
            if curl -fsSL -C - --connect-timeout 10 --max-time 1800 \
                    --speed-limit 51200 --speed-time 30 \
                    -o "$pkg" "$CDN/$fname"; then ok=1; break; fi
            sleep 5
        done
        if [ "$ok" != 1 ]; then
            log "  下载失败（已试 6 轮）"
            rm -f "$pkg"
            failed=$((failed + 1))
            continue
        fi
        got=$(sha256sum "$pkg" | awk '{print $1}')
        if [ "$got" != "$sha" ]; then
            log "  校验不符（期望 ${sha:0:12}… 实际 ${got:0:12}…）"
            rm -f "$pkg"
            failed=$((failed + 1))
            continue
        fi
    fi

    up_ok=0
    for up_try in 1 2 3; do
        if gh release upload "$TAG" "$pkg" -R "$REPO" --clobber >/dev/null; then
            up_ok=1
            break
        fi
        log "  上传失败（第 ${up_try}/3 次），稍后重试"
        sleep 5
    done
    rm -f "$pkg"
    if [ "$up_ok" = 1 ]; then
        log "  已上传"
    else
        log "  上传最终失败：${fname}"
        failed=$((failed + 1))
    fi
done < <(tr -d '\r' < "$TSV")

if [ "$failed" -gt 0 ]; then
    log "共有 ${failed} 个资产同步失败，跳过清理旧资产并退出失败状态"
    exit 1
fi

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
