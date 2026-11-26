# Alpine Linux TCP/UDP 连接监测与超限重启

此安装脚本适用于使用 OpenRC 的 Alpine Linux。它通过 `tcpdump` 被动观察指定网卡上的 TCP 和 UDP 流量，估算近期活跃会话数；每轮观察 3 分钟后统计一次。会话数**大于 500**时，调用系统 `reboot` 重启 VPS。

> 这是基于抓包的活跃会话估算，不是内核 conntrack 表的精确计数，也不会限制内核最多只能建立 500 个连接。若超限状态在重启后仍持续，机器可能再次重启。请先确认 VPS 上的服务允许自动重启。

## 一键安装

以 root 身份在 Alpine VPS 执行：

```sh
wget -qO- https://raw.githubusercontent.com/steamzero2er/installConnwatchAlpine/main/install-connwatch-alpine.sh | sh
```

命令会从 GitHub 下载脚本并立即交给 `sh` 执行。安装需要联网，并会通过 `apk` 安装 `tcpdump`。默认监测网卡为 `eth0`；如果机器网卡名称不同，请使用下面的自定义参数安装。

## 自定义安装参数

在执行安装命令前设置环境变量。示例：监测 `ens3`，阈值仍为 500，每 180 秒统计一轮：

```sh
wget -qO- https://raw.githubusercontent.com/steamzero2er/installConnwatchAlpine/main/install-connwatch-alpine.sh |
  CONNWATCH_IFACE=ens3 CONNWATCH_LIMIT=500 CONNWATCH_INTERVAL=180 sh
```

可选参数：

| 变量 | 默认值 | 说明 |
| --- | --- | --- |
| `CONNWATCH_IFACE` | `eth0` | 抓包监测的网卡 |
| `CONNWATCH_LIMIT` | `500` | 超过此值时重启；达到 500 本身不会重启 |
| `CONNWATCH_INTERVAL` | `180` | 每轮抓包统计的秒数，即 3 分钟 |
| `CONNWATCH_TCP_IDLE` | `600` | TCP 会话连续无流量多久后从计数中清除，单位秒 |
| `CONNWATCH_UDP_IDLE` | `120` | UDP 会话连续无流量多久后从计数中清除，单位秒 |

## 查看状态和记录

```sh
rc-service connwatch status
cat /etc/connwatch.conf
tail -n 50 /var/log/connwatch.log
tail -n 50 /var/log/connwatch-service.log
```

实时查看统计日志：

```sh
tail -f /var/log/connwatch.log
```

## 停止或卸载

停止服务并取消开机启动：

```sh
rc-service connwatch stop
rc-update del connwatch default
```

卸载服务文件和脚本（配置、日志及 `tcpdump` 包会保留）：

```sh
rm -f /etc/init.d/connwatch /usr/local/sbin/connwatch.sh /usr/local/libexec/connwatch.awk
```

## 安装内容

- OpenRC 服务：`/etc/init.d/connwatch`，默认加入 `default` 启动级别。
- 配置：`/etc/connwatch.conf`。
- 监测程序：`/usr/local/sbin/connwatch.sh`。
- 统计日志：`/var/log/connwatch.log`。
- 服务输出日志：`/var/log/connwatch-service.log`。

卸载后如不再需要 `tcpdump`，可另行执行 `apk del tcpdump`；若其他程序依赖它，请勿卸载。


