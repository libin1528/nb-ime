# NB 远程语音 V2 联调手册

首轮仅覆盖 iPhone。保留原 SSH 入口，按设备启用。公网侧按[运维接入说明](../../docs/nb-voice-v2-ops.md)准备。ITX 上的内网网关已于 2026-12-25 安装，当日已在机主指定的一台 iPhone 上启用。以下安装步骤仅供新环境参考，不在现有实例上重复执行。

## ITX 实装记录

- Windows 11，部署目录为运行账号下的 `%USERPROFILE%\NBVoiceV2`。独立 Python 3.12 虚拟环境，libopus 1.6.1（conda-forge win-64，包 SHA-256 为 `0ca8a5f9c6505344d3c57068b50d2cfffe497e3ce1aa697deb46d8ab502d3cfa`），本机库名为 `opus.dll`。授权表 `devices.txt` 初始为空。网关源文件 SHA-256 为 `76acf9a7d361e6d70d069962fd2963ce28a48ff6bc138576f93525db5177420b`。
- 任务 `NBVoiceV2` 以 S4U、Limited 运行，开机延迟 30 秒，失败后间隔一分钟重试，最多五次。网关只绑定 127.0.0.1:7616。Windows IP Helper 通过 [portproxy](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/netsh-interface) 将 192.168.2.207:7616 转发至该回环地址。[防火墙规则](https://learn.microsoft.com/en-us/powershell/module/netsecurity/new-netfirewallrule) `NBVoiceV2-LAN-7616` 仅允许专用以太网、iphlpsvc、TCP 7616、该本地地址和来源 192.168.2.0/24。保留共享 Python 的原入站阻止规则。网关只看到转发进程，客户端来源控制和限速须在入口执行。
- 运维应确认 DHCP 地址保留。地址变化时该映射不会自动转到新地址。回源使用内网明文 HTTP 和 WS，不对公网发布该端口。
- 维护前核对 `Get-ScheduledTask NBVoiceV2`、`netsh interface portproxy show v4tov4` 和 `Get-NetFirewallRule -Name NBVoiceV2-LAN-7616`。撤回内网入口先执行 `Disable-NetFirewallRule -Name NBVoiceV2-LAN-7616`，再核实目标后执行 `netsh interface portproxy delete v4tov4 listenaddress=192.168.2.207 listenport=7616 protocol=tcp`。仅需撤销内网入口时保留本机网关。彻底停用时另行停用并停止 NBVoiceV2 任务，保留设备表和原服务。

## 1. ITX 本机预检

Windows 上准备独立目录、普通服务账号、64 位 Python 3.11 或更新版本和同架构的受信任 libopus 动态库。校验 DLL 来源和摘要，限制目录和设备授权表的写权限。不要从公网接受 DLL 路径或设备注册请求。确认 7616 空闲，6016、6017、6018 仍在本机回环监听。只运行一个网关进程，分片和重复请求记录在进程内。

在本目录使用 PowerShell，替换示例 DLL 路径，已有授权表不要覆盖。依赖范围见 requirements.txt，正式部署前在目标机锁定已验证版本。

```powershell
$Opus = 'C:\NBVoiceV2\libopus-0.dll'
py -3 -m venv .venv
.\.venv\Scripts\python.exe -m pip install --only-binary=:all: -r requirements.txt
.\.venv\Scripts\python.exe check_loopback.py $Opus
if (-not (Test-Path .\devices.txt)) { New-Item -ItemType File .\devices.txt }
.\.venv\Scripts\python.exe gateway.py --devices .\devices.txt --opus $Opus --port 7616
```

在另一个终端执行 `curl.exe -i http://127.0.0.1:7616/nb/v2/health`。200 只证明进程可用。用 `Get-NetTCPConnection -LocalPort 7616 -State Listen` 核对只绑定 127.0.0.1，再接入运维提供的私有通道。健康检查和 WSS 握手都不能证明识别模型能返回正确文本。新环境先做前台联调，ITX 已配置常驻。

## 2. 手机单独授权

1. 确认目标手机已经有可用的独立 SSH 配对。安装前由机主指定设备。通过受信任的开发安装环境启动主 App，启动参数为 `--nb-voice-v2 https://voice-app.newbaselab.com:21001`。传入已确认的 HTTPS 入口，保留 21001 端口，不含路径、尾斜线或查询串。只录入地址，不自动启用。
2. 取主 App 容器 `Library/Caches/nb-v2.pub`。这是独立于 SSH 的 Ed25519 公钥，以 Base64 表示。核对设备后把该行加入 ITX 的 devices.txt，每行一个公钥，UTF-8 无 BOM，保留原有条目。仅传公钥，绝不导出手机私钥。密钥存在该设备解锁时可用的共享钥匙串。
3. 网关约每 5 秒重读授权表。空表不允许任何设备使用业务接口。表无法读取或格式有误会暂停全部设备。移除一行即可撤销单台设备，下轮检查会关闭相应连接并清理缓存。已转交上游的请求无法撤回。
4. 在手机主 App 的「设置 → 连接与权限 → 高级连接设置」打开「语音 V2 · 压缩与断点续传」，返回「连接与权限」检测后重新弹出键盘。首轮只用非私人测试内容。失败时先关 V2 回到 SSH。V2 不会自行切到明文服务。
5. 机主明确授权安装时启用的设备，也可在登记公钥后通过开发安装工具单独启动主 App，参数为 `--nb-activate-voice-v2 <已录入的 HTTPS 入口> <公钥指纹>`。指纹为 Base64 解码后的 32 字节公钥的 SHA-256 小写十六进制值。随后不带参数重启，核对新生成的 `Library/Caches/connection-status.json` 中的时间、transport、asr、polish 和 alternate。需回退时可使用 `--nb-restore-ssh`，该操作不删除网关授权。

## 3. 传输和恢复

- 入口 TLS 在受信任的代理终止，ITX 当前使用受限的内网明文回源，跨越不受信任的网络时需另加加密隧道。代理能看到明文，禁记请求头和正文。网关不开访问日志。既有识别与润色服务的日志策略须在试用前另行核对。选择 Flash 时沿用原有的云端文本处理方式。
- 除存活检查外，每次握手和 HTTP 请求用独立设备密钥签名。Authorization 使用 `NB2 设备摘要.秒时间戳.随机值.签名`。签名内容按换行连接版本、设备摘要、时间戳、随机值、方法、固定路径和请求体摘要。摘要用 SHA-256 小写十六进制。允许时钟偏差 60 秒，单进程内 125 秒内拒绝重复随机值。重启会清空该表，入口禁止记录和回放请求。
- 语音在手机上按 16 kHz 单声道、20 ms 帧、目标 32 kbps 编码。每句话使用固定 UUID。begin 传任务号、热词和语言，网关返回 ready.next。二进制消息依次为 16 字节 UUID、4 字节大端序号、最多 10 个由 2 字节大端长度引导的 Opus 包。每次采集回调立即发送完整帧。ack.next 表示网关内存已连续接收的分片数。手机最多在途 24 片，末片发出后在同一条连接上紧接着发 commit 和总片数。网关顺序处理并校验总片数，客户端保留分片到收到终稿。
- 按设备和任务号隔离。换网后再次 begin，从网关返回的位置补传。网关丢失状态时从零开始。服务端解码后向回环 6016 发送原协议，回环识别连接失败后可重新识别一次。已提交的任务可重取结果，客户端只消费当前任务的首个终稿。取消或收到结果后发送 cancel 释放缓存。网关空闲 120 秒后由下一次清理回收。重启或超时后可能重复计算，无法跨网关重启保证只计算一次。
- iPhone 只在当前键盘生命周期内保留本轮数据。接近 5 分钟时提示并自动收尾。等待结果可点顶部提示取消。主动取消、收起键盘、扩展被回收或采集进程终止会清空本地未完成录音。输入位置变化时将已返回文本存到历史供确认。未实现跨进程恢复。旧 SSH 路径保留浮点音频，断线后换连接重发整句，仍使用原带宽。
- 网关每轮最多 4 MiB 压缩数据、6000 分片、32 KiB 热词。单设备最多 4 条连接和 24 个任务。仅开放固定润色与状态接口，禁止向网关透传任意 URL。主 App 的 WSS 检测只代表网关握手，不能替代语音验收。

## 4. 联调与退回

对照相同非私人样本测试 SSH 和 V2，记录输入时长、上行字节、松手到返回时间、上屏次数和识别差异。覆盖中文人名、轻声、中英混读、长句、全框改稿。分别测 Wi-Fi 转蜂窝、说到一半离线、离线松手、提交后断开、会话过期、主动取消、改换输入位置和设备撤销。确认未漏句、未重复上屏、未改错框，再决定是否扩大范围。未经确认保留 SSH。

停止试用时先逐台关闭 V2，重新弹出键盘，确认 SSH 听写和改稿可用。停止网关前台进程，确认 7616 不再监听并撤回新增入口。保留原端口和服务。

实现参考 [Apple AVAudioConverter](https://developer.apple.com/documentation/avfaudio/avaudioconverter)、[Opus 解码接口](https://opus-codec.org/docs/opus_api-1.5/group__opus__decoder.html) 和 [aiohttp 服务端接口](https://docs.aiohttp.org/en/stable/web_reference.html)。
