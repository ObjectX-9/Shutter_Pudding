# R6 二代 CCAPI 接口目录

采集时间：`2026-12-27T00:16:20+08:00`。型号：`Canon EOS R6m2`；固件：`1.7.0`。

本次从 `GET /ccapi` 取得 **112 个不同接口路径**：ver100 83 个、ver110 28 个、ver120 1 个。完整方法布尔标记保留在 [JSON 快照](r6ii-capabilities.json)。

以下路径均省略机身地址及 `/ccapi/` 前缀。能力目录是采集时的快照，不是长期保证；执行前重新发现资源，并读取当前 `ability`。动态文件子路径需跟随相机返回的链接，不能只靠本表拼接。

“仅目录开放”表示相机列出了该路径和方法，不表示我们已请求它、成功写入它，或已在 App 提供界面。验证列按接口说明；不能把一个路径的 GET 实测扩展为其 PUT/DELETE 已实测。

DELETE 的含义依资源而异：可能重置参数、停止流或删除内容；不要统一实现成“删除照片”。所有 POST/PUT/DELETE 的请求体需查资源专属定义，不能统一套 `{"value":...}`。

## 分组统计

| 分组 | 路径数 |
| --- | ---: |
| 设备信息与状态 | 9 |
| 机身、网络与元数据 | 21 |
| 拍摄与对焦控制 | 10 |
| 拍摄参数 | 36 |
| 照片风格与槽位 | 15 |
| 实时取景 | 11 |
| 参数增量 | 5 |
| 事件 | 2 |
| 内容管理 | 3 |

## 设备信息与状态

| 路径 | 方法 | 功能 | 验证范围 | 操作注意 |
| --- | --- | --- | --- | --- |
| `ver100/deviceinformation` | GET | 设备型号、固件及身份信息 | GET 已实测；其余未测 | — |
| `ver100/devicestatus/battery` | GET | 电池状态 | 仅目录开放 | — |
| `ver100/devicestatus/lens` | GET | 镜头状态 | 仅目录开放 | — |
| `ver100/devicestatus/temperature` | GET | 机内温度 | 仅目录开放 | — |
| `ver100/shooting/information/recordable` | GET | 可记录张数/时间等记录信息 | 仅目录开放 | — |
| `ver110/devicestatus/storage` | GET | 存储介质状态 | 仅目录开放 | — |
| `ver110/devicestatus/currentstorage` | GET | 当前存储位置 | 仅目录开放 | — |
| `ver110/devicestatus/currentdirectory` | GET | 当前目录 | 仅目录开放 | — |
| `ver110/devicestatus/batterylist` | GET | 电池列表 | 仅目录开放 | — |

## 机身、网络与元数据

| 路径 | 方法 | 功能 | 验证范围 | 操作注意 |
| --- | --- | --- | --- | --- |
| `ver100/functions/ssl/servercert/commonname` | GET / PUT / DELETE | HTTPS 服务器证书通用名配置 | 仅目录开放 | 可能改变证书配对；当前 App 不自动更新 |
| `ver100/functions/ssl/cacert` | GET | 获取相机 HTTPS 根证书 | GET 已取回证书 | — |
| `ver100/functions/cors/corssetting` | GET / PUT | CORS 开关/设置 | 仅目录开放 | 改变访问控制；非普通重连操作 |
| `ver100/functions/cors/origin` | GET / PUT / DELETE | 允许的跨域来源 | 仅目录开放 | 改变访问控制；非普通重连操作 |
| `ver100/functions/registeredname/copyright` | GET / PUT / DELETE | 版权信息 | 仅目录开放 | — |
| `ver100/functions/registeredname/author` | GET / PUT / DELETE | 作者信息 | 仅目录开放 | — |
| `ver100/functions/registeredname/ownername` | GET / PUT / DELETE | 所有者名称 | 仅目录开放 | — |
| `ver100/functions/registeredname/nickname` | GET / PUT / DELETE | 机身昵称 | 仅目录开放 | — |
| `ver100/functions/datetime` | GET / PUT | 日期、时间与区域相关设置 | 仅目录开放 | — |
| `ver100/functions/cardformat` | POST | 格式化存储卡 | 仅目录开放 | 清空存储卡；明确确认目标卡后方可操作 |
| `ver100/functions/sensorcleaning` | POST | 传感器清洁 | 仅目录开放 | 触发机身操作，勿混入常规连接 |
| `ver100/functions/beep` | GET / PUT | 提示音 | 仅目录开放 | — |
| `ver100/functions/displayoff` | GET / PUT | 显示关闭相关设置 | 仅目录开放 | — |
| `ver100/functions/autopoweroff` | GET / PUT | 自动关机设置 | 仅目录开放 | — |
| `ver100/functions/screendimmer` | GET / PUT | 屏幕调暗设置 | 仅目录开放 | — |
| `ver100/functions/viewfinderoff` | GET / PUT | 取景器关闭设置 | 仅目录开放 | — |
| `ver100/functions/wificonnection` | POST | 执行 Wi-Fi 连接状态相关控制 | 仅目录开放 | 可能断开当前连接 |
| `ver110/functions/wifisetting` | GET | 读取 Wi-Fi 连接配置列表 | 仅目录开放 | — |
| `ver110/functions/wifisetting/set1` | GET / PUT / DELETE | Wi-Fi 连接配置 1 | 仅目录开放 | 可能断开当前连接 |
| `ver110/functions/wifisetting/set2` | GET / PUT / DELETE | Wi-Fi 连接配置 2 | 仅目录开放 | 可能断开当前连接 |
| `ver110/functions/wifisetting/set3` | GET / PUT / DELETE | Wi-Fi 连接配置 3 | 仅目录开放 | 可能断开当前连接 |

## 拍摄与对焦控制

| 路径 | 方法 | 功能 | 验证范围 | 操作注意 |
| --- | --- | --- | --- | --- |
| `ver100/shooting/control/shutterbutton` | POST | 触发照片拍摄 | 仅目录开放 | 实际拍摄/录像，不自动重试 |
| `ver100/shooting/control/shutterbutton/manual` | POST | 快门半按、全按、释放 | 仅目录开放 | 实际拍摄/录像，不自动重试 |
| `ver100/shooting/control/ignoreshootingmodedialmode` | GET / POST | 忽略机身拍摄模式拨盘的远程控制状态 | 仅目录开放 | 影响机身直接操作，需专门设计退出恢复 |
| `ver100/shooting/control/moviemode` | GET / POST | 照片/视频模式控制状态 | 仅目录开放 | — |
| `ver100/shooting/control/recbutton` | POST | 视频开始/停止录制 | 仅目录开放 | 实际拍摄/录像，不自动重试 |
| `ver100/shooting/control/drivefocus` | POST | 镜头近/远对焦驱动 | 仅目录开放 | — |
| `ver100/shooting/control/af` | POST | 启动/停止自动对焦 | 仅目录开放 | — |
| `ver110/shooting/control/flickerdetection` | POST | 频闪检测 | 仅目录开放 | — |
| `ver110/shooting/control/hfflickerdetection` | POST | 高频闪烁检测 | 仅目录开放 | — |
| `ver110/shooting/control/hfflickertv` | POST | 高频闪烁相关快门控制 | 仅目录开放 | — |

## 拍摄参数

| 路径 | 方法 | 功能 | 验证范围 | 操作注意 |
| --- | --- | --- | --- | --- |
| `ver100/shooting/settings/shootingmodedial` | GET / PUT | 拍摄模式拨盘相关模式 | GET 已实测；其余未测 | — |
| `ver100/shooting/settings/av` | GET / PUT | 光圈 | 仅目录开放 | — |
| `ver100/shooting/settings/tv` | GET / PUT | 快门速度 | 仅目录开放 | — |
| `ver100/shooting/settings/iso` | GET / PUT | ISO | 仅目录开放 | — |
| `ver100/shooting/settings/exposure` | GET / PUT | 曝光补偿 | GET / PUT 已实测 | — |
| `ver100/shooting/settings/wb` | GET / PUT | 白平衡模式 | GET / PUT 已实测 | — |
| `ver100/shooting/settings/colortemperature` | GET / PUT | K 色温 | GET / PUT 已实测 | — |
| `ver100/shooting/settings/afoperation` | GET / PUT | AF 工作方式 | 仅目录开放 | — |
| `ver100/shooting/settings/afmethod` | GET / PUT | AF 方法/区域方式 | 仅目录开放 | — |
| `ver100/shooting/settings/stillimageaspectratio` | GET / PUT | 照片比例 | 仅目录开放 | — |
| `ver100/shooting/settings/flash` | GET / PUT | 闪光相关设置 | 仅目录开放 | — |
| `ver100/shooting/settings/metering` | GET / PUT | 测光模式 | 仅目录开放 | — |
| `ver100/shooting/settings/drive` | GET / PUT | 驱动/连拍模式 | 仅目录开放 | — |
| `ver100/shooting/settings/aeb` | GET / PUT | 曝光包围 | 仅目录开放 | — |
| `ver100/shooting/settings/wbshift` | GET / PUT | 白平衡偏移 | GET 已实测；其余未测 | — |
| `ver100/shooting/settings/wbbracket` | GET / PUT | 白平衡包围 | 仅目录开放 | — |
| `ver100/shooting/settings/colorspace` | GET / PUT | 色彩空间 | 仅目录开放 | — |
| `ver100/shooting/settings/focusbracketing` | GET / PUT | 对焦包围开关 | 仅目录开放 | — |
| `ver100/shooting/settings/focusbracketing/numberofshots` | GET / PUT | 对焦包围拍摄张数 | 仅目录开放 | — |
| `ver100/shooting/settings/focusbracketing/focusincrement` | GET / PUT | 对焦包围焦点步长 | 仅目录开放 | — |
| `ver100/shooting/settings/focusbracketing/exposuresmoothing` | GET / PUT | 对焦包围曝光平滑 | 仅目录开放 | — |
| `ver100/shooting/settings/moviequality` | GET / PUT | 录像画质 | 仅目录开放 | — |
| `ver100/shooting/settings/soundrecording` | GET / PUT | 录音模式 | 仅目录开放 | — |
| `ver100/shooting/settings/soundrecording/level` | GET / PUT | 录音电平 | 仅目录开放 | — |
| `ver100/shooting/settings/soundrecording/windfilter` | GET / PUT | 风声抑制 | 仅目录开放 | — |
| `ver100/shooting/settings/soundrecording/attenuator` | GET / PUT | 录音衰减器 | 仅目录开放 | — |
| `ver100/shooting/settings/ismode` | GET / PUT | 防抖模式 | 仅目录开放 | — |
| `ver110/shooting/settings/stillimagequality` | GET / PUT | 照片画质/格式设置 | 仅目录开放 | — |
| `ver110/shooting/settings/hdr` | GET / PUT | HDR 设置 | 仅目录开放 | — |
| `ver110/shooting/settings/shuttermode` | GET / PUT | 快门方式 | 仅目录开放 | — |
| `ver110/shooting/settings/trackingsetting` | GET / PUT | 主体追踪设置 | 仅目录开放 | — |
| `ver110/shooting/settings/highframerate` | GET / PUT | 高帧率录像设置 | 仅目录开放 | — |
| `ver110/shooting/settings/antiflickershoot` | GET / PUT | 防频闪拍摄 | 仅目录开放 | — |
| `ver110/shooting/settings/hfantiflickershoot` | GET / PUT | 高频防频闪拍摄 | 仅目录开放 | — |
| `ver110/shooting/settings/hfflickertv` | GET / PUT | 高频防频闪快门设置 | 仅目录开放 | — |
| `ver110/shooting/settings/moviecropping` | GET / PUT | 视频裁切 | 仅目录开放 | — |

## 照片风格与槽位

| 路径 | 方法 | 功能 | 验证范围 | 操作注意 |
| --- | --- | --- | --- | --- |
| `ver100/shooting/settings/picturestyle` | GET / PUT | 照片风格选择 | GET / PUT 已实测 | — |
| `ver100/shooting/settings/picturestyle/auto` | GET / PUT / DELETE | 自动的风格参数 | 仅目录开放 | DELETE 涉及参数重置，先核对定义 |
| `ver100/shooting/settings/picturestyle/standard` | GET / PUT / DELETE | 标准的风格参数 | 仅目录开放 | DELETE 涉及参数重置，先核对定义 |
| `ver100/shooting/settings/picturestyle/portrait` | GET / PUT / DELETE | 人像的风格参数 | 仅目录开放 | DELETE 涉及参数重置，先核对定义 |
| `ver100/shooting/settings/picturestyle/landscape` | GET / PUT / DELETE | 风光的风格参数 | 仅目录开放 | DELETE 涉及参数重置，先核对定义 |
| `ver100/shooting/settings/picturestyle/finedetail` | GET / PUT / DELETE | 精致细节的风格参数 | 仅目录开放 | DELETE 涉及参数重置，先核对定义 |
| `ver100/shooting/settings/picturestyle/neutral` | GET / PUT / DELETE | 中性的风格参数 | 仅目录开放 | DELETE 涉及参数重置，先核对定义 |
| `ver100/shooting/settings/picturestyle/faithful` | GET / PUT / DELETE | 可靠设置的风格参数 | 仅目录开放 | DELETE 涉及参数重置，先核对定义 |
| `ver100/shooting/settings/picturestyle/monochrome` | GET / PUT / DELETE | 单色的风格参数 | 仅目录开放 | DELETE 涉及参数重置，先核对定义 |
| `ver100/shooting/settings/picturestyle/userdef1` | GET / PUT / DELETE | 用户定义 1的风格参数 | GET 已实测；其余未测 | DELETE 涉及参数重置，先核对定义 |
| `ver100/shooting/settings/picturestyle/userdef2` | GET / PUT / DELETE | 用户定义 2的风格参数 | GET 已实测；其余未测 | DELETE 涉及参数重置，先核对定义 |
| `ver100/shooting/settings/picturestyle/userdef3` | GET / PUT / DELETE | 用户定义 3的风格参数 | GET 已实测；其余未测 | DELETE 涉及参数重置，先核对定义 |
| `ver100/shooting/settings/picturestyle/userdef1/basepicturestyle` | GET / PUT | 用户定义 1的基础风格 | GET 曾返回 500；待核验 | — |
| `ver100/shooting/settings/picturestyle/userdef2/basepicturestyle` | GET / PUT | 用户定义 2的基础风格 | GET 曾返回 500；待核验 | — |
| `ver100/shooting/settings/picturestyle/userdef3/basepicturestyle` | GET / PUT | 用户定义 3的基础风格 | GET 曾返回 500；待核验 | — |

## 实时取景

| 路径 | 方法 | 功能 | 验证范围 | 操作注意 |
| --- | --- | --- | --- | --- |
| `ver100/shooting/liveview` | POST | 实时取景输出设置 | 仅目录开放 | — |
| `ver100/shooting/liveview/flip` | GET | 获取单帧 JPEG | 仅目录开放 | — |
| `ver100/shooting/liveview/flipdetail` | GET | 获取单帧取景与附加信息 | 仅目录开放 | — |
| `ver100/shooting/liveview/scroll` | GET / DELETE | 连续取景传输 | 仅目录开放 | DELETE 在此类资源用于停止传输，非删除照片 |
| `ver100/shooting/liveview/scrolldetail` | GET / DELETE | 连续取景与附加信息传输 | 仅目录开放 | DELETE 在此类资源用于停止传输，非删除照片 |
| `ver100/shooting/liveview/multipart` | GET / DELETE | multipart JPEG 流 | 仅目录开放 | DELETE 在此类资源用于停止传输，非删除照片 |
| `ver100/shooting/liveview/rtp` | GET / POST | RTP 取景传输控制 | 仅目录开放 | — |
| `ver100/shooting/liveview/rtpsessiondesc` | GET | 获取 RTP 会话描述 | 仅目录开放 | — |
| `ver100/shooting/liveview/angleinformation` | POST | 电子水平仪信息相关控制 | 仅目录开放 | — |
| `ver100/shooting/liveview/afframeposition` | PUT | 指定对焦框位置 | 仅目录开放 | — |
| `ver110/shooting/liveview/clickwb` | POST | 取景点选白平衡 | 仅目录开放 | — |

## 参数增量

| 路径 | 方法 | 功能 | 验证范围 | 操作注意 |
| --- | --- | --- | --- | --- |
| `ver110/customfunction/exposureincrements/av` | GET | 读取光圈增量 | 仅目录开放 | — |
| `ver110/customfunction/exposureincrements/tv` | GET | 读取快门增量 | 仅目录开放 | — |
| `ver110/customfunction/exposureincrements/exposure` | GET | 读取曝光补偿增量 | 仅目录开放 | — |
| `ver110/customfunction/exposureincrements/flashexposure` | GET | 读取闪光曝光补偿增量 | 仅目录开放 | — |
| `ver110/customfunction/isoincrements` | GET | 读取 ISO 增量 | 仅目录开放 | — |

## 事件

| 路径 | 方法 | 功能 | 验证范围 | 操作注意 |
| --- | --- | --- | --- | --- |
| `ver100/event/monitoring` | GET / DELETE | 二进制事件监控流 | 仅目录开放 | 独立长连接/取消流程；DELETE 用于停止 |
| `ver110/event/polling` | GET / DELETE | 事件轮询/长轮询 | 仅目录开放 | 独立长连接/取消流程；DELETE 用于停止 |

## 内容管理

| 路径 | 方法 | 功能 | 验证范围 | 操作注意 |
| --- | --- | --- | --- | --- |
| `ver100/shooting/settings` | GET | 读取拍摄参数集合 | 仅目录开放 | — |
| `ver110/shooting/settings` | GET | 读取拍摄参数集合 | 仅目录开放 | — |
| `ver120/contents` | GET / PUT / DELETE | 存储/目录/内容入口及内容操作能力 | 仅目录开放 | PUT/DELETE 需查具体子资源；删除需明确确认 |

## 目录之外的判断

- 本目录没有列出专用的 PF3 文件上传路径；现有 App 只切换已经导入的风格槽位。不能据此推广为“所有型号所有版本均不支持上传”。
- 本目录没有列出独立的延时任务、滤镜对比连拍或拍完自动下载接口；这些可由 App 编排，但需要额外开发和实测。
- 未列出的功能不要通过猜测路径调用。机型、固件升级后重新采集并比较能力。
- 参数请求体、调用顺序及代码入口见 [开发指南](development-guide.md)。
