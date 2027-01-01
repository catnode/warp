# warp

English | [中文](README.md)

A script that installs Cloudflare WARP on Linux servers, with a wireproxy build that fixes the SOCKS5 memory leak.

## Usage

Run as root to open the menu:

```bash
wget -N https://raw.githubusercontent.com/catnode/warp/main/menu.sh && bash menu.sh
```

After installation, use `warp [option]`:

| Option | Action |
| --- | --- |
| `w` | Install wireproxy, which provides a local SOCKS5 proxy |
| `y` | Turn wireproxy on or off |
| `4` / `6` / `d` | Add a WARP IPv4 / IPv6 / dual-stack network interface |
| `o` | Turn the WARP network interface on or off |
| `i` | Change the WARP IP |
| `v` | Update the script from this repository |
| `u` | Uninstall |
| `h` | Show all options |

## Patched wireproxy

The official wireproxy v1.1.3 leaks connections in SOCKS5 mode, so its memory keeps growing. `menu.sh` in this repository installs only a self-built patched version and no longer downloads the official one; if the download fails, the installation stops. amd64, arm64 and s390x are supported.

- TCP: after the client disconnects, the connection is closed once the remote has sent nothing for 60 seconds
- UDP: a destination is released after 120 seconds without a reply

New installation:

```bash
wget -N https://raw.githubusercontent.com/catnode/warp/main/menu.sh && bash menu.sh w
```

If wireproxy is already installed (systemd, run as root; on arm64 or s390x, replace `amd64` in the file name):

```bash
cd /tmp
wget -O wp.tar.gz https://raw.githubusercontent.com/catnode/warp/main/wireproxy/socks5fix2/wireproxy_linux_amd64.tar.gz && systemctl stop wireproxy && tar xzf wp.tar.gz -C /usr/bin/ && systemctl start wireproxy
wireproxy -v
```

`wireproxy -v` should then print `v1.1.3-9-ge000749-socks5fix3`.

Notes:
- Do not run `warp v` in a previously installed script: it updates from another source. Download `menu.sh` from this repository with the command above first.
- For the source patch, checksums and build steps, see [wireproxy/socks5fix2](wireproxy/socks5fix2/README.md).

## Changelog

- 2027.01.01: wireproxy now uses the patched build instead of the official one; `warp v` updates from this repository.

## License

[GPL-3.0](LICENSE). This repository is a modified version of [fscarmen/warp](https://gitlab.com/fscarmen/warp), modified since January 1, 2027.
