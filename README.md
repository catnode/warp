# warp

[English](README_EN.md) | 中文

为 Linux 服务器安装 Cloudflare WARP 的脚本，自带修复 SOCKS5 内存泄露的 wireproxy。

## 使用方法

用 root 运行，打开菜单：

```bash
wget -N https://raw.githubusercontent.com/catnode/warp/main/menu.sh && bash menu.sh
```

安装后可以直接用 `warp [选项]`：

| 选项 | 作用 |
| --- | --- |
| `w` | 安装 wireproxy，在本地提供 SOCKS5 代理 |
| `y` | 开启或关闭 wireproxy |
| `4` / `6` / `d` | 添加 WARP IPv4 / IPv6 / 双栈网络接口 |
| `o` | 开启或关闭 WARP 网络接口 |
| `i` | 更换 WARP IP |
| `v` | 从本仓库更新脚本 |
| `u` | 卸载 |
| `h` | 查看全部选项 |

## wireproxy 修复版

官方 wireproxy v1.1.3 在 SOCKS5 模式下会泄露连接，内存持续增长。本仓库的 `menu.sh` 只安装自编译的修复版，不再下载官方版；下载失败时会中止安装。支持 amd64、arm64 和 s390x。

- TCP：客户端断开后，远端连续 60 秒没有数据即关闭连接
- UDP：某个目标 120 秒没有回应即释放

新安装：

```bash
wget -N https://raw.githubusercontent.com/catnode/warp/main/menu.sh && bash menu.sh w
```

已安装过 wireproxy 的（systemd 系统，root 运行；arm64、s390x 请替换文件名中的 `amd64`）：

```bash
cd /tmp
wget -O wp.tar.gz https://raw.githubusercontent.com/catnode/warp/main/wireproxy/socks5fix2/wireproxy_linux_amd64.tar.gz && systemctl stop wireproxy && tar xzf wp.tar.gz -C /usr/bin/ && systemctl start wireproxy
wireproxy -v
```

安装后 `wireproxy -v` 应显示 `v1.1.3-9-ge000749-socks5fix3`。

注意：
- 已安装的旧脚本请不要运行 `warp v`，它会更新成其他来源的版本；请先用上面的命令下载本仓库的 `menu.sh`。
- 源码补丁、校验值和编译方法见 [wireproxy/socks5fix2](wireproxy/socks5fix2/README.md)。

## 更新记录

- 2027.01.01：wireproxy 改用修复版，不再下载官方版；`warp v` 改为从本仓库更新。

## 许可证

[GPL-3.0](LICENSE)。本仓库修改自 [fscarmen/warp](https://gitlab.com/fscarmen/warp)，修改始于 2027 年 1 月 1 日。
