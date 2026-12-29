# Changelog

## 0.10.3

- 状态栏文字改用系统菜单栏同款等宽数字字体（`monospacedDigitSystemFont`，功耗 `13pt Medium`、网速 `8pt Semibold`），保持原有两行网速堆叠布局不变，修复模板图渲染下字体偏细的问题。

## 0.10.2

- 移除 `NSStatusBarButton` 中的 `NSTextField` / `NSStackView` 子视图，改为单张 Retina 模板 `NSImage` 直接绘制到 `button.image`，彻底修复 macOS 26/27 下 `NSStatusItem` replicant 自激重绘导致的 ~45% 持续 CPU 占用问题。

## 0.10.1

- 预缓存旋转后的状态栏与菜单图标，按状态 diff 更新菜单栏文案与宽度，下拉菜单关闭时跳过菜单项更新，降低主线程与 WindowServer 功耗。
- 息屏、锁屏、切换会话与系统休眠时自动暂停实时定时器，并放宽定时器合并容差（仅开启功耗时自动降频至 2 秒采样，开启网速时稳态功耗每 2 秒采样）。
- 电池供电时改用单键 SMC 快路径、插电时缓存慢变化电池状态，并通过 `IORegistryEntryCreateCFProperty` 定点读取替代每秒全量 IORegistry 属性树拷贝。
- 修复 SMC 读数瞬时波动或键值不支持时触发的每秒重连风暴，并加入连接失败退避与唤醒重连。
- 通过 `SCDynamicStore` 事件通知缓存主物理网卡并复用单次 `getifaddrs` 快照，消除 VPN/代理环境下的每秒 `configd` IPC 开销。
- 新增状态栏渲染、节拍调度、网络速率计算与 SMC 重试策略单元测试，以及 macOS 自动打包发布工作流。

## 0.10.0

- 修复 macOS 27 中电池容量字段迁移后，电池详情只显示电压的问题。
- 从 `AppleSmartBatteryPack` 读取原始电量、最大容量、设计容量和循环次数。
- AppleSMC 不可用时，使用 `PowerTelemetryData` 作为插电功耗回退。
- 改进 VPN、IPv6 和网络计数器回绕时的网速读取。
- 增加不包含设备序列号的 `--diagnostics` 诊断模式。
- 增加新旧电池数据布局的独立兼容性测试和 XCTest 回归测试。
