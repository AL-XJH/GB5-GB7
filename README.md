# GB5-GB7 · Geekbench 5 / 6 / 7 服务器一键测试

一键 Geekbench 测试脚本：一条命令跑完 GB5 / GB6 / GB7，自动选源、自动重试、强制校验，跑完直接给分数和在线结果链接。

```bash
# 国内 / 通用（通过加速站）
bash <(curl -sL https://gh-proxy.com/https://raw.githubusercontent.com/AL-XJH/GB5-GB7/main/gb.sh)

# 海外服务器直连
bash <(curl -sL https://raw.githubusercontent.com/AL-XJH/GB5-GB7/main/gb.sh)
```

## 它解决了什么

- **下载卡死 / 断在一半**：每个安装包有 6 个下载源，开跑前两级测速、按持续速度排序，慢的自动靠后；支持断点续传与 gzip 分片校验；速度连续 20 秒低于动态下限立即判死换下一个源。
- **镜像站挂掉**（`asset.bash.icu` 那类解析失败）：不依赖任何单一第三方镜像。官方 CDN + GitHub Release + 多个公开加速站同时作为候选，挂掉一个不影响。
- **文件被换过 / 下成 HTML 错误页**：测速和续传阶段拦截 HTML/异常响应，下载完强制比对**字节数 + SHA-256**，不一致立刻删掉换源重下，全部失败才报错退出。
- **只有 GB5 不够用**：GB5 / GB6 / GB7 都在里面，一次选版本即可。
- **内存不足被 OOM**：按版本读取 `/proc/meminfo` 检查可用内存，不够就临时加 Swap，测完（或多版本切换时）自动清理无残留。
- **跑完不留垃圾**：默认跑完把安装包、解压目录、Swap、临时文件全部删掉，本机零残留；加 `-k` 可保留安装包并在下次运行时自动校验复用。

## 用法

```bash
bash gb.sh                # 交互选择版本
bash gb.sh -v 7           # 只测 GB7
bash gb.sh -v all -y      # 5/6/7 全测，全自动
bash gb.sh -v 5,7         # 只测 GB5 和 GB7
bash gb.sh -d -v 6        # 只用官方 CDN / GitHub 直连
```

| 选项 | 说明 |
| --- | --- |
| `-v, --version LIST` | `5` / `6` / `7` / `all`，可逗号组合；不填则交互选择，非交互环境默认 6 |
| `-d, --direct` | 不用加速站，只走官方 CDN / GitHub |
| `-s, --skip-swap` | 跳过内存 / Swap 检测 |
| `-k, --keep` | 保留安装包与解压目录（默认全部删除，保留后下次可复用缓存） |
| `-y, --yes` | 全部自动确认 |
| `-S, --score URL` | 只读取某个在线结果页的分数（不跑测试） |
| `-h, --help` | 帮助 |

## 下载源与选源逻辑

候选源一共 6 个，每次开跑前分两轮测速：

1. 并发抽 192KB 探活，挂掉 / 超时 / 403 / 返回 HTML 错误页的直接排到最后；
2. 对前 3 名**顺序**抽 16MB / 6 秒（并发会互相抢带宽，测不准），按这轮的持续速度排名。

测速结果会先摊开打印，再开始下载：

```text
  测速结果（前 3 名 6 秒 / 16MB 持续抽样）：
    1  gh-proxy.org            168.0MiB/s
    2  gh-proxy.com            164.2MiB/s
    3  github.com               98.5MiB/s
    4  官方 CDN                 73.0KiB/s
    ...
```

候选池包含：

1. `gh-proxy.com`
2. `gh-proxy.org`
3. `ghfast.top`
4. `ghproxy.net`
5. `github.com`（Release 直连）
6. `cdn.geekbench.com`（官方 CDN）

只看 6 秒持续速度、不看瞬时突发速度，避免「前几秒飞快、后面龟速」的加速站被误选。下载过程中还会按该源实测速度动态设下限（实测速度的 1/4，限幅 `50KiB/s` ~ `1MiB/s`），连续 20 秒掉破这个线就判死换源，分片保留接着下。

## 自动跟进新版本

Geekbench 出了新版，不需要任何人手动改脚本、传文件：

- GitHub Actions 每天 UTC 16:00（北京时间 00:00）跑一次 `.github/workflows/update-geekbench.yml`
- 版本号取自 AUR 的 `geekbench5` / `geekbench6` / `geekbench`（后者对应 GB7），再到官方 CDN 确认文件存在、算出字节数与 SHA-256
- 有新版本就更新 `versions.tsv`、把新安装包传进 Release（滚动 tag `v1`，复用刚下载的缓存免重复拉取）、待全部上传成功后再删掉旧版本安装包，并自动提交
- `gb.sh` 启动先拉 `versions.tsv`（拉不到才用脚本内置表），所以脚本本身不用动

手动触发：仓库 **Actions → update-geekbench → Run workflow**。跑一次约 10 秒（无新版本时）；有新版本时按安装包大小算，GB7 那包约 1 分钟。

## 支持的版本与架构

| 版本 | 版本号 | 说明 |
| --- | --- | --- |
| Geekbench 5 | 5.5.1 | 已停更，老平台对照用 |
| Geekbench 6 | 6.7.1 | 当前主流 |
| Geekbench 7 | 7.1.0 | 2026 新标准 |

架构：`x86_64` / `aarch64`（ARM 预览版）/ `riscv64`（RISC-V 预览版），三种都有 Release 镜像。

## 输出

跑完在终端给出单核 / 多核 / 耗时 / 硬件信息 / 在线结果链接 / 认领链接 / 同型号对比搜索链接，多版本测试还会在末尾给出汇总对比表。

```text
  ╭─ Geekbench 7 结果 ──────────────────────────────────────
  │ 单核  2219       多核  7522
  │ 耗时  5 分 24 秒
  │ 硬件  AMD EPYC 7763 64-Core Processor (4 线程)
  │ 在线  https://browser.geekbench.com/v7/cpu/798102
  │ 认领  https://browser.geekbench.com/v7/cpu/798102/claim?key=673478
  │ 对比  https://browser.geekbench.com/search?k=v7_cpu&q=AMD%20EPYC...
  ╰─────────────────────────────────────────────────────────
```

## 说明

- Geekbench 需要联网把结果上传到 `browser.geekbench.com` 才会给出在线链接；纯 IPv6 机器可能上传失败（Geekbench 官方限制，其中 GB7 仍会显示本地测得的分数）。
- **GB5 / GB6 的分数只存在于在线结果页**（CLI 只输出链接，官方 Tryout 版不给本地分数），GB7 会直接打印。
- 取分链路：直连结果页 → `api.microlink.io`（服务端按 CSS 选择器抓取）→ `r.jina.ai` 文本镜像。三条都不通就显示 `-`；Geekbench 的 Cloudflare 会按来源 IP 拦截机房地址，第三方抓取服务也可能被拦或有每日免费额度，所以这是尽力而为。结果页始终可以点开看，也可以换台机器补取：

  ```bash
  bash gb.sh --score https://browser.geekbench.com/v5/cpu/24782859
  ```

- 首次跑某个版本要下对应安装包：GB5 ≈ 89MiB、GB6 ≈ 218MiB、GB7 ≈ 462MiB（ARM / RISC-V 另算），默认跑完不留文件；如需保留缓存以便下次跳过下载，可加 `-k`。
- 结果上传后可在 Geekbench Browser 认领，认领链接在输出里。

## 致谢

思路参考 [i-abc/GB5](https://github.com/i-abc/GB5)。
