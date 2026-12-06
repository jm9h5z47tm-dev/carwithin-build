# CarWithin × 小哈換電 BMS：功能規格書（v1.0）

狀態：**需求定稿，待實作**
日期：2026-12-06
作者：dsh / lead（與車主共同驗證）
適用：CarWithin iOS（任何可顯示 BMS 卡片的車型；首個實測載體：極核 ZEEHO AE6 儀表投屏）

---

## 1. 背景

本功能不綁定品牌：任何騎行者只要用的是「小哈換電」租賃電池，都可以在 CarWithin 的 BMS 卡片上看到這顆電池的狀態。

以極核 AE6 為例：儀表投屏後只顯示 CarPlay 畫面，車主騎的是「小哈換電」租賃電池，
想知道**當前這顆電池的電量/電壓/溫度/租期**，但：

- 儀表原生 BMS 只讀本車 BMS，讀不到換電電池（換電電池不是車的一部分）
- 官方「哈囉」App 要另外開手機看，騎行時不安全

因此：**在 CarWithin 內新增「小哈換電（雲端）」數據源**，把電池資訊以 BMS 卡片形式
疊加在儀表畫面上。

## 2. 目標 / 非目標

### 目標
1. `设置 → 电池与 BMS` 增加「BMS 數據來源」單選：關閉 / 儀表原生 / 小哈換電 / 藍牙廣播（選配）
2. 選「小哈換電」後，用**手機號 + 短信驗證碼**登錄車主自己的哈囉帳號
3. 自動發現車主當前的換電電池（不需要輸入電池編號）
4. 以現有 BMS 卡片渲染 SOC / 電壓 / 溫度 / 型號 / 更新時間
5. **App 直連哈囉 API**，不經過任何第三方伺服器
6. 換電後 60 秒內自動切換到新電池

### 非目標
- 不做換電下單、預約、支付
- 不做電池位置軌跡（隱私）
- 不代理他人請求（不營運中轉伺服器）
- 不做 SOH / 循環次數（官方未開放）

## 3. 使用者流程

```
安裝 App
  → 设定 → 电池与 BMS
  → BMS 数据来源：[小哈换电（云端）]
  → 手机号 [177xxxxxxxx]  [发送验证码]
  → 验证码 [______]  [登录]
  → ✅ 已登录 138****0000
  → 返回 → 启动投屏 → 仪表右下角出现电池卡片
```

## 4. 使用者必填資料（硬要求）

| # | 資料 | 必填 | 獲取方式 | 備註 |
|---|---|---|---|---|
| 1 | 手機號 | 必須 | 手動輸入 | 11 位大陸手機號，須與小哈換電帳號一致 |
| 2 | 短信驗證碼 | 必須（一次性） | 手動輸入 | 6 位，官方 5 分鐘有效；60 秒可重發 |
| 3 | token / ticket | 自動 | 登錄接口返回 | 存 Keychain，之後自動使用 |
| 4 | batteryNo | 自動 | `getReceiveBatteryInfoV3` | 換電後自動更新 |
| 5 | cityCode | 選填 | GPS 或預設 | 實測不傳亦能取到電池 |

## 5. 協議（實測確認）

### 5.1 網關

| 用途 | Host | 加密 |
|---|---|---|
| 登錄 | `https://api.hellobike.com/api?<action>` | 明文 JSON |
| 業務 | `https://switchpowerapi.hellobike.com/api?<action>` | AES + 簽名 |

### 5.2 加解密與簽名

```
AES-128-CBC / PKCS7
key = iv = "0199bec97dfa5e0d"      （16 字節 ASCII，pro 環境）
請求體   = base64( AES(明文 JSON) )
響應體   = base64( AES(密文) ) → 明文 JSON
簽名     = HmacSHA1(明文 + timestamp + nonce, secret).hex（40 位）
secret   = "386a09ea946d46f1b4ca3b4e3df8de45"
timestamp= 毫秒字串；nonce = 6 位隨機數字
```

> 參數來自開源專案 `Eggbeater5925/evwatch-monitor` 對小程序的分析，並經本項目逐條驗證。

### 5.3 業務請求 headers

```
Content-Type: text/plain;charset=UTF-8
signature: <40 hex>
nonce: <6 digits>
timestamp: <ms>
systemCode: LB64
chaos: true
x-chaos-env: pro-1.1.3-beta.1
User-Agent: okhttp/4.9.0
```

### 5.4 明文 JSON 結構

```json
{"systemCode":"LB64","version":"2.1.1","appVersion":"8.0.79",
 "action":"<action>","token":"<token>","ticket":"<ticket>",
 "chaosChangeBattery":true, ...業務參數}
```

## 6. 使用到的三條接口

### 6.1 自動發現電池

```
action: switchpower.user.getReceiveBatteryInfoV3
參數:   （無需 batteryNo）
響應:
{"code":0,"data":{
  "returnFlag":1,"supportNewReturn":true,
  "batteryList":[{"batteryNo":"8900000000","receiveTime":1796296416560,"batteryType":"60V/50Ah"}],
  "packageValidDate":1797788110045,
  "deadlineReturnDate":1797788110045,
  "depositType":1}}
```

### 6.2 電量

```
action: switchpower.user.getBatteryLifeInfo
參數:   {"waitBatteryLifeCmdResultFlag":true,
         "batteries":[{"batteryNo":"<batteryNo>"}]}
響應:   data.bindBatteries[0].batteryLife = 57
```

### 6.3 實時狀態

```
action: swp.li.user.battery.status
參數:   {"batteryNo":"<batteryNo>"}
響應:   data = {voltage, current, cellVoltageList[20],
                envTemperature, mosTemperature,
                batteryTemperatureOne..Four,
                cellMaxVoltage, cellMinVoltage, subVoltage}
```

（另有 `swp.li.user.battery.param` 提供規格與保護閾值，可選）

## 7. 字段映射（API → 卡片）

| 卡片字段 | API 來源 | 格式 |
|---|---|---|
| SOC 大字 | `batteryLife` | `57%` |
| 電壓 | `voltage` | `65.9 V` |
| 溫度 | `envTemperature`（缺則取電芯平均） | `26 °C` |
| 壓差 | `cellMaxVoltage − cellMinVoltage` | `3 mV`，>50 mV 標黃 |
| 型號 | `batteryType` | `60V/50Ah` |
| 更新 | `reportTime` → 本地時分 | `12:03`，>5 分鐘轉灰 |
| 電池尾號 | `batteryNo` 後 4 位 | `7477` |
| 租期 | `deadlineReturnDate` | `12-20` |

## 8. UI

### 8.1 設定頁

```
电池与 BMS
  BMS 数据来源   [关闭 / 仪表原生 / 小哈换电 / 蓝牙广播]
  ── 小哈换电 ──
  手机号  [__________]   [发送验证码]   (60s 倒数)
  验证码  [______]  [登录]
  状态    ✅ 已登录 138****0000   [退出登录]
  最后更新 12:03 · SOC 57%
```

### 8.2 卡片

```
┌────────────────┐
│  ⚡ 57%          │
│  65.9V · 26°C   │
│  60V/50Ah · 7477│
│  更新 12:03     │
└────────────────┘
```

沿用現有 `ANTBMSCardConfiguration`（位置/大小/外觀可調）。

## 9. 狀態機

| 狀態 | 觸發 | 卡片 | 設定頁 |
|---|---|---|---|
| 未登錄 | 首次/登出 | 「未登錄 · 點擊設置」 | 顯示登錄表單 |
| 發碼中 | 點發送 | — | 倒數 60s |
| 登錄中 | 提交驗證碼 | 「正在連接…」 | 顯示 loading |
| 正常 | 查到電池 | 顯示數據 | ✅ 已登錄 |
| 無電池 | batteryList 空 | 「未檢測到換電電池」 | 提示套餐/綁定 |
| token 過期 | code=103 | 「登錄已過期」 | 提示重新登錄 |
| 網路錯誤 | 超時/5xx | 上次值 + 灰字 | 顯示錯誤 |
| 暫停 | 停止投屏/背景 | 保持最後值 | — |

## 10. 輪詢與限流

| 項目 | 策略 |
|---|---|
| 間隔 | 投屏中 60 秒；非投屏 0 |
| 併發 | 序列化，同時最多 1 個請求 |
| 超時 | 10 秒 |
| 重試 | 失敗 1s → 3s → 之後每 60s |
| 熔斷 | 連續 3 次失敗 → 暫停 10 分鐘 |
| token 失效 | 停止輪詢，提示重新登錄（不重試） |
| 快取 | 上次成功值持久化，失敗時顯示舊值 |

實測：連續 10 次請求（~4 次/秒）無限流，延遲 ~245 ms；token 跨日有效。

## 11. 隱私與安全

- token/ticket 存 Keychain（`WhenUnlockedThisDeviceOnly`）
- 手機號日誌脫敏 `138****0000`，token 永不寫日誌
- 登出刪除 Keychain 條目
- 只讀三條接口；不調用下單/換電/軌跡
- 協議常量（AES key/sign secret）內嵌：等同小程序公開 JS，非帳號憑證

## 12. 風險與合規

| 風險 | 影響 | 緩解 |
|---|---|---|
| 哈囉改協議/換 key | 功能失效 | 遠程開關 + 明確錯誤提示；保留 BLE 備援 |
| 帳號風控 | 個別帳號受限 | 60 秒低頻、無寫操作 |
| ToS | 分發爭議 | 開源自編譯，README 明示風險自負 |
| AGPL | 分發需開源 | 本就開源 |

## 13. 驗收清單

1. 新用戶：手機號 → 收碼 → 登錄成功
2. 卡片顯示其電池 SOC，與官方 App 一致（實測 57%）
3. 換電後 ≤60 秒自動更新電池編號
4. 登出後停止請求，卡片回「未登錄」
5. 兩個帳號互不串數據
6. 無任何第三方伺服器參與
7. token 過期提示且不崩潰
8. 停止投屏後不再發請求

## 14. 實作計劃

| 階段 | 內容 | 產出 |
|---|---|---|
| 1 | `HellobikeBattery.swift`：crypto + client + session | 可登錄、可拉數據 |
| 2 | `ANTBMSController` 接入來源模式 | 卡片可顯示雲端電池 |
| 3 | 設定頁 UI（來源單選 + 登錄表單） | 可用 |
| 4 | 輪詢/退避/熔斷/快取 | 穩定 |
| 5 | 出包 + 實測 + 上游 PR | 交付 |

## 15. 附錄：實測數據（2026-12-06）

```
GET  batteryLife = 57%
voltage = 65.87 V, current = 0.0 A
cells = 20 × [3.293, 3.296] V, delta 3 mV
env 26°C, mos 26°C, NTC 25/26/26/26°C
batteryType = 60V/50Ah, T63G/60V45AH, 磷酸鐵鋰
packageValidDate = 2026-12-20
```
