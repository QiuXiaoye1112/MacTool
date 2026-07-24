# MacTool

一个 macOS 小工具，用来统计本轮亮屏时长，以及本轮充电/插电时长。

## macOS 27 兼容性

`0.10.0` 针对 macOS 27 更新了电池、功耗和网络读取：

- 同时兼容旧版 `AppleSmartBattery` 顶层字段，以及 macOS 27 的嵌套 `BatteryData` / `AppleSmartBatteryPack` 字段。
- AppleSMC 功耗读取失败时，使用 macOS 27 的 `PowerTelemetryData` 回退，不再直接显示不可用。
- VPN 或 IPv6 环境不再要求物理接口必须提供 IPv4 Router，并处理网络累计字节数在 4 GiB 回绕的情况。
- `--diagnostics` 会输出不含序列号的兼容性诊断，便于提交问题。

## 安装

从 [GitHub Releases](https://github.com/QiuXiaoye1112/MacTool/releases/latest) 下载最新的 `MacTool-*-arm64.dmg`，打开后把 `MacTool.app` 拖入 `Applications`。

当前安装包使用本地签名，首次启动若被 macOS 拦截，请在 Finder 中右键 `MacTool.app`，选择“打开”。

它会：

- 电池供电期间累计亮屏时长，息屏/锁屏/睡眠时暂停，恢复亮屏后接着累计。
- 插上充电器时重新计算充电/插电时长，拔电后保留到下一次插电。
- 插上充电器后保留上一轮亮屏时长，下一次拔电开始电池供电时清零并重新累计。
- 只在屏幕亮着且未锁屏时累计亮屏时长。
- 锁屏、息屏、系统睡眠时尽量不计入。
- 菜单栏版会保存当前这轮统计，App 重启后会恢复亮屏时间或插电时长。
- 开启实时功耗时，未插电使用 SMC `PPBR`；插电后状态栏显示 `PSTR` 系统功耗，下拉栏使用同一轮 SMC 采样的 `PDTR - PSTR` 显示电池净充放电功率。
- 开启网速显示时，每秒读取当前主网络接口的收发字节并显示下载、上传速度。
- 开启代理或 VPN 后，如果主接口变成 `utun` 隧道，则改为统计实际承载流量的活动物理网卡，避免隧道转发导致网速失真。

## 终端版

无需安装第三方依赖，macOS 自带 Python 3 或你自己安装的 Python 3 都可以。

```bash
git clone https://github.com/QiuXiaoye1112/MacTool.git
cd MacTool
python3 screen_time_terminal.py
```

可选参数：

```bash
python3 screen_time_terminal.py --interval 1
```

- `--interval`：轮询间隔，默认 `60` 秒。想更实时可以调小。

## 菜单栏版

需要安装 Xcode Command Line Tools，并确保 `swift --version` 可以运行。

直接从源码运行：

```bash
cd MacTool
swift run MacTool
```

构建成可双击打开的 macOS App：

```bash
cd MacTool
./scripts/build_app.sh
open dist/MacTool.app
```

遇到数据无法读取时，可以运行：

```bash
swift run MacTool --diagnostics
```

诊断结果只包含系统版本、容量、百分比和功率等数值，不输出电池、充电器或电脑序列号。

启动后会出现在菜单栏：

- 菜单栏只显示当前功率和上下叠放的实时网速，不显示计时。
- 开启网速后，状态栏会把下载和上传速度上下叠放，减少横向占用。
- 点开菜单始终可以看到亮屏累计、接电时长、实时功率和网速。
- 菜单里的 `Power` 可以独立开启或关闭功耗检测，并会记住选择。
- 菜单里的 `Network` 可以独立开启或关闭网速显示，并会记住选择。
- 下拉菜单使用系统图标区分时间、功率、网速、重置和退出。
- 菜单里的 `Reset` 可以手动重置当前这轮统计。

菜单栏版默认：

- 亮屏和充电计时保持原来的刷新逻辑。
- 功率和网速共用一个实时定时器，任一功能开启时每 `1` 秒刷新；各自关闭后只停止对应采样。
- 每 `60` 秒保存一次状态。
- 插拔电源、锁屏、息屏、系统睡眠、手动 Reset、退出 App 时会立即结算并保存。

想开机自动启动：

方式一，手动添加：

1. 打开 macOS `系统设置`。
2. 进入 `通用` -> `登录项`。
3. 把 `dist/MacTool.app` 加进去。

## 说明

终端版用 `pmset -g batt` 判断是否正在电池供电，用 `pmset -g assertions` 近似判断屏幕是否亮着。菜单栏版用 IOKit 判断电源来源，并监听 macOS 的屏幕睡眠、屏幕唤醒、系统睡眠、系统唤醒、锁屏和解锁通知，所以更接近真实亮屏时间。

菜单栏版的恢复逻辑：

- 电池供电且亮屏时：不会把 App 没运行期间的时间强行加进亮屏时间；它只恢复上次已经统计到的值，然后从重新启动后的当前时刻继续计算。
- 插电时：会保存插电开始时间，重启后继续显示本次插电/充电时长。

未插电时，状态栏优先读取 `PPBR` 显示电池放电功率。插电时，状态栏优先读取 `PSTR` 单独显示系统功耗；下拉栏另列 `Battery Power`，使用同一轮 SMC 采样的 `PDTR - PSTR` 显示净充电或净放电功率。macOS 27 上 SMC 字段不可用时，程序会回退到同一轮 `PowerTelemetryData` 的 `SystemPowerIn`、`SystemLoad` 和 `BatteryPower`。采样前后波动过大或字段缺失时，电池功率显示不可用，不使用更新较慢的电池电流值冒充秒级数据。插电后的首次明确方向立即生效，后续变化连续确认两次，并使用滞回区间避免图标闪烁。

插电、电量低于 100%、系统报告未充电且电池电流接近零时，程序识别为充电上限暂停状态。状态栏继续显示适配器供电下的系统功耗，下拉栏显示停止时的电量，例如 `Charging Paused (limit reached at 80%)`；设置其他上限时会随停止位置变化，不把 SMC 测量噪声显示成电池充电功率。
