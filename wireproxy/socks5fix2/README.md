# wireproxy v1.1.3-9-ge000749-socks5fix3

自编译的 wireproxy。`menu.sh` 只安装此版本，不再下载官方版。

- 上游：https://github.com/windtf/wireproxy 提交 `e00074911d2e8b23bac6b74703fa1a2b522cff2b`
- 改动：`socks5fix2.patch`
  - TCP：客户端写方向关闭后，远端连续 60 秒没有数据即关闭连接
  - UDP：某个目标 120 秒没有回应即释放
  - 把 gVisor 的 TCP 发送/接收缓冲从默认 1 MiB（最大 4 MiB）限制为默认 64 KiB、最大 256 KiB
  - SOCKS 拷贝缓冲从 256 KiB 降到 32 KiB

内存会跟着仍开着的连接数涨，不是关掉的连接没释放。wireguard-go 的用户态协议栈（gVisor，2025-05-03）给每条 TCP 默认分配 1 MiB 发送缓冲和 1 MiB 接收缓冲。几百条长连接就会到约 1 GiB。bde-2 上 socks5fix2 运行约 10 分钟、约 790 条 ESTAB 时 RSS 为 971 MiB，大约每条 1.2 MiB，和这个默认值相符。

重新编译（Go 1.26 或更高）：

```bash
git clone https://github.com/windtf/wireproxy && cd wireproxy
git checkout e00074911d2e8b23bac6b74703fa1a2b522cff2b
git apply /path/to/socks5fix2.patch
CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath \
  -ldflags "-s -w -X main.version=v1.1.3-9-ge000749-socks5fix3" ./cmd/wireproxy
```

上游正式版包含同样的修复后，可删除此目录并恢复 `menu.sh` 中的下载地址。
