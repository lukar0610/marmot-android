<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="gui/docs/logo-dark.png">
    <img src="gui/docs/logo.png" alt="yamabiko" height="130">
  </picture>
</p>

[English](README.upstream.md) | [日本語](README.ja.md) | **简体中文**

# yamabiko

**为不可靠链路准备的 VPN 客户端。** yamabiko 把一台电脑的全部流量，或只有你选中的那些应用，经 [tsubasa](https://github.com/AFK-in-RL/tsubasa) 隧道送到你自己运行的服务器，并为每条连接决定它是走隧道还是直接出去：按地址、按应用、按域名。它运行在 Windows 和 Linux 上，在 FreeBSD 和 macOS 上也能跑但功能少一些（见*限制*）；一个程序、一个配置文件，还带一个桌面面板。

让隧道在糟糕的线路上依然可用的是 tsubasa：丢掉的包它直接重建，而不是等重传；它把一条会话摊到多条线路上，并且不发送会被线路丢掉的大小的包。在一条真实的国际线路上，把「1 条线路、不做纠错」换成「8 条线路、带纠错」后，一次 echo 测试的丢包率从 21% 降到 0.033%。

![面板：每个出口的站标，正在使用的出口显示为车站站牌，通道以及它们所设的节点，会话的各条线路显示为轨道](gui/docs/service.png)

## 快速开始

**1. 一台服务器。** 在一台你能连到的 Linux 机器上，从 [tsubasa](https://github.com/AFK-in-RL/tsubasa) 安装 `tsubasa-tun`（下它的 release 压缩包，或者 `go install github.com/AFK-in-RL/tsubasa/cmd/tsubasa-tun@latest`），用 root 运行：

```sh
TSUBASA_PASSWORD='a long random secret' \
  tsubasa-tun -mode server -tun-addr 10.9.0.1/24 -gateway -fec -obfs -streams
```

**不要漏掉 `-streams`：在差的线路上，速度的大半来自它。** 带上它，TCP 走流（streams）；没有它的服务器照样能服务 yamabiko，只是 TCP 会一个包一个包地走。100 Mbit/s、丢 5% 的包时，下载走前一种能到 87，后一种只有 16 到 62。程序必须是 `tsubasa-tun`：`tsubasa-server` 不接受 streams。

加上 `-multi` 可以服务多个客户端，此时每个客户端需要各自的一个 `tun-addr`。tsubasa 的 [`deploy/exit.toml.example`](https://github.com/AFK-in-RL/tsubasa/blob/main/deploy/exit.toml.example) 就是这条命令写成的配置文件，每行都有解释，旁边还有配套的 `yamabiko.toml`；它的 `deploy/systemd/` 里有一个让服务器常驻的 unit。

**2. 一个配置文件** `yamabiko.toml`，放在你的电脑上：

```toml
password = "a long random secret"     # 或者省略它，改用环境变量 TSUBASA_PASSWORD
exits    = ["home=server.example:15300"]
tun-addr = "10.9.0.2/24"
control  = "unix:yamabiko.sock"       # 给面板用：配置旁边的一个文件，不占端口

[fec]
enabled = true

[obfs]
enabled = true
```

**3. 运行。** 从 [releases](https://github.com/AFK-in-RL/yamabiko/releases) 的压缩包里取 yamabiko，或者自己构建（见下文*构建*），然后用管理员权限运行——创建网络适配器需要它：

- **Windows：** 把 <https://www.wintun.net> 的 `wintun.dll` 放到 `yamabiko.exe` 旁边，然后在以管理员身份打开的终端里执行
  `yamabiko.exe -config yamabiko.toml`
- **Linux、FreeBSD：** `sudo yamabiko -config yamabiko.toml`
- **macOS：** `sudo yamabiko -config yamabiko.toml`。这里的适配器是新的：见*限制*。

**4. 确认 TCP 走的是流。** yamabiko 启动时打印的内容里，或者面板的日志页上，必须有一行写着
**`the exit takes streams`**。如果写的是 `PACKET MODE, NOT STREAMS`（或者在 310.29 及更早的版本里根本没有这一项），说明服务器没带 `-streams`：加上它，重启服务器，再启动 yamabiko。没有它一切也都能用，只是速度不行。
其他原因见[当它很慢的时候](https://github.com/AFK-in-RL/tsubasa/blob/main/docs/setups.md#when-it-is-slow)。

现在所有流量都走隧道，除了国内地址（它们走你普通的网络，`route.domestic`），以及被判定为在国内提供服务的域名（见*域名如何分流*）。没有管理员权限时，用 `socks-listen = "127.0.0.1:1080"` 代替 `tun-addr`，让应用指向这个代理——它收到的一切都送进隧道。

[路由](docs/routing.md)讲了怎么书写「什么走哪里」。[`yamabiko.example.toml`](yamabiko.example.toml) 逐条列出所有设置并带注释；[deploy/yamabiko-windows.md](deploy/yamabiko-windows.md) 里有更多 Windows 的内容，`deploy/systemd/` 里有 Linux 的 unit。面板从 `gui/` 构建；见 [gui/README.md](gui/README.md)，那里还写了 Mac 在打开 `Yamabiko.app` 之前需要交代的事项。

## 它能做什么

- **两种运行方式。** 一种是承载所有 IP 流量的网络适配器，需要 root 或管理员权限；另一种是本地 SOCKS5 和 HTTP-CONNECT 代理，不需要任何权限，它的连接由用户态的 TCP/IP 栈送进隧道。SOCKS5 一侧也支持 UDP（UDP ASSOCIATE），供能经代理发 UDP 的游戏、语音和 QUIC 使用。
- **代理是给用不了适配器的东西准备的**：没有那些权限的机器、只接受代理的应用、家里的设备。它把收到的一切都送进隧道。国内网段、域名分流、通道、按应用路由和网关都是适配器才有的。不建议把它放在另一个代理客户端后面当那个客户端的出口：那种用法没测过，表现也不保证。那个客户端决定什么走哪里、自己应答域名，规则 yamabiko 看不到。
- **多台服务器。** 把它们列在 `exits` 里就能切换，而且不丢适配器、路由和 DNS：旧隧道继续送流量，直到新的隧道起来。正在用的服务器在有流量要发时不应答，而下一条应答了，yamabiko 会自己切过去。`nodes` 则接受 `tsubasa://` 链接，每条有自己的服务器、密码和传输方式。带适配器时，换出口或换节点不用重启：yamabiko 在正在用的那条旁边去连新的，等它应答才切换（20 秒没应答就放弃、留在原处）。新连接走新的，已经在走的在旧的上面走完，旧的等它们走完、并且一分钟没有流量之后放掉，或者十分钟后放掉。
- **订阅。** 一个提供 `tsubasa://` 链接列表的 URL 可以填充 `nodes`。再拉一次会替换掉上次给的内容，并保留你手动添加的节点。
- **按地址分流。** 国内地址没必要绕路：`route.domestic = "jp"` 用两位国家代码指定「家」在哪里，注册给这个国家的网段不走隧道；`"none"` 表示不排除任何国家。不写时是 `"cn"`（更早的写法 `route.china-direct` 仍然会被读）。每个国家的网段表是内置的，来自各区域注册局的分配数据：它说的是谁持有某个网段，而不是主机在哪里，所以放在别处注册的网段上提供的站点，除非规则或探测另有结论，否则会走隧道。`route.direct` 对你自己指定的网段做同样的事，`route.rules` 接受 `cidr,203.0.113.0/24,direct` 这样的规则（Windows 和 Linux）。
- **按应用分流。** 打开 `[apps]` 后，每个应用归到三类之一：`direct`（不走隧道）、`smart`（走隧道，且它的 DNS 会送给经隧道到达的解析器 `apps.smart-dns`，这样分地区解析结果不同的域名会得到和服务器那边一样的结果）、`proxy`（走隧道，默认）。
- **按域名分流**，在 DNS 提问时决定；见下一节。
- **通道：规则自己的出口。** `[lanes]` 给出口选择起名字，每个指向一个节点（`work = "Backup-UDP"`）；以某个通道名结尾的规则所管的内容，经那个节点的隧道走，其余的都走当前在用的节点。每个通道的节点有自己的会话，有自己的丢包测量、纠错和线路；见*通道*。
- **节点可以放在中继后面，而会话仍然是自己的。** 节点的链接可以用一串中继（`tsubasa-middle`）代替服务器：`tsubasa://own-password@relay.example:15300?via=chain-password#Home`。地址是链的第一跳中继，`via` 是链的密码；会话是与链末端的服务器之间建立的，用节点自己的密码，任何中继都没有这个密码。中继搬的是它读不懂的字节，服务器凭自己的密码认出客户端，TCP 端到端地走流——只经中继的话就只能按包走。每一跳自己修复自己的丢包，有自己的 look；链接里关于线路的部分（`obfs`、`look`、`transport`）说的是到第一跳中继那一跳。服务器用 `-carry-listen` 接收链的最后一跳。此时适配器的 MTU 在默认 `mtu` 下是 1343，环境更小则更小，除非另外设了 `tun-mtu`。在真实线路上，经一个与两端都是 160 ms 往返的中继，这样下载跑到 45 Mbit/s，而把会话在中继处断开时是 27。
- **选择用什么承载隧道。** `transport = udp | tcp | auto | faketcp | faketcp-auto`：`tcp` 是一条 TLS 流，用于不承载 UDP 的网络；`faketcp`（Linux；Windows 上需要 WinDivert，见 `deploy/yamabiko-windows.md`）给包加上 TCP 头，用于对 UDP 比 TCP 更差的网络。`paths = 4` 表示同时用四条到服务器的线路。服务器监听一段端口时，yamabiko 会自己找出每个方向上丢得最少的线路，这里不用设。
- **选择隧道长什么样。** `[obfs]` 让任何包里都不留固定字节。`look = "quic"` 配上 `look-name = "a.site.example"`、代替它并走 UDP 时，每个会话开起来就像 Chrome 向那个站点打开 HTTP/3 连接一样，首包是抓下来的 Chrome 158 的样子，并让每个包都有 QUIC 包的形状；在 fake-TCP 或 TCP 上，`look = "tls"` 用 Chrome 的 TLS ClientHello 开头。服务器以 `-look quic -look-site a.site.example:443` 运行时，在任何探测它的人看来就是那个站点。写进 `tsubasa://` 链接是 `look=quic&sni=a.site.example`。tsubasa 的 *How it works* 讲了 look 模仿了什么、没模仿什么。
- **TCP 走流。** 服务器带 `-streams` 运行时，一条 TCP 连接止于 yamabiko，由服务器重新打开，于是只有一层重传而不是两层；在每向丢 7.5% 的受控测试里，这使下载从约 10 Mbit/s 变成约 32 Mbit/s（测量数据见 tsubasa 的 *How it works*）。`streams.tcp = false` 让 TCP 留在包模式。UDP 仍然按包走，由纠错保护。`max-rate = "30M"` 给出线路的上传速度，流不会超过它；服务器的 `-max-rate` 对下载做同样的事。`conn-window`（32M）规定所有下载合计能领先应用已读多少；一条连接占它的四分之一。如果被告知了内存上限（像手机上那样），yamabiko 改取该上限的四分之一。
- **本地控制地址。** `control` 通过 HTTP 提供 `/status`、`/switch`、`/config`、`/connections`、`/nodes`、`/subscription`、`/logs` 和 `/quit`，只对本机的程序开放。`control = "unix:yamabiko.sock"` 是配置文件旁的一个 socket 文件，不占端口，只有配置文件的所有者能用（Windows 上：能写它所在目录的人）；请求方式是 `curl --unix-socket yamabiko.sock http://localhost/status`。`control = "127.0.0.1:9301"` 和以前一样是地址加端口，来自其他地址、带其他 `Host`、或来自网页脚本的请求会被拒绝。面板从它旁边的配置里读 `control`。`metrics` 提供 JSON 和 Prometheus 指标。
- **桌面面板。** `gui/` 里的面板显示当前在用哪个出口、每个出口状态如何、最近两分钟的流量、日志、设置和订阅，并且在两者并排安装时启动、停止、重启 yamabiko。提权运行的 yamabiko 进程拥有适配器和路由；面板只与它对话。

## 域名如何分流

在适配器模式下，yamabiko 读取应用发出的 DNS 提问，并在应用发起连接之前，就为每个域名决定它是否走隧道。[路由](docs/routing.md)完整讲了规则：规则怎么写、哪条优先、会读哪些列表，以及为别的客户端写的规则会怎么处理。

- **规则优先。** `route.rules` 接受关于域名的规则：
  - `suffix,example.com,direct`：这个域名以及它下面的所有域名
  - `domain,www.example.com,proxy`：只有这一个域名
  - `keyword,tracker,block`
  - `list,cn.txt,direct`：配置文件旁一个文件里的所有域名，支持这类列表公开发布的每种形式
  - `list,https://lists.example.org/ads.txt,block`：同上，只是列表在某个地址上。yamabiko 在隧道起来后获取它，把副本保存在配置旁边，副本满一天时再取一次（`route.refresh` 可以改这个时长；`"0s"` 表示只取一次）；启动时读副本、不等任何东西；没有规则再引用的副本会被删掉

  最具体的规则胜出，与规则的书写顺序无关。
- **列表里的网段也走它这一边。** 列表发布时，域名旁边还带网段（`IP-CIDR,203.0.113.0/24`，或者只有一段范围）。走直连的列表里，那些网段会得到隧道外的路由；其余的走隧道，走规则指定的通道（如果规则指定了的话），规则是 `block` 时它们的包会被丢掉。包含某个地址的最窄网段拥有它；显式写出的地址规则（`cidr,...`）优先于同宽度的列表网段。路由随列表变化；已经自己拥有路由的网段保持原样。列表里的 IPv6 网段会被略过。
- **然后是一次探测。** 对没有规则覆盖的域名，yamabiko 会经隧道问一个解析器：国内网络上的客户端会得到什么答案（`names.subnet` 是这个提问所用的网段：省略时用 `route.domestic` 所指国家的网段，没有国家时就不探测）。如果那个地址属于直连范围，就认为这个域名在国内就能提供：接下来六个小时，它的提问走隧道外的国内解析器，流量也留在隧道外。其他域名都留在隧道里，在隧道里解析。
- **整个站点一起判断。** 探测会把这个域名所在的站点一起分了（www.example.com 的站点是 example.com），于是同一站点的其他域名不用各自等一次探测就走了同一条路。其中某个域名，如果它的国内答案里没有直连地址，那么它的答案发出前会单独再探一次；如果它是因为站点被分到隧道才进隧道的，则在后台探测，留给下次。
- **不编造答案。** 应用被告知的每个地址都是解析器给过的。如果某个答案里的地址可能会与它的域名走相反的路，yamabiko 会在应用拿到答案之前，为这一个地址单独加一条路由。
- **记住，并加密。** 探测的结果跨重启保留（`names.remember`，除非关掉，默认开启）：用 AES-256-GCM，密钥在 Windows 上由 DPAPI 封装给 yamabiko 运行所用的账号，在 Linux 上放在只有 root 可读的文件里。关掉之后，保留下来的内容会被删除。
- **按你的要求走 HTTPS。** 写成 https 地址的解析器（`domestic = ["https://223.5.5.5/dns-query"]`）按 DNS over HTTPS 询问，出去的方式和以前一样：国内的那些从本机直连解析器、不过隧道，这样你所在的网络既读不到提问，也不能自己作答。它的主机可以是域名（`https://dns.alidns.com/dns-query`），那会去问你网络自己的解析器；探测用的解析器按地址写。连接在 yamabiko 启动时打开，最后一个问题过后保留三分钟；期间被解析器关掉的连接会立刻重开，所以一个问题能直接找到连接、只花一个往返，和 UDP 一样。对一个 30 秒没提问就关连接的公共解析器实测：UDP 7 ms，HTTPS 7 到 8 ms，停 45、90、150 秒之后也一样——而「问的时候才连」的客户端要 24 到 27 ms。

`[names]` 里放要问的解析器和探测所用的网段。面板的域名页显示每个域名走了哪边、为什么，保存规则后不用重启就生效。

**探测的准确率。** 用内置的表在 163 个域名上试（国内站点、别处的站点、以及别处但国内也有服务器的站点），与直接问国内解析器的结果一致的有 160 个。另外三个，`baidu.com`、`ctrip.com` 和 `huawei.com`，对探测的回答就像对外地客户端的回答一样，所以留在隧道里——以前所有域名都是这样；写规则可以把它们纠正过来。没有一个别处的域名被分到国内，被分到隧道的域名也从不拿去问国内解析器。

## 通道

通道是出口选择的一个名字。走隧道的流量默认都由当前在用的节点承载，除非规则另有指定；通道让规则可以有别的指定。

```toml
[lanes]
work  = "Backup-UDP"
media = "Main-TCP"

[route]
rules = ["suffix,example.org,work", "list,media.txt,media", "cidr,203.0.113.0/24,work"]
```

一条规则本可以写 `proxy` 的地方，写的是一个通道名时，它管的内容就走隧道、经该通道所设的节点。

- **在 DNS 提问时决定。** 一个域名的通道和其它关于域名的规则一样，在 DNS 提问处决定。提问本身走通道的节点，所以域名从那边的视角解析，答案里的地址也就属于这个通道：连向这些地址的连接走通道的节点。应用被告知的每个地址仍然都是解析器给过的。
- **每个在用的节点各有一条会话。** 通道的节点与正在用的节点并行运行，有自己的丢包测量、纠错和线路。设到同一个节点的通道共享它的会话；没有承载流量的会话只发 keepalive，别的什么都不发。
- **关闭，而不是改走别处。** 通道的节点不应答时，这个通道就是关闭的：它的连接被拒绝，不会改走别的节点。规则写通道，就是写明这个出口很重要。通道设到配置里已经不再有的节点时同样关闭，yamabiko 启动时也会说明。
- **运行中可以设置。** `POST /switch?exit=NODE&lane=LANE`，或者面板看板上通道旁边的选择器，可以把一个通道设到另一个节点。节点应答后，它的新连接走那边；进行中的连接在原处走完；节点不应答则什么都不变。这个选择会写进配置。通过控制地址或面板保存的配置，其中的通道随规则一起生效，不用重启。
- **一个地址，两个域名。** 通道里的域名和不在通道里的域名被回答成同一个地址时，这个地址归通道：不在通道里的域名哪个出口都能用，通道里的域名只能用它的那个。两个通道的域名之间，后到的回答占据这个地址；`/status` 会统计这种情况发生了多少次（`lane_conflicts`）。
- **什么不走通道。** 域名是 yamabiko 从没见过的连接（自带加密 DNS 的应用、直接敲进去的地址）走正在用的节点。地址规则可以为它们指定通道：`cidr,203.0.113.0/24,work`；带网段的列表也可以（`list,media.txt,media`）。

通道需要 `nodes`（每个出口一条 `tsubasa://` 链接）和适配器：同时有 `[lanes]` 和 `socks-listen` 的配置，或者没有 `nodes` 的配置，会被拒绝。同时使用的两个节点应该是不同的服务器。

在一条真实线路上用两个出口试过。不在通道里的域名走正在用的节点，通道里的域名走通道的节点，各三次，它们的提问也是从相应的出口问出去的。通道的节点不可达时，它名下的域名失败，没有任何流量跑到另一个出口。一个 6 MB 的下载在它的通道被设到另一个节点的过程中照常跑完，之后那个通道上的下一个请求从新节点出去。

## 限制

- **除非配置里写了要承载，IPv6 会被拒绝。** 隧道起来期间，yamabiko 把本机的全局 IPv6 流量接进适配器并在那里拒绝，这样应用会回退到 IPv4，而不是绕开隧道到达 IPv6 目的地；`route.ipv6 = "direct"` 则让 IPv6 绕过隧道。本地网络上的 IPv6 不受影响。这条路由建立不了、而机器又有 IPv6 出口时，yamabiko 宁可启动不了，也不让 IPv6 留在隧道旁边；没有 IPv6 出口的机器照常启动。在 Windows 11 上实测：到 IPv6 地址的 TCP 连接大约两秒后被拒绝，多出来的时间来自 Windows 在相信这个拒绝之前的重试；UDP 应用不会被通知，只能等超时。Linux 上连接在 1 毫秒以内失败。
- **经隧道的 IPv6** 是 `route.ipv6 = "tunnel"`，适配器的 IPv6 地址写在 IPv4 地址之后：`tun-addr = "10.9.0.2/24,fd09::2/64"`，地址要落在服务器适配器的 IPv6 网段里（服务器以 `-tun-addr 10.9.0.1/24,fd09::1/64` 启动；带 `-peers` 的服务器像写 IPv4 那样为它的客户端列出地址）。两者要一起写，否则配置被拒绝。然后：
  - 到 IPv6 地址的 TCP 走流，由出口用自己 IPv6 地址打开：出口只需要自己有 IPv6，别的都不要。UDP、ICMPv6 以及 `streams.tcp = false` 的 TCP 按包走，由出口的 `-gateway` 像转发 IPv4 那样转发。
  - 直连的内容走 IPv4。被规则判为直连、或被探测判为国内的域名，不会被告知任何 IPv6 地址；尚未判定的域名的 IPv6 提问，和它的 IPv4 提问一样等探测结果。没有直连的 IPv6 网段。
  - 通道的域名在 IPv6 上保持它的通道；地址规则也可以给 IPv6 网段指定通道（`cidr,2001:db8:7::/48,work`）。
  - 经 IPv6 问解析器的问题，和别的一样被读取。
  - 承载的是全局单播 IPv6（2000::/3）。别的站点的唯一本地地址不路由进来；适配器对自己这条链路上的（多播、链路本地）不发出去。
  - 适配器上有唯一本地地址（fd00::/8）时，对同时有 IPv4 和 IPv6 地址的域名，系统更偏好 IPv4：IPv6 用来到达那些只有 IPv6 的域名和地址。

  在 Linux 上跑过。在网络命名空间里、用两个出口和它们的网关：ICMPv6、UDP、流和包两种形式的 TCP；只有 IPv6 地址的域名；被判直连而没被告知 IPv6 的域名；按域名（两种地址族都试过）和按 IPv6 网段指定通道。还有从一台自己没有 IPv6 的机器经真实网络上的出口：经 IPv6 到达的服务看到的是出口的 IPv6 地址，并从上面下了 2 MB。FreeBSD 14.5 上适配器有两个地址和路由，两种地址族都能应答到出口为止，停止时全部撤掉；出口以外的网络没从那里访问过。Windows 和 macOS 走同样的适配器路径，但没有跑过；手机也没有跑过——手机上适配器由配置里写的地址给定。
- **DNS。** yamabiko 给它的适配器配解析器（`dns`；默认 `1.1.1.1` 和 `8.8.8.8`），让域名由你选的解析器经隧道来解析，而不是由本地网络给的那个。Linux 上这通过 systemd-resolved 进行；resolved 不管 DNS 的地方，系统的解析器保持原样，yamabiko 启动时会说明。Windows 上适配器被给以最低的接口 metric，好让它的解析器被先问，但解析器不应答时，Windows 仍可能去问别的适配器的。
- **崩溃之后的路由。** yamabiko 为每个保持直连的网段加一条路由（`cn` 大约 5500 条），退出时删掉：在 Windows 11 上，8797 条，加进去花了十分之一秒，整个退出花了半秒。要是被强杀，下次启动会清掉上一次留下的（Windows 上强杀后 8797 条全部清掉，之后表恢复到原来的 37 条；Linux 上相同）；重启无论如何都会清掉。
- **只在系统明文提问的地方读取域名**：端口 53 上的 UDP 提问。浏览器自己加密的 DNS，或者走 TCP 的提问不会被读取，它们的域名按地址走。`dns = []` 时不改动系统的解析器；而那个解析器如果在本地网络上，它的提问根本到不了适配器。
- **未被规则命名的站点的第一个提问要等探测结果**，大约一个到服务器的往返；同一个站点其他域名之后的提问，六小时内不用等。单地址路由在 Linux（网络命名空间）、以及带管理员权限的 Windows 11 上测过：建立、在系统自己的表里看到、停止时删除、强杀后由下次启动删除。
- **按应用路由的 `direct` 组是最没被验证的部分。** 把直连流量从物理网卡送出去的代码有单元测试，但还没有在管理员权限下对着真实应用验证过。如果它起不来，那些流会改走隧道，而不是失败。
- **代理可以服务家里的设备。** `socks-listen` 绑在它们能到达的地址上时，它只服务本机所在的私有网段、不及其外，所以一台没有显示器的机器可以当全家的代理。`yamabiko -new-key phone` 为一个设备生成密钥（256 位随机数，作为代理密码给出）并打印它的代理应用能导入的链接；面板的设备页做同样的事，还把每条链接显示成可扫的二维码。生成或撤销的密钥几秒内生效，不用重启。一旦有了密钥，除本机之外的每个设备都必须给出一个，`socks.no-key` 里列出的除外。SOCKS5 和 HTTP 代理的密码是明文传的，所以在和别人共享的网络上，密钥能挡住别人用这个代理，但挡不住他们读到密钥。
- **家庭网络的网关**（Linux）。开了 `gateway.enabled` 后，把本机当网关的设备（电视、游戏机这类给不了代理的）会像本机自己的流量一样被处理：进隧道或直接出去；它的 DNS——不管发给哪个服务器——也会像本机的 DNS 那样逐域名分流（见*域名如何分流*）。
- **SOCKS 模式经隧道解析域名**，走 `apps.smart-dns`（默认 `1.1.1.1`）。在服务器到不了那个解析器的网络上，域名会失败，而到地址的连接还能用；把它指到一个能到的解析器上。
- **FreeBSD 有适配器和代理，没有其余的。** 在 FreeBSD 14.5 虚拟机里测过：带分流路由的适配器；停止时、以及强杀后下一次运行时的路由删除；域名判定所用的单地址路由；以及 DNS。按应用路由没有（要它的配置在启动时被拒绝），家庭网络的网关没有，面板也没有。代理和域名分流跑的是 Linux 上也跑的代码，但没有在那边端到端试过。DNS 通过 `resolvconf` 设置（在它管理 `/etc/resolv.conf` 的地方）；手工维护的那个文件（比如静态地址的主机上）不动，此时域名只为走隧道的解析器上的提问分流。yamabiko 被强杀会在 `resolv.conf` 里留下它的解析器，直到它再次运行，或者执行 `resolvconf -d yamabiko0`。
- **通道是在 Linux 上试的。** 上面那次运行适配器在 Linux 上；Windows 上同样的代码有测试，但没有对着服务器跑过。
- **macOS 有适配器和代理，没有其余的，而且适配器是新的。** 它是 utun，由系统命名；路由像 FreeBSD 上那样建立，每个开启中的网络服务的解析器用 `networksetup` 设置，退出时放回。在 CI 里的 Mac 上以 root 跑过：设备、它的地址、分流隧道的路由、IPv6 的拒绝和解析器，建立和撤掉；还有 yamabiko 端到端对着同一台机器上的出口——一个 UDP 包经适配器出去并回显回来，退出时所有路由和接口都消失，强杀那次留下的路由由下一次清掉。那里没有跑过：经适配器的 TCP（两端在同一台机器上会打环），以及任何手工操作。没有网关，也没有按应用路由。
- **iOS 是预览，Android 还没有。** `mobile/vpn` 是 yamabiko 作为 iOS 系统 VPN 服务时的样子：在系统拥有的适配器上做适配器模式。它的核心在桌面上测过，构建会编译出这个应用，但还没有在任何手机上跑过；发布包里它不带签名，给有 Apple Developer Program 会员资格的人签名用。`mobile/trial` 是只有代理、放在一个应用里的版本，构建时在模拟器里跑。见 `mobile/vpn/README.md`。

## 构建

Go 1.27.3 或更高。

```sh
go build ./cmd/yamabiko
```

一个发布版本是每个系统、每种处理器一个压缩包，里面有不用 cgo 构建的命令、这份 README、变更日志和示例配置，还有一个覆盖所有压缩包的 `SHA256SUMS`；`deploy/build-release.sh VERSION` 生成它们。

`cmd/` 里还有三个不属于安装内容的工具：`approbe` 和 `procdump` 展示按应用路由在机器上看到的进程（只读、不需要权限），`gencountries` 重新生成内置的各国地址范围表。

## 与 tsubasa 的关系

yamabiko 引用 tsubasa 的包；两端说的是 tsubasa 的线协议，规格在它仓库的 `PROTOCOL.md` 里。`yamabiko -version` 打印构建版本以及它所说的协议版本。

## 社区

- 群组，提问和交流：<https://t.me/tsubasahub>
- 频道，发布和通知：<https://t.me/tsubasafly>

## 许可

采用 [PolyForm Noncommercial License 1.0.0](LICENSE)（`PolyForm-Noncommercial-1.0.0`）：这是源码可用（source-available）许可，不是开源许可。简单说（以许可正文为准）：任何人可以为非商业目的使用、修改和转发 yamabiko，例如个人学习、研究和实验，或者业余项目；慈善机构、学校、公共研究机构和政府机构也一样。任何商业用途，包括在公司内部使用或基于它构建付费服务，都需要作者另行许可：请通过本仓库的 issue 询问。转发的副本要带上许可和 [NOTICE](NOTICE) 里的 `Required Notice:` 一行。

它构建所用的库保留各自的许可（Go 标准库和 golang.org/x 是 BSD 风格，gVisor 和 google/btree 是 Apache 2.0）；每个发布压缩包都在 `THIRD-PARTY-LICENSES.txt` 里连同正文一起列出。

如果你提交改动，即表示你同意作者可以按这些条款、以及任何其他条款（包括商业许可）分发它。
