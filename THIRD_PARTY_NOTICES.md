# Third-Party Notices

## 上游项目

本工程是 [EVWD1337/NinebotDebug](https://github.com/EVWD1337/NinebotDebug)
（MIT License，Copyright © 2026 ReaWork）的 iOS 移植版：BLE 协议、Encryption2
与固件容器实现、车型表和内置固件均来自上游 v2.7.9。原许可证见 `LICENSE`。

## Apple 框架

使用 CoreBluetooth、CryptoKit、CommonCrypto、Security 与 SwiftUI，
分别受 Apple SDK 许可条款约束。

## Ninebot 名称与固件

Ninebot、Segway-Ninebot、Mz MIX 及相关产品名称属于其各自权利人，本项目不是
Ninebot 官方项目。仓库只包含内置推荐固件按钮实际引用的固件包；实验性开机动画、
提取的商业素材和无关固件未包含在内。用户需自行确认对所使用固件拥有必要权利或授权。

## 协议实现

蓝牙与固件容器实现仅用于互操作研究与自有设备维护。重新分发或用于其它车型前，
请先审阅源码并自行验证。
