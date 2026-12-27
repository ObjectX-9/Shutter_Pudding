# CCAPI 开发指南

更新日期：2026-12-27。产品：快门布丁。项目代码目录仍为 `R6StyleRemote/`，Bundle ID 为 `com.zhuling.R6StyleRemote`。

## 1. 适配边界

当前目标是 EOS R6 Mark II、固件 1.7.0。机身实际返回型号 `Canon EOS R6m2`，客户端也接受规范化后的 `EOS R6 Mark II` / `EOS R6 Mark 2` 命名。

| 层次 | 当前情况 |
| --- | --- |
| 相机能力 | 已采集 [112 个接口路径](r6ii-endpoints.md)：ver100 83 个、ver110 28 个、ver120 1 个 |
| App 已接入 | 风格切换、K 色温白平衡、色温、曝光补偿、参数读回、配方编辑、明显效果对照、自动重连 |
| 尚未接入 | 实时取景、点击对焦、快门/录像、文件下载/删除、事件监听、完整机身设置面板 |
| 通用化限制 | 型号检查限定 R6 二代；HTTPS 配对绑定现有设备证书与 IP；没有自动发现或多相机配对界面 |

不要因为其他佳能机型也支持 CCAPI 就直接标记兼容。新机型需要重新采集目录、检查字段和 `ability`、验证证书配对及实际操作。

本项目使用官方 CCAPI 远程控制已开放的相机功能；没有向机身安装插件或运行自定义机内程序。导入的富士/理光风格文件属于现有用户定义槽位，本客户端执行的是槽位选择。

## 2. 连接与接口发现

### 2.1 机身准备

实机入口：`MENU → 紫色通信菜单 → 高级连接 → Camera Control API`。此前通用文档里的“Wi-Fi 设置下进入 CCAPI”不适用于本次 R6 二代菜单。

1. 添加连接，将相机和 iPhone 接到同一路由器，或按相机提供的连接方式建立局域网连接。
2. 使用机身显示的完整 URL，包括协议、端口、`/ccapi`，不要默认使用 8080。
3. 本次地址为 `https://192.168.31.234:443/ccapi`，这是当前设备配置，不是通用默认地址。
4. 进行配方测试时使用拍照 P / Av，或满足曝光补偿条件的 M + Auto ISO；客户端不会自动替用户修改 ISO 或拨盘模式。
5. iOS 需要允许本地网络访问。相机保持开机、网络连接待机。

本机升级到 1.7.0 后，官方工具提示 CCAPI 已启用；后续接入其他机型应先查其固件和官方启用要求。

### 2.2 发现顺序

```text
GET <baseURL>                         获取接口目录
  → 解析各 verNNN 下的 path/url 和方法标记
  → 按资源路径选择其最高数字版本
  → GET 已发现的 deviceinformation
  → 确认机型
  → GET 四个配方设置，形成当前值快照
```

本机 `GET /ccapi` 返回 200；`GET /ccapi/ver100/topurlfordev` 曾返回 404。当前代码使用根目录 `/ccapi`，没有开发者端点回退或通用 AVF 探测流程。

目录片段的结构如下；仅展示形状，完整内容见 JSON 快照：

```json
{
  "ver100": [
    {
      "path": "/ccapi/ver100/shooting/settings/picturestyle",
      "get": true,
      "post": false,
      "put": true,
      "delete": false
    }
  ]
}
```

规则：

- `get/put/post/delete` 是方法能力，不是操作结果。
- 按每一个资源分别选择版本，不能给全体接口统一套用 ver120。
- `CameraClient.discover` 同时识别 `path` 和 `url`，只接收与输入地址同源的 URL。
- 当前客户端只实现 GET 和包裹 `value` 的 PUT；POST、DELETE、二进制下载和流式响应需另行接入。
- 官方发现机制还提供 UPnP/SSDP 及设备描述中的访问地址。本项目未实现这一流程，也不能声称已自动扫描相机。
- SDK 对多控制端并发操作不作保证。调试时以一个主控制端为准，避免手机 App、其他遥控软件同时下发操作。

## 3. 网络、鉴权与证书

### 3.1 当前客户端策略

`CameraClient.swift` 使用临时 URLSession：不使用蜂窝网络、不保存 Cookie、无持久响应缓存，单请求超时 12 秒、资源超时 20 秒。仅接受私有 IPv4、链路本地 IPv4 或 `.local` 主机，拒绝 URL 中的账号、密码、查询参数、fragment 和非 `/ccapi` 路径；不跟随 HTTP 重定向。

此限制是 App 的实现边界，不是完整 CCAPI 协议能力；例如本客户端没有实现 IPv6 输入。

相机启用账号验证时，客户端处理 HTTP Digest；代码也处理 HTTPS 下的 Basic challenge。不要把账号写到 URL 或日志。账号和密码只保留在当前进程内存中；没有写入 UserDefaults 或 Keychain。App 被系统结束后，有账号的连接需重新输入。

### 3.2 当前 R6 二代的 HTTPS 配对

实测先遇到相机证书尚未生效。设置北京时区、重启并重新连接后，证书时间校验恢复正常。以后出现证书时间错误，应先核对相机日期、时间和区域。

另一个实测问题是 Apple SSL 策略拒绝本机证书的服务器用途。用户已明确同意为这张指定证书启用专用兼容校验。当前实现：

1. 连接 IP 必须为当前配对地址 `192.168.31.234`，challenge 主机与端口还须匹配连接输入。
2. 服务器叶证书必须逐字节匹配 App 内 `CanonPairedCamera.cer`。
3. 以 `CanonCameraRoot.cer` 为唯一锚，使用 Basic X.509 策略验证证书链与有效期。
4. 兼容路径不使用 Apple SSL 用途策略，也不改变系统证书信任库。

这是一台设备的兼容实现，不是通用证书校验方案。证书重新生成、IP 变化、证书过期或配对文件缺失都会阻止自动连接，自动重连不会更新配对。代码返回取消 challenge 时，UI 还可能显示“已取消”，不能一律解释成用户主动取消。

后续做通用配对需要单独设计设备身份确认、证书更新确认、按设备保存配对及撤销流程。不要默认接受任何证书、自动学习未知证书，也不要为了连通性关闭系统 TLS 校验。

### 3.3 只读命令示例

下面的 `base` 和 `ca_file` 需替换为实际机身地址与可信取得的 CA 文件；不要把 App 专用证书兼容流程混同于 curl 的验证规则。curl 与 Apple 的证书策略存在差异，curl 成功不代表 iOS SSL 策略必然通过。

```bash
camera_api_base='https://192.168.31.234:443/ccapi'
camera_ca_file='/absolute/path/to/CanonCameraRoot.pem'
curl --noproxy '*' --cacert "$camera_ca_file" \
  --connect-timeout 3 --max-time 10 --fail-with-body \
  "$camera_api_base"
```

这里没有跳过证书校验参数。App 内的 `.cer` 为 DER；curl 示例使用 PEM，需要正常证书格式转换。不要在共享日志里打印设备序列号、MAC、认证头或密码。

## 4. 参数读取、能力和值类型

大部分拍摄设置 GET 返回 `value` 与 `ability`。`value` 类型由资源决定，不能全部按字符串处理。

| 形状 | 使用方法 |
| --- | --- |
| `ability: ["...", "..."]` | 从数组中精确选择允许值 |
| `ability: {"min":2500,"max":10000,"step":100}` | 检查数值上下限与步长 |
| `ability: {"ba":{...},"mg":{...}}` | 按字段分别校验嵌套范围 |
| 能力缺失或无法识别 | 不推测可写值；当前 `CameraSetting.supports` 只允许与当前值相同 |

以下是本机曾读取到的结构，范围仍应在每次操作时重新读取：

```json
{"value":5200,"ability":{"min":2500,"max":10000,"step":100}}
```

```json
{"value":"colortemp","ability":["auto","daylight","shade","cloudy","tungsten","whitefluorescent","flash","custom","colortemp","awbwhite"]}
```

普通设置 PUT 的请求体：

```json
{"value":"userdef1"}
```

```json
{"value":5500}
```

读回值是成功依据。HTTP 202 只表示接收，不表示后续操作已完成；拍照、录像、流传输等更不能仅凭 2xx 就宣布所有任务结束。

## 5. 当前配方 API

### 5.1 资源与数据

| 逻辑资源 | 本机端点 | 请求体示例 | 验证范围 |
| --- | --- | --- | --- |
| 照片风格 | `ver100/shooting/settings/picturestyle` | `{"value":"userdef1"}` | GET/PUT 真机实测 |
| 白平衡模式 | `ver100/shooting/settings/wb` | `{"value":"colortemp"}` | GET/PUT 真机实测 |
| 色温 | `ver100/shooting/settings/colortemperature` | `{"value":5500}` | GET/PUT 真机实测 |
| 曝光补偿 | `ver100/shooting/settings/exposure` | `{"value":"-0_1/3"}` | GET/PUT 真机实测 |
| 白平衡偏移 | `ver100/shooting/settings/wbshift` | `{"value":{"ba":-2,"mg":3}}` | GET 实测；PUT 仅按 SDK 结构整理，App 未接入 |

曝光补偿使用接口允许的原始字符串：`-0_1/3`、`+0.0`、`+0_1/3` 等，不要替换成 `-0.33` 或通用 `0`。`CameraSetting.exposureValue(thirds:)` 以 1/3 EV 为业务单位，解析后从 `ability` 数组找回精确原值。

白平衡偏移和 K 色温是两个独立参数。当前配方不会写入 `wbshift`，它沿用机身当前值；此前曾读取到 `ba=-2, mg=3`，不是各配方单独保存的参数。界面轴向和符号应与机身标示对照后再扩展。

### 5.2 三套默认配方

| 配方 | 风格值 | 机内文件标识 | 色温 | 曝光补偿 |
| --- | --- | --- | --- | --- |
| 富士 NC | `userdef1` | `Classic.Neg.V3` | 5500 K | −1/3 EV |
| 富士 CC | `userdef2` | `LikeCC_Jun2024` | 5600 K | 0 EV |
| 理光正片 | `userdef3` | `LikeGRPositive_Nov2024` | 5200 K | 0 EV |

文件标识来自之前 EOS Utility 的机身槽位核对和项目配置；CCAPI 的槽位编号不能单独证明 PF3 的完整颜色曲线与某个文件一致。App 不上传 PF3，不自动重写槽位内部参数。更换机内槽位内容后，需同步配方标签与文件标识。

效果对照配置：黑白=`monochrome` / 5200 K，冷蓝=`landscape` / 3000 K，暖黄=`portrait` / 8000 K，曝光均为 0 EV。这些是直观对照预设，不是富士/理光胶片模拟的准确还原。全部已接入代码；不能把接入等同于每个预设都经过本轮独立复测。

### 5.3 写入顺序与失败处理

```text
读取四个当前设置与能力
  → 确认目标风格、色温模式、K 值、曝光补偿可用
  → 风格 → 白平衡模式 → 色温 → 曝光补偿
  → 每项写前再读能力；值相同时不重复写
  → 每项实际写入后 GET 核对
  → 全部完成后再次读取四项并比较
```

这是连续多个 HTTP 请求，不是相机事务。中途断线可能留下部分已生效参数；超时不证明相机拒绝了请求。当前代码记录尝试写入的字段，失败后尽量读取实际状态，不自动回滚，也不在重连后自动重放配方。

不要无条件把 `ability` 的旧缓存用于下一次点击。相机菜单、拨盘、拍照/录像状态变化都可能改变可操作范围。

## 6. 新功能接入参考

以下为官方协议结构整理，相关路径已在本机目录中出现；本项目尚未接入并逐项执行这些操作。示例不是自动运行脚本，资源版本仍需以发现结果为准。

### 6.1 对焦与拍摄

| 请求 | 请求体 | 注意事项 |
| --- | --- | --- |
| `POST ver100/shooting/control/af` | `{"action":"start"}` 或 `{"action":"stop"}` | 请求成功不等于合焦；需结合取景附加信息判断 |
| `POST ver100/shooting/control/drivefocus` | `{"value":"near1"}` | SDK 枚举 near1/2/3、far1/2/3；镜头状态和 AF 设置限制仍需实测 |
| `POST ver100/shooting/control/shutterbutton` | `{"af":true}` | 会真实拍照并写卡；不要自动重试可能已执行的拍摄请求 |
| `POST ver100/shooting/control/shutterbutton/manual` | `{"action":"half_press","af":true}` | 另有 full_press/release；需设计取消/退出时释放流程 |
| `POST ver100/shooting/control/recbutton` | `{"action":"start"}` 或 `{"action":"stop"}` | 开录/停录要结合机身模式和状态确认 |

`ignoreshootingmodedialmode` 可改变对拨盘的控制方式，SDK 说明启用后会影响机身直接操作。不要在普通配方切换中隐式打开该功能。

### 6.2 实时取景

启动输出的请求形状：

```http
POST /ccapi/ver100/shooting/liveview
Content-Type: application/json

{"liveviewsize":"small","cameradisplay":"keep"}
```

- SDK 列出 `liveviewsize` 的 off/small/medium，`cameradisplay` 的 on/off/keep；组合是否允许取决于机型和模式，先从保留机身显示的组合开始验证。
- `GET .../liveview/flip` 返回 JPEG，启动后第一帧可能尚不可用。
- `GET .../liveview/multipart` 返回分段 JPEG 流；不要交给 JSON 解码器。
- `scroll`、`scrolldetail`、`flipdetail` 与 RTP 等是其他传输/附加信息方式，具体格式查官方手册 4.11、5.1、5.2。
- 相机菜单等状态可能阻断正常画面，multipart 甚至可能返回小尺寸黑帧，不能直接断言相机断线。
- 点击对焦和点选白平衡坐标需要结合实际图像/附加信息、画面比例与方向换算，不能把手机屏幕像素直接作为机身坐标。
- 停止流、停止输出和关闭客户端连接是不同动作；资源清理要按所选流端点的定义实现。

当前 `CameraClient.request` 只支持 JSON 且限制响应小于 2 MB，超时也针对短请求设置。新增实时取景必须新增流式/二进制路径和取消处理，不要直接复用该方法接长连接。

### 6.3 文件与事件

- 从相机返回的 `ver120/contents` 及后续目录链接逐级发现内容，检查每一个返回 URL 的来源；不要硬编码卡号、目录和文件名。
- 浏览列表、缩略图和原文件下载是不同请求；原文件需要流式写入、磁盘空间检查、完整性记录及取消/续传策略。
- 文件下载成功后再标记完成；不要默认下载完成就删除相机文件。
- 修改或删除内容应按 4.7 中具体资源定义实现，顶层 GET/PUT/DELETE 标记不是所有动态子 URL 的参数说明。
- 本机事件资源：`ver110/event/polling`、`ver100/event/monitoring`。
- polling 返回变化字段，不应把未出现的字段当成被清空；monitoring 是有专用帧格式的二进制流，不能当成任意 JSON 行文本。
- 长轮询/监控需要独立超时和取消策略；新照片事件可用于触发 UI 刷新或用户已启用的自动下载，但当前 App 尚未实现。

### 6.4 自动化与高影响操作

延时拍摄、批量风格对比、拍完下载等是 App 编排多个接口产生的流程，本机顶层目录中没有对应的“一键延时”或“一键导入任意 PF3”资源。对焦包围、曝光包围则有专门设置接口；设置成功仍需要实际拍摄与结果核验。

卡格式化、文件删除、重置风格、网络设置变更需要明确展示目标和影响。不要把所有 DELETE 都解释成删除照片：事件/流资源中的 DELETE 常用于停止传输，风格资源的 DELETE 涉及重置语义。传感器清洁及网络切换也不应混入普通读取、重连或配方应用。

## 7. 生命周期和自动重连

`R6StyleRemoteApp` 监听 `scenePhase`：

- 首次进入 active，或从后台返回 active：调用 `resumeConnection()`。
- background：取消当前操作与待重试任务，关闭旧会话；保留进程内连接参数。
- 回到前台会创建新客户端、重新发现接口并读回当前参数，不直接沿用旧快照。

网络类失败被 `CameraError.connectionLost` 分类后，在前台按 2、4、8、15、30 秒延迟重试，之后间隔保持 30 秒。认证、证书、接口缺失及机型不符等错误不走这一网络失败重试循环。

当前没有后台常驻连接、网络发现、网络变化监听或空闲健康探测。已连接界面空闲时断网，通常要等下一次读取/操作失败才触发恢复；不能把“自动重连”描述成持续监听任何 Wi-Fi 变化。

手动“断开/中断”会关闭自动重连开关；再次主动连接后才重新打开。后台退出不等于手动断开。

| UserDefaults Key | 内容 |
| --- | --- |
| `camera.lastAddress` | 连接页上次输入地址；也用作老版本迁移的回退地址 |
| `camera.lastSuccessfulAddress` | 上次成功连接地址 |
| `camera.autoReconnectEnabled` | 用户主动连接/断开决定的开关 |
| `camera.requiresAccount` | 是否需要账号，仅布尔值 |
| `camera.recipes.v1` | 三个槽位的本机配方参数 |

没有存储用户名或密码。带账号连接可在当前进程的后台/前台切换中复用内存凭据，进程重启后需重新输入。`sessionID` 和任务取消用于阻止旧会话回调覆盖当前 UI；不能据此声称已撤销相机端收到的请求。

真机已观察到一次完整流程：已连接 → 返回主屏幕 → 点击 App 返回 → 正在自动重连 → 已连接并重新读回黑白 / 5200 K / 0 EV。该结果不代表长时间锁屏、系统杀进程、地址变更或认证相机都已测试通过。

## 8. 错误处理

| 响应/现象 | 开发处理 |
| --- | --- |
| 200 | 读取成功或操作响应；写入继续读回确认 |
| 202 | 已接收，仍需跟踪执行结果 |
| 206 | 部分内容；文件下载需按范围处理 |
| 400 | 检查资源专属请求体、枚举、数据类型、范围和步长 |
| 401 | 检查相机账号与 Digest challenge；停止盲目认证重试 |
| 403 | 可能是访问/CORS 限制，不能只判定为密码错误 |
| 404 | 检查根地址、资源目录、版本、文件是否存在 |
| 405 | 不支持当前 HTTP 方法 |
| 409 | 资源锁定、卡不可用/受保护或状态冲突等，需结合 message |
| 416 | 下载范围无效 |
| 500 | 保留资源与模式信息，按该接口单独排查；本机 basepicturestyle 曾出现 |
| 503 | 机身忙、模式不支持、取景未启动或重复启动等，按 message 判断 |
| 超时/连接丢失 | 重连后读取当前值；不要重放可能已被执行的写入/拍摄 |
| 证书/“已取消” | 先检查配对证书、IP、有效期及 App 取消路径；不要绕过校验 |

现有客户端将 401/403 合并为账号提示，将 409/423/503 合并为忙碌/模式提示；423 是客户端处理项，不是此次声称已从机身观察到的状态。后续改善错误展示时应保留状态码和相机 `message`，但不记录凭据或完整个人文件数据。

## 9. 代码入口

| 文件 | 职责 |
| --- | --- |
| [CameraClient.swift](../../R6StyleRemote/CameraClient.swift) | URL 限制、专用证书校验、HTTP、接口发现、机型检查、写入和读回 |
| [CameraStore.swift](../../R6StyleRemote/CameraStore.swift) | 前台状态、配方、操作任务、错误恢复、自动重连、过期回调隔离 |
| [Recipe.swift](../../R6StyleRemote/Recipe.swift) | 配方、对照预设、JSON 值模型、ability 校验、曝光解析 |
| [ConnectionView.swift](../../R6StyleRemote/ConnectionView.swift) | 地址与进程内账号输入 |
| [ContentView.swift](../../R6StyleRemote/ContentView.swift) | 参数展示、配方/对照操作 |
| [R6StyleRemoteApp.swift](../../R6StyleRemote/R6StyleRemoteApp.swift) | scenePhase 与前后台连接生命周期 |
| [Info.plist](../../R6StyleRemote/Info.plist) | 显示名称、本地网络用途及局域网 ATS 配置 |

## 10. 资料与维护

- [佳能 Camera API Package 概览](https://asia.canon/en/campaign/developerresources/camera/cap)：远程拍摄、取景、传输、相机参数等官方能力说明；其中广义 CAP 的功能不应全部当成每款 CCAPI 相机都支持。
- [佳能开发资源入口](https://asia.canon/en/campaign/developerresources/sdk)。
- [R6 二代 1.7.0 固件说明](https://hk.canon/en/support/0401144802)。
- 本机授权包：`~/Downloads/Canon-CCAPI-SDK/CCAPI-1.4.0g/Document/CameraControlAPI_Reference_v140_EN.pdf`，参考 3（HTTP）、4.7（文件）、4.8（控制）、4.9（参数）、4.11（取景）、4.13（事件）、5（数据格式）、6.3.17（R6 二代）。
- 同目录 `CameraControlAPI_OperationGuide_EN.pdf` 仅作通用接入参考，机身菜单以实际固件为准。

更新固件、机型或协议包后，重新采集目录并记录版本；不要覆盖旧实测结论。文档中的“实测”来自会话记录与设备响应；本次整理没有执行新增拍摄、录像、删除、格式化、取景或机身设置写入，也没有修改 App 业务代码。
