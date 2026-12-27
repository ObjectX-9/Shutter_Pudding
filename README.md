<p align="center">
  <img src="Brand/shutter-pudding-logo.png" width="112" alt="快门布丁标志">
</p>

<h1 align="center">快门布丁 · Shutter Pudding</h1>

<p align="center">在 iPhone 或 iPad 上遥控佳能相机、应用机内配方、预览色彩并导入原片。</p>

快门布丁是一款用 SwiftUI 开发的摄影工具，当前以 **Canon EOS R6 Mark II（固件 1.7.0）** 为适配基准。手机和相机在同一局域网内就能使用 CCAPI 遥控和机内配方，无需部署社区服务。

## 界面预览

| 实时取景与构图 | 机内配方 | LUT 库 | 手机暗房 |
| :---: | :---: | :---: | :---: |
| [![拍摄页在实时画面上叠加人物姿势和构图引导线](docs/screenshots/camera.png)](docs/screenshots/camera.png) | [![配方页对比日系清透和复古胶片的预览、色温与曝光补偿](docs/screenshots/recipes.png)](docs/screenshots/recipes.png) | [![LUT 库用同一张示例照片展示不同滤镜的色彩效果](docs/screenshots/lut-library.png)](docs/screenshots/lut-library.png) | [![手机暗房预览调色效果，支持切换 LUT 和对比原图](docs/screenshots/darkroom.png)](docs/screenshots/darkroom.png) |

以上为 iPhone 17 Pro Max 实机截图，点击图片可查看大图。

## 第一次使用

以下以 CCAPI 连接为例。已有 App 的用户可以直接从这里开始。开发者可先看[从源码运行](#从源码运行)。

1. **准备相机**。切到拍照模式，在通信菜单的「高级连接」中打开 Camera Control API，记下机身显示的完整地址和端口。
2. **连接手机**。让手机加入相机的 Wi-Fi，或让两者连接同一路由器。打开「今日 → 连接我的相机」，允许本地网络访问。
3. **读取设置**。填写机身显示的地址，点「连接并读取相机」。如果启用了认证，请填写相机的 CCAPI 账号和密码。出现配对提示时，核对机身身份和证书指纹后再确认。
4. **应用配方**。打开「配方 → 我的配方」，选择「日系清透」「复古胶片」或「冷调电影」。进入详情查看当前值和目标值，点「应用到相机」。
5. **逐项检测**。绿色的「读回一致」表示机身返回值与目标相符。对需要手动设置的项目，按清单中的菜单路径操作，再点按确认。绿色的「本人已确认」表示由你核对。

连接页还提供「佳能原生 Wi-Fi」和「USB-C 直连」。原生 Wi-Fi 使用机身的「连接至 EOS Utility」配对流程。不同连接方式可用的功能有所不同。

## 机内配方和 LUT 有什么区别？

| 想达到的效果 | 使用入口 | 作用范围 |
| --- | --- | --- |
| 让相机按指定风格拍摄 | 配方 → 我的配方 | 将机身允许写入的照片风格、白平衡、曝光补偿等参数应用到相机 |
| 拍摄前看看调色效果 | 拍摄 → 监看 LUT | 改变手机上的实时预览，保留相机原有设置 |
| 给已拍好的照片调色 | 配方 → 手机暗房 | 导入照片和 LUT，调整后导出处理副本 |
| 把照片带回手机 | 相册 → 相机素材 | 浏览相机中的照片和视频，选择需要导入的原文件 |

## 为什么有些参数不能自动设置？

App 会根据机身返回的可选值检查配方。实际可设置的项目取决于机型、固件、拍摄模式和镜头。遇到橙色提示时，先看对应参数下方的原因。

| 遇到的情况 | 处理方法 |
| --- | --- |
| 曝光补偿只能选 0 EV | 如果正在使用 M 档并固定了 ISO，改用自动 ISO，或切到 Av / P 档，再同步并应用配方。 |
| 锐度能调，清晰度却要手动设置 | 两者是独立参数。当前适配的 R6 二代 CCAPI 没有开放清晰度读写，请在机身「拍摄 4 → 清晰度」中调整。 |
| 配方要求核对用户定义槽位 | 用 EOS Utility 将所需 PF3 文件导入指定槽位。App 能选择槽位，无法核实槽位里的文件内容。 |
| 参数显示「未读取」 | 等待相机空闲，在「今日」点「同步当前设置」，再回到配方重新检测。 |

## 从源码运行

使用安装了 Xcode 的 Mac。工程的最低部署版本为 iOS / iPadOS 17.0。连接相机时建议使用真机。

```sh
git clone https://github.com/ObjectX-9/Shutter_Pudding.git
cd Shutter_Pudding
open R6StyleRemote.xcodeproj
```

1. 等待 Xcode 通过 Swift Package Manager 解析 Inject 和 InjectionNext 依赖。
2. 选择 `R6StyleRemote` 目标，在 **Signing & Capabilities** 中选择自己的开发团队，按需更换 Bundle Identifier。
3. 选择已连接的 iPhone 或 iPad，按 `⌘R` 运行。

### 可选的社区服务

作品分享、配方社区和拍摄教学使用 [FastAPI 服务](server/)。在仓库根目录执行以下命令可启动本地实例。

```sh
docker build -t shutter-pudding-server ./server
docker run --rm -p 127.0.0.1:8000:8000 -v shutter-pudding-data:/data shutter-pudding-server
```

SQLite 数据库和上传文件保存在 `shutter-pudding-data` 卷中。以上命令只监听本机。要从手机访问，请为服务配置手机可访问的 HTTPS 域名，并在 App 的社区设置中填写该地址。

## 开发资料

- [iOS 客户端](R6StyleRemote/) · [配方界面与内置配方](R6StyleRemote/RecipeLibrary.swift) · [兼容性检查与写入计划](R6StyleRemote/RecipeCompatibility.swift)
- [CCAPI 开发指南](docs/ccapi/development-guide.md) · [R6 二代接口目录](docs/ccapi/r6ii-endpoints.md) · [机身能力快照](docs/ccapi/r6ii-capabilities.json)
- [胶片 LUT 来源说明](R6StyleRemote/FilmLUTs/NOTICE.txt) · [理光与富士风格 LUT 授权清单](R6StyleRemote/RicohFujiLUTs/source-manifest.json) · [Slay LUT 许可](R6StyleRemote/SlayLUTs/LICENSE)

内置 LUT 的授权条款因素材而异，部分仅限非商业用途。使用或再分发前，请查看对应的许可和署名要求。
