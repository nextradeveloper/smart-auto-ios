# 来源和修改记录

本目录的 iAP2 无线链路、CSM 和无线消息 C 实现移植自 DiPlay：

- 项目：https://github.com/shihabal3amri/DiPlay
- 作者：DiPlay contributors，原仓库所有版权声明继续有效。
- 固定提交：`615b32ce0b40cd0b99ce94ba23a512001553684f`
- 依据文件：`shared/src/main/java/com/shilapi/xcertplay/iap2/wire/Iap2CsmFramer.kt`、`Iap2Wire.kt`；`iap2/message/Iap2Messages.kt`；`transport/Iap2WirelessControlClient.kt`。
- 固定测试向量：`shared/src/test/java/com/shilapi/xcertplay/transport/Iap2WirelessControlClientTest.kt`。
- 链路参考 `transport/Iap2LinkEngine.kt`、`transport/Iap2LinkChannel.kt`。MFi 消息交换参考 `mfi/Iap2MfiAuthenticationClient.kt` 和 `iap2/message/Iap2Messages.kt`。
- 本目录按 GNU GPL v3 分发，完整文本见 `LICENSE`。

2026-11-16 修改：Kotlin 编解码逻辑移植为 C11；固定缓冲区、无堆分配、回调接收、零拷贝 TLV 迭代；增加本机 ASan/UBSan 测试和 ARM64 静态库编译。不包含上游 Android UI、DiAuto UI、MFi 私钥、配件证书、原厂固件或闭源 SDK。

2026-11-21 增加无线链路 C11 端点，采用限制帧长和发送窗口、同步 transport 回调、握手和收帧超时。配件认证消息交换调用外部授权签名器。无线 CarPlay 接收器的蓝牙和媒体接入待完成。

同日按 `transport/Iap2IdentificationClient.kt`、`transport/Iap2WirelessControlClient.kt` 增加无线配件识别与认证后的热点引导状态机。Bluetooth 首次引导只发布实现的认证和无线交接能力，不声明位置、车辆、串流订阅或 EA 数据服务。

视频接收参考 `airplay/ScreenStream.kt`、`airplay/AirPlayCrypto.kt` 和 `media/MediaCodecSupport.kt`，仅移植 H.264 路径。使用 libsodium 的 IETF ChaCha20-Poly1305 接口，未实现自有加密算法。移植不分发原厂 FFmpeg 或视频素材。

AirPlay 配对验证和控制记录参考 `airplay/PairVerify.kt`、`airplay/ControlCipher.kt`、`airplay/CarPlayMediaEngine.kt`，使用 libsodium 实现 X25519、Ed25519、HKDF-SHA512 及记录认证。独立测试采用临时或固定测试密钥；不含生产接收器配对材料。

主屏幕 RTSP 协商参考 `airplay/RtspMessage.kt`、`airplay/AirPlaySession.kt`，通过 libplist 2.7.0 编解码二进制 plist（[上游发布](https://github.com/libimobiledevice/libplist/releases/tag/2.7.0)，源码许可证为 LGPL 2.1）。如后续分发静态链接的程序，需保留对应依赖的许可证、源码和重新链接条件；本地台架目前不打包发布第三方库。

首次 AirPlay 配对参考 `airplay/PairSetup.kt` 与 `airplay/Srp6a.kt`。使用 OpenSSL libcrypto 的大数运算（[OpenSSL 3.5.6](https://github.com/openssl/openssl/releases/tag/openssl-3.5.6)，Apache-2.0）及 libsodium。模块不包含上游默认配对码；测试代码的配对材料仅供夹具。App/车机接入须用用户授权的配对窗口，限制尝试次数并与 iAP2 对端绑定。

GT 临时 Bonjour 响应器来自 [Apple mDNSResponder](https://github.com/apple-oss-distributions/mDNSResponder/tree/d4658af3f5f291311c6aee4210aa6d39bda82bbe)。`bonjour/apple-gt.patch` 修改其 Apache-2.0 POSIX 接口范围和私有套接字。上游代码及其版权声明适用 [上游许可证](https://github.com/apple-oss-distributions/mDNSResponder/blob/d4658af3f5f291311c6aee4210aa6d39bda82bbe/LICENSE)。本地测试由独立进程运行响应器。

MFi v3 签名适配与 AirPlay `/auth-setup` 参考固定提交的 `mfi/LocalMfiAuthenticationClient.kt` 和 `airplay/MfiSapAuthSetup.kt`。证书与签名句柄由外部供应，代码使用 OpenSSL 和 libsodium。测试生成短期自签证书及合成密钥，未包含上游 APK 的身份材料。

板载 I2C 配件认证流程参考同一提交的 `mfi/MfiAuthenticationClient.kt`。C11 接口使用调用方已打开的 Linux I2C 设备，由认证芯片完成签名。[DiPlay 芯片接口](https://github.com/shihabal3amri/DiPlay/blob/615b32ce0b40cd0b99ce94ba23a512001553684f/shared/src/main/java/com/shilapi/xcertplay/mfi/MfiAuthenticationClient.kt)

媒体 LPCM 和旋钮 HID 参考同一提交的 `airplay/AirPlaySession.kt`、`airplay/AirPlayHid.kt` 和 `common` 的 `WheelKeyService.kt`。音频接收使用 libsodium 验证媒体记录，命令在加密事件通道中发送。GT 播放适配调用仪表现有 ALSA 库。[DiPlay 会话实现](https://github.com/shihabal3amri/DiPlay/blob/615b32ce0b40cd0b99ce94ba23a512001553684f/shared/src/main/java/com/shilapi/xcertplay/airplay/AirPlaySession.kt)
