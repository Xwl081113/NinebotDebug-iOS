# NinebotDebug-iOS

Ninebot（九号）仪表控制器的 iOS 蓝牙调试客户端。由 Android 版
[EVWD1337/NinebotDebug](https://github.com/EVWD1337/NinebotDebug) 移植，
保留 Encryption2 认证、DIS/TFT IAP 写入、固件回滚和两次写入确认。

> ⚠️ 高风险工具：刷写固件可能变砖、损坏仪表，改装限速装置在中国大陆违反强制性
> 国家标准且显著提高事故风险。仅限自有车辆、封闭场地、自担风险使用。

## 功能

- 扫描 Ninebot BLE 广播（无服务过滤），按 SN 前四位匹配车型
  （`Sources/Model/VehicleModelCatalog.swift` 的手动维护区）。
- Encryption2 身份读取、Keychain 保存的配对密钥登录、临时配对（车辆按键确认）。
- 内置 DIS/TFT 固件清单 + SHA-256 白名单，写入前校验文件指纹。
- 支持自定义固件导入（系统文件选择器，不限制大小），标注为“自定义”。
- DIS 与 TFT 两套 IAP 写入：`trans_mode=1` / `trans_mode=5`，含断点续传、
  重传（status=5，最多 3 次）、CRC 与 RESET。
- 所有写入需要两次独立确认，第二次展示车型、方案、文件名、大小与 SHA-256。
- 写入进度、包计数、按实际包速率动态修正的剩余时间估算，运行日志可复制。
- Ninebot TEA 容器离线解密校验（`Sources/Protocol/NinebotTEA.swift`），
  仅用于确认 `.bin` 容器完整，不参与写入数据。

## 构建

工程由 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 描述：

```bash
brew install xcodegen
xcodegen generate
open NinebotDebug.xcodeproj
```

命令行构建（未签名）：

```bash
xcodebuild -project NinebotDebug.xcodeproj -scheme NinebotDebug \
  -configuration Release -sdk iphoneos \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
```

真机安装需要自行配置 `DEVELOPMENT_TEAM` 与描述文件（蓝牙权限必须声明
`NSBluetoothAlwaysUsageDescription`）。

`.github/workflows/ios.yml` 在 macOS runner 上生成工程、构建并打包未签名 IPA，
产物以 `NinebotDebug-unsigned-ipa` 上传。

## 发布到 GitHub

```bash
./publish.sh <github-token>            # 仓库名默认 NinebotDebug-iOS
./publish.sh <github-token> my-repo my-account
```

脚本会校验 token、按需创建仓库、初始化 git 并以 main 推送；推送结束后会把
remote 换回不带 token 的地址，避免凭据留在 `.git/config`。

## 使用流程

1. 打开车辆电源，App 内“扫描车辆”，选择广播名即车辆 SN 的那一条。
2. 连接后自动读取身份；本机 Keychain 有密钥则自动登录，否则走“临时配对”
   （需在车辆按键上确认）。
3. 选择固件方案（按 SN 前四位自动建议，也可手动切换）。
4. 选内置固件或导入自定义 `.bin`，点“写入 DIS/TFT”。
5. 两次确认后开始 IAP；进度到 100% 时若蓝牙断开属正常现象，等待仪表重启。

## 目录

```text
Sources/
  NinebotDebugApp.swift          入口
  AppModel.swift                 状态机、写入流程、两次确认、日志
  Protocol/
    Bytes.swift                  hex / 小端 / IAP 校验和 / SHA-256 / MD5 / AES-ECB
    NinebotTEA.swift             固件容器 TEA 变体（离线解密校验）
    NinebotEncryption2.swift     首帧掩码 + 流加密 + 4 字节 MAC
  BLE/
    VehicleBLEClient.swift       CoreBluetooth 客户端 + 扫描/连接/OTA
    PairingKeyStore.swift        Keychain 配对密钥
  Model/
    VehicleModelCatalog.swift    车型表（按 SN 前四位）
    FirmwareCatalog.swift        内置固件清单 + SHA-256 白名单
  UI/
    RootView.swift               主界面 + 免责声明
    ScanSheet.swift              扫描列表 + 免责声明
    Theme.swift                  深色主题组件
Resources/
  Firmware/*.bin                 与上游一致的内置固件
  Assets.xcassets/AppIcon        1024 图标
project.yml                      XcodeGen 工程描述
.github/workflows/ios.yml        macOS 构建 + 未签名 IPA
publish.sh                       GitHub 发布脚本
```

## 固件白名单

写入前会用 `CryptoKit` 重算 SHA-256，与 `FirmwareCatalog` 中的常量比对，
不一致直接拒绝写入。清单与上游 v2.7.9 一致，包含：

| 方案 | DIS | TFT |
| --- | --- | --- |
| 未测试固件（v601） | 原厂、只改速度、全屏动画+时间电压 V1/V2 | 原厂 v341 |
| MZMIX2024（0xB1） | 原厂、只改速度、时间电压 V1 | 原厂 v341 |
| MZ3 30（v2.37.8412） | 原厂、解速 | 无 |
| Mmax2 110P（v6.4.1） | 原厂、解速 | 无 |
| MZ MIX 25（v3.1.5） | 原厂、解速 | 无 |
| F2z 110（v865） | 原厂、救援、解速 | v342 |
| F2z 110 Max（2401） | 原厂、显示解锁 | v342 |

## 与 Android 版的差异

- UI 用 SwiftUI 重写（原版是 3000 行命令式 View 构建），交互层级做了收敛：
  扫描列表独立成 sheet，写入确认统一走系统 Alert。
- 灯条颜色（`0x8E/0x9D` handle 写）保留了协议方法与 `AppModel.setHandleColor`，
  但界面暂未提供取色器。
- 上传文件选择使用系统 `fileImporter`，不再限制固件大小。
