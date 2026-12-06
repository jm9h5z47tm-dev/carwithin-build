# 小哈换电（Hellobike）云端电池数据接入

本文说明 CarWithin 新增的「小哈换电（云端）」BMS 数据源：为什么做、要用户输入什么、数据从哪来、怎么显示。

> 关联需求书：`docs/hellobike-bms-spec.md`（本地仓库文档，含完整验收清单）

## 1. 为什么需要它

任何使用「小哈换电」租赁电池的骑行者都会遇到这个问题：换电电池不属于车辆 BMS，
仪表原生 BMS 读不到它；骑行中掏出手机看官方 App 不安全。

本功能**不绑定品牌**（极核 / 九号 / 其他均可），只要仪表端能显示 BMS 卡片就能用；
极核 AE6 只是首个实测载体。

CarWithin 已经有一条 BMS 卡片渲染链（`ANTBMSController` → `BMSCardRenderer` →
`InstrumentVideoCanvas` 叠加到每一帧），所以只要换一个「数据源」，电池信息就能
叠在 CarPlay 画面上。

## 2. 用户需要输入什么

只有两项：

| 数据 | 说明 |
|---|---|
| **手机号** | 11 位，必须与自己的小哈换电账号一致 |
| **短信验证码** | 6 位，一次性；官方 60 秒可重发、5 分钟有效 |

其余全部自动：token/ticket（Keychain）、电池编号（云端自动发现）、城市码（可选）。

**App 直连哈啰服务器，不经过任何第三方中转。** 每位用户用自己的账号登录，
只能看到自己的电池。

## 3. 数据从哪来

三条只读接口（`switchpowerapi.hellobike.com`）：

| 用途 | action | 关键字段 |
|---|---|---|
| 自动发现电池 | `switchpower.user.getReceiveBatteryInfoV3` | `batteryList[].batteryNo`、`deadlineReturnDate` |
| 电量 | `switchpower.user.getBatteryLifeInfo` | `bindBatteries[0].batteryLife` |
| 实时状态 | `swp.li.user.battery.status` | `voltage`、`current`、`cellVoltageList[20]`、`envTemperature`、`mosTemperature` |

登录走明文网关 `api.hellobike.com`：`user.account.sendCodeV2` → `user.account.weixinMobileLogin`。

### 报文格式

```
请求体 = base64( AES-128-CBC/PKCS7( 明文 JSON ) )
key = iv = "0199bec97dfa5e0d"
签名   = HmacSHA1( 明文 + timestamp + nonce, "386a09ea946d46f1b4ca3b4e3df8de45" )
```

协议参数来自开源项目 [`Eggbeater5925/evwatch-monitor`](https://github.com/Eggbeater5925/evwatch-monitor)
对小程序的分析，并已在本项目逐条实测验证（非猜测）。

## 4. App 内的实现

```
App/HellobikeBattery.swift
├─ HellobikeBatterySession       登录态（存 Keychain）
├─ HellobikeBatteryClient        AES/HMAC + 登录 + 三条接口
├─ HellobikeBatterySnapshot      → ANTBMSReading（复用现有卡片渲染）
├─ HellobikeBatterySource        轮询 / 退避 / 熔断
└─ BMSSourceMode                 关闭 / 仪表原生 / 小哈换电 / 蓝牙广播
```

设置路径：`设置 → 电池与 BMS → 数据来源`。选「小哈换电（云端）」后出现登录入口。

### 刷新策略

| 场景 | 行为 |
|---|---|
| 投屏开始 / 回前台 | 立即拉取 |
| 投屏中 | 每 60 秒 |
| 停止投屏 / 进后台 | 停止轮询 |
| 失败 | 1s → 3s → 60s；连续 3 次暂停 10 分钟 |
| token 失效（code 103） | 停止轮询，提示重新登录 |

已实测：连续 10 次请求（约 4 次/秒）无限流，单次延迟约 245 ms。

## 5. 卡片内容

| 字段 | 来源 |
|---|---|
| SOC 大字 | `batteryLife` |
| 电压 | `voltage` |
| 温度 | `envTemperature`（缺失时用 4 路 NTC 平均） |
| 压差 | `cellMax − cellMin`（>50 mV 高亮） |
| 型号 | `batteryType` |
| 更新 / 到期 | `reportTime` / `deadlineReturnDate` |

## 6. 隐私与合规

- token/ticket 仅存本机 Keychain，**不上传任何服务器**
- 手机号日志脱敏（`138****0000`）
- 只读三条接口：不下单、不换电、不读轨迹
- 协议常量内嵌于 App：等同小程序公开 JS，不构成账号凭据
- 使用非官方接口，用户需自行承担风险；本项目不提供官方支持承诺

## 7. 已知限制

| 限制 | 说明 |
|---|---|
| 无 SOH / 循环次数 | 官方未开放（相关路由 104） |
| 数据新鲜度 | 电池静置时上报稀疏（实测约 12 分钟一次） |
| 账号门槛 | 必须是有效的小哈换电账号；无账号用户回退「蓝牙广播」 |
| 协议变更 | 哈啰若更换 key 会失效，需要更新 |

## 8. 致谢

协议参数来自 `Eggbeater5925/evwatch-monitor` 的公开分析；本实现独立编写并与抓包逐条核对。
