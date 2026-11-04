# gb5-gb7 · Geekbench 5 / 6 / 7 服务器一键测试

给服务器用的 Geekbench 测试脚本：一条命令跑完 GB5 / GB6 / GB7，自动选源、自动重试、强制校验，跑完直接给分数和在线结果链接。

```
bash <(curl -sL https://gh-proxy.com/https://raw.githubusercontent.com/AL-XJH/gb5-gb7/main/gb.sh)
```

一条命令，国内国外通用，不用挑线路。

## 它解决了什么

- **下载卡死 / 断在一半**：每个安装包有 7 个下载源，开跑前并发测速、按实测速度排序，慢的自动靠后；支持断点续传；速度连续 30 秒低于 50KB/s 立即判死换下一个源。
- **镜像站挂掉**（`asset.bash.icu` 那类解析失败）：不依赖任何单一第三方镜像。官方 CDN + GitHub Release + 多个公开加速站同时作为候选，挂掉一个不影响。
- **文件被换过 / 下成 HTML 错误页**：下载完强制比对**字节数 + SHA-256**，不一致立刻删掉换源重下，全部失败才报错退出。
- **只有 GB5 不够用**：GB5 / GB6 / GB7 都在里面，一次选版本即可。
- **内存不足被 OOM**：按版本检查内存，不够就临时加 Swap，测完自动移除。
- **跑完不留垃圾**：默认跑完把安装包、解压目录、Swap、临时文件全部删掉，本机零残留，下次运行重新下载；要留着排查加 `-k`。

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
| `-k, --keep` | 保留安装包与解压目录（默认全部删除） |
| `-y, --yes` | 全部自动确认 |
| `-h, --help` | 帮助 |

## 下载源与选源逻辑

候选源一共 7 个，每次开跑前分两轮测速：

1. 并发抽 192KB，剔除挂掉 / 超时 / 403 的源；
2. 对前 4 名**顺序**再抽 3MB（并发会互相抢带宽，测不准），按这轮的持续速度排序。

排序后依次尝试：

1. `gh-proxy.com`
2. `gh-proxy.org`
3. `ghfast.top`
4. `ghproxy.cn`
5. `ghproxy.net`
6. `github.com`（Release 直连）
7. `cdn.geekbench.com`（官方 CDN）

只看 3MB 持续速度、不看瞬时突发速度，避免「前几秒飞快、后面龟速」的加速站被误选。排名在单次运行内复用（跑多个版本时不会重复测速）。任一源失败、超时、校验不过，自动降级到下一个，不用人管。

## 支持的版本与架构

| 版本 | 版本号 | 说明 |
| --- | --- | --- |
| Geekbench 5 | 5.5.1 | 已停更，老平台对照用 |
| Geekbench 6 | 6.7.1 | 当前主流 |
| Geekbench 7 | 7.1.0 | 2026 新标准，**分数与 GB6 不可直接比较** |

架构：`x86_64` / `aarch64`（ARM 预览版）/ `riscv64`（RISC-V 预览版），三种都有 Release 镜像。

## 输出

跑完在终端给出单核 / 多核 / 耗时 / 在线结果链接 / 认领链接 / 同型号对比搜索链接，不落盘。

```
  ┌─ Geekbench 7 结果 ──────────────────────────────────
  │ 单核  2219       多核  7522
  │ 耗时  5 分 24 秒
  │ 在线  https://browser.geekbench.com/v7/cpu/798102
  │ 认领  https://browser.geekbench.com/v7/cpu/798102/claim?key=673478
  │ 对比  https://browser.geekbench.com/search?k=v7_cpu&q=AMD%20EPYC...
  └──────────────────────────────────────────────────────────
```

## 说明

- Geekbench 需要联网把结果上传到 `browser.geekbench.com` 才会给出在线链接；纯 IPv6 机器可能上传失败（Geekbench 官方限制）。
- **GB5 / GB6 的分数只存在于在线结果页**（CLI 只输出链接），GB7 会直接打印。脚本按「直连页面 → 文本镜像」两级去取 GB5/GB6 的分数，都取不到才显示 `-`，点在线链接即可看到。
- 首次跑某个版本要下对应安装包：GB5 ≈ 89MB、GB6 ≈ 218MB、GB7 ≈ 463MB（ARM / RISC-V 另算），之后走缓存。
- 结果上传后可在 Geekbench Browser 认领，认领链接在输出里。

## 致谢

思路参考 [i-abc/GB5](https://github.com/i-abc/GB5)。
