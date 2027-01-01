# wireproxy v1.1.3-9-ge000749-socks5fix2

自编译的 wireproxy，修复 SOCKS5 连接泄露导致的内存增长。`menu.sh` 只安装此版本，不再下载官方版。

- 上游：https://github.com/windtf/wireproxy 提交 `e00074911d2e8b23bac6b74703fa1a2b522cff2b`
- 改动：`socks5fix2.patch`
  - TCP：客户端断开后，远端连续 60 秒没有数据即关闭连接
  - UDP：某个目标 120 秒没有回应即释放（代码来自 https://github.com/things-go/go-socks5/pull/150 ）

重新编译（Go 1.26 或更高）：

```bash
git clone https://github.com/windtf/wireproxy && cd wireproxy
git checkout e00074911d2e8b23bac6b74703fa1a2b522cff2b
git apply /path/to/socks5fix2.patch
CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath \
  -ldflags "-s -w -X main.version=v1.1.3-9-ge000749-socks5fix2" ./cmd/wireproxy
```

上游正式版包含同样的修复后，可删除此目录并恢复 `menu.sh` 中的下载地址。
