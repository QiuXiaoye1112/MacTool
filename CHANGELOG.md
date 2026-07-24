# Changelog

## 0.10.0

- 修复 macOS 27 中电池容量字段迁移后，电池详情只显示电压的问题。
- 从 `AppleSmartBatteryPack` 读取原始电量、最大容量、设计容量和循环次数。
- AppleSMC 不可用时，使用 `PowerTelemetryData` 作为插电功耗回退。
- 改进 VPN、IPv6 和网络计数器回绕时的网速读取。
- 增加不包含设备序列号的 `--diagnostics` 诊断模式。
- 增加新旧电池数据布局的独立兼容性测试和 XCTest 回归测试。
