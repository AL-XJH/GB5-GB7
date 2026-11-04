# gb5-gb7 · Geekbench 5 / 6 / 7 服务器一键测试

给服务器用的 Geekbench 测试脚本：一条命令跑完 GB5 / GB6 / GB7，自动选线路、自动重试、强制校验，跑完直接给你分数和在线结果链接。

```
bash <(curl -sL https://raw.githubusercontent.com/AL-XJH/gb5-gb7/main/gb.sh)
```

国内机器用这条（GitHub 走加速）：

```
bash <(curl -sL https://example.invalid/https://raw.githubusercontent.com/AL-XJH/gb5-gb7/main/gb.sh)
```

## 它解决了什么

- **下载卡死 / 断在一半**：每个安装包有 3 个下载源，按当前线路排序，源之间自动降级；支持断点续传；速度连续 30 秒低于 50KB/s 直接判死换下一个源。
- **镜像站挂掉**（`asset.bash.icu` 那类解析失败）：不再依赖任何单一第三方镜像。国外优先 GitHub Release + 官方 CDN，国内优先 `example.invalid` 加速 GitHub Release，官方 CDN 兜底。
- **文件被换过 / 下成 HTML 错误页**：下载完强制比对**字节数 + SHA-256**，不一致立刻删掉换源重下，全部失败才报错退出。
- **只有 GB5 不够用**：GB5 / GB6 / GB7 都在里面，一次选版本即可。
- **内存不足被 OOM**：按版本检查内存，不够就临时加 Swap，测完自动移除。
- **重跑还要重新下载**：安装包缓存在 `.gb-bench-cache/`，同版本重跑秒过下载。

## 用法

```bash
bash gb.sh                # 交互选择版本（1=GB5 2=GB6 3=GB7 4=全部）
bash gb.sh -v 7           # 只测 GB7
bash gb.sh -v all -y      # 5/6/7 全测，全自动
bash gb.sh -v 5,7 -p      # 强制走加速线路
bash gb.sh -c -v 6        # 先清缓存再测 GB6
```

| 选项 | 说明 |
| --- | --- |
| `-v, --version LIST` | `5` / `6` / `7` / `all`，可逗号组合；不填则交互选择，非交互环境默认 6 |
| `-d, --direct` | 强制直连（GitHub / 官方 CDN） |
| `-p, --proxy` | 强制走加速（`example.invalid`） |
| `-s, --skip-swap` | 跳过内存 / Swap 检测 |
| `-k, --keep` | 保留解压目录 |
| `-c, --clean` | 测试前清空安装包缓存 |
| `-y, --yes` | 全部自动确认 |
| `-h, --help` | 帮助 |

环境变量：`GB_PROXY` 换加速前缀；`GB_REGION=CN` 强制按国内线路取源（调试用）。

## 线路策略

| 地区 | 优先级 |
| --- | --- |
| 中国大陆（`loc=CN`） | `example.invalid` → 官方 CDN → GitHub 直连 |
| 其他 / 未知 | GitHub Release → 官方 CDN → `example.invalid` |

地区识别依次试 `qualcomm.cn/cdn-cgi/trace`、`cloudflare.com/cdn-cgi/trace`、`1.1.1.1/cdn-cgi/trace`、`ipinfo.io`，全失败就看 GitHub 能不能连上来推断。

## 支持的版本与架构

| 版本 | 版本号 | 说明 |
| --- | --- | --- |
| Geekbench 5 | 5.5.1 | 已停更，老平台对照用 |
| Geekbench 6 | 6.7.1 | 当前主流 |
| Geekbench 7 | 7.1.0 | 2026 新标准，**分数与 GB6 不可直接比较** |

架构：`x86_64` / `aarch64`（ARM 预览版）/ `riscv64`（RISC-V 预览版），三种都有 Release 镜像。

## 输出

跑完在终端给出单核 / 多核 / 耗时 / 在线结果链接 / 认领链接 / 同型号对比搜索链接，并写一份 `geekbench-<时间戳>.txt` 到当前目录。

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

- Geekbench 需要联网把结果上传到 `browser.geekbench.com` 才会给出在线链接；纯 IPv6 机器可能上传失败（Geekbench 官方限制），本地分数仍会打印。
- 首次跑某个版本要下对应安装包：GB5 ≈ 89MB、GB6 ≈ 218MB、GB7 ≈ 463MB（riscv64 / ARM 另算）。
- 结果上传后可在 Geekbench Browser 认领，认领链接在输出里。

## 致谢

思路参考 [i-abc/GB5](https://github.com/i-abc/GB5)。
