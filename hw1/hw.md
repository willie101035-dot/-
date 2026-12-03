# 自訂 AXI4-Lite IP 與 PL → PS 中斷（led_counter）

## 技術文件

### 專案說明

本專案使用 **EGO-XZ7／Zynq-7000 XC7Z020**，建立具有 LED 計數與按鈕中斷功能的自訂 IP。

PL 端以 100 MHz 時脈產生一秒計時，驅動四顆 LED 顯示 `0～15` 的二進位計數。按下中央按鈕 BTNC 後，IP 透過 `IRQ_F2P` 通知 PS。CPU 執行中斷處理函式，再透過 AXI4-Lite 寫入命令，使計數與秒計時歸零，並清除中斷。

CPU 另外透過 AXI 讀取 LED 計數，在 UART 終端機顯示計數值與中斷累計次數。

| 項目 | 設定 |
|---|---|
| 開發板 | EGO-XZ7 |
| FPGA／SoC | XC7Z020-CLG484-1 |
| 開發工具 | Vivado 2018.3、SDK 2018.3 |
| 硬體語言 | Verilog |
| 軟體環境 | Cortex-A9 CPU #0、Standalone C |
| IP 控制介面 | AXI4-Lite Slave |
| AXI 資料寬度 | 32 bits |
| IP 時脈 | 100 MHz |
| IP 基底位址 | `0x43C00000` |
| GIC 中斷編號 | `61` |
| 程式記憶體配置 | `ps7_ram_0` |

### breakdown

#### first layer：PS／PL 系統架構

```mermaid
flowchart LR
    BTN["中央按鈕 BTNC"] --> IP["PL：led_counter"]
    CLK["PS FCLK_CLK0<br/>100 MHz"] --> IP
    RST["Processor System Reset"] --> IP
    IP --> LED["4-bit LED"]

    CPU["PS：Cortex-A9 CPU #0"] -->|"AXI 讀寫"| AXI["AXI Interconnect"]
    AXI -->|"S00_AXI"| IP
    IP -->|"interrupt → IRQ_F2P"| GIC["PS：GIC"]
    GIC -->|"IRQ"| CPU
    CPU -->|"UART 輸出"| PC["電腦終端機"]
```

AXI 與中斷線具有不同用途：

| 路徑 | 用途 |
|---|---|
| CPU → AXI → IP | 寫入控制命令 |
| IP → AXI → CPU | 回傳計數與狀態 |
| IP → IRQ_F2P → GIC | 通知 CPU 有按鈕事件 |
| CPU → UART → 電腦 | 顯示 LED 讀回值與中斷訊息 |

#### second layer：IP 頂層

##### `led_counter_v1_0.v`

此檔案負責 IP 外部介面與內部模組的連接，將時脈參數、按鈕、LED、中斷及 AXI 訊號傳入內部模組。

```mermaid
flowchart TB
    TOP["led_counter_v1_0"]
    TOP --> PARAM["CLK_FREQ_HZ<br/>預設 100000000"]
    TOP --> PORT["btn、led、interrupt"]
    TOP --> AXIP["S00_AXI"]
    PARAM --> CORE["led_counter_v1_0_S00_AXI"]
    PORT --> CORE
    AXIP --> CORE
```

#### bottom layer：IP 功能邏輯

##### `led_counter_v1_0_S00_AXI.v`

```mermaid
flowchart TB
    BTN["btn"] --> SYNC["兩級同步<br/>btn_meta、btn_sync"]
    SYNC --> DB["20 ms 防彈跳<br/>btn_stable"]
    DB --> EDGE["按下事件偵測<br/>button_press"]
    EDGE --> IRQ["中斷保存<br/>irq_pending"]
    IRQ --> OUT["interrupt"]

    CLK["100 MHz"] --> TIMER["一秒計時<br/>second_count"]
    TIMER --> CNT["4-bit 計數<br/>led_count"]
    CNT --> LED["led"]

    WRITE["AXI 寫入<br/>位址與資料暫存"] --> CMD["reset_command"]
    CMD -->|"歸零"| TIMER
    CMD -->|"歸零"| CNT
    CMD -->|"清除"| IRQ

    CNT --> READ["AXI 讀取資料選擇"]
    IRQ --> READ
    DB --> READ
    READ --> RDATA["S_AXI_RDATA"]
```

### AOV 圖

以下表示一次按鈕中斷的處理順序；LED 計數與 CPU 主迴圈會持續獨立執行。

```mermaid
flowchart TD
    A["開始：下載 bitstream"] --> B["PL 開始計時與 LED 計數"]
    B --> C["CPU 啟動，寫入初始歸零命令"]
    C --> D["初始化 GIC、註冊處理函式並開啟 IRQ"]
    D --> E["使用者按下 BTNC"]
    E --> F["PL 同步並確認按鈕穩定 20 ms"]
    F --> G["產生 button_press"]
    G --> H["irq_pending 設為 1"]
    H --> I["GIC 將中斷 61 送到 CPU"]
    I --> J["執行 LedInterruptHandler"]
    J --> K["讀取 0x08，確認中斷狀態"]
    K --> L["對 0x00 寫入 1"]
    L --> M["IP 清零計數、秒計時及中斷"]
    M --> N["InterruptCount 加一"]
    N --> O["返回主程式，透過 UART 顯示訊息"]
```

### FSM／控制流程

本設計沒有使用明確命名的 `state` 暫存器。以下以狀態圖說明計數器與旗標形成的控制流程。

#### 按鈕防彈跳

```mermaid
stateDiagram-v2
    [*] --> Stable
    Stable --> Stable : 輸入與已確認狀態相同
    Stable --> Checking : 輸入與已確認狀態不同
    Checking --> Stable : 輸入回到已確認狀態，計時清零
    Checking --> Checking : 新狀態尚未維持 20 ms
    Checking --> Update : 新狀態持續 20 ms
    Update --> Stable : 更新 btn_stable
```

只有 `btn_stable` 從 `0` 變成 `1` 時，才會產生一次 `button_press`。放開按鈕只更新狀態，不產生按下事件。

#### 中斷保存與清除

```mermaid
stateDiagram-v2
    [*] --> NoPending
    NoPending --> Pending : button_press
    Pending --> Pending : 等待 CPU 清除
    Pending --> NoPending : reset_command 且無新按下事件
    NoPending --> NoPending : 無按下事件
```

若新的按鈕事件與清除命令同拍發生，程式中的按鈕事件具有優先權，`irq_pending` 保持為 `1`。

#### AXI 寫入控制

```mermaid
flowchart TD
    A["等待 AXI 寫入"] --> B["AWVALID 與 AWREADY 握手<br/>保存位址，aw_pending = 1"]
    A --> C["WVALID 與 WREADY 握手<br/>保存資料，w_pending = 1"]
    B --> D{"位址與資料都已收到？"}
    C --> D
    D -->|"否"| E["等待尚未收到的通道"]
    E --> D
    D -->|"是"| F["write_commit"]
    F --> G["解碼位址、WSTRB 與資料"]
    G --> H["產生寫入回應 BVALID"]
    H --> I["等待 BREADY 握手"]
    I --> A
```

AXI 位址與寫入資料可以在不同週期抵達，因此分別暫存，兩者都收到後才執行命令。

### tspec

| 項目 | 規格 |
|---|---|
| AXI／功能邏輯時脈 | 100 MHz |
| 時脈週期 | 10 ns |
| LED 更新間隔 | 100,000,000 個時脈週期，約 1 秒 |
| LED 計數範圍 | `0～15`，之後回到 `0` |
| 按鈕同步 | 兩級暫存器 |
| 按鈕防彈跳 | 新狀態持續 2,000,000 個週期，約 20 ms |
| 按鈕有效電位 | 高電位 |
| 中斷輸出 | 高電位有效，保持至軟體清除 |
| 重置輸入 | `S_AXI_ARESETN`，低電位有效，於時脈正緣取樣 |
| 軟體歸零 | 同時清除 LED 計數與秒計時 |
| 按鈕到歸零的延遲 | 同步、防彈跳、CPU 中斷與 AXI 存取時間的總和 |

中斷維持時間取決於 CPU 何時完成清除，並非固定寬度脈波。

## AXI 暫存器配置

### 位址對照

| 位移 | 實際位址 | 存取 | 功能 |
|---|---|---|---|
| `0x00` | `0x43C00000` | 寫入命令／讀回 0 | bit 0 寫 `1`：歸零、重新計時、清除中斷 |
| `0x04` | `0x43C00004` | 唯讀 | bit `[3:0]` 為 `led_count` |
| `0x08` | `0x43C00008` | 唯讀 | bit `[0]` 為 `irq_pending` |
| `0x0C` | `0x43C0000C` | 唯讀 | bit `[0]` 為 `btn_stable` |

狀態暫存器未使用的高位元回傳 `0`。對狀態位置的寫入不改變功能狀態。

本版本沒有沿用範本的 `slv_reg0～3` 名稱，而是將位址對應至實際功能暫存器或命令。

### CPU 寫入 IP

```c
Xil_Out32(IP_BASE + COMMAND_OFFSET, 1U);
```

資料路徑：

```text
CPU 寫入 1
    ↓
S_AXI_WDATA
    ↓
wdata_hold
    ↓
搭配 awaddr_hold 與 wstrb_hold 解碼
    ↓
reset_command
    ↓
LED 計數、秒計時與中斷狀態清零
```

`reset_command` 是寫入交易產生的命令，不是持續保持為 `1` 的控制暫存器。

### CPU 讀取 IP

```c
LedValue = Xil_In32(IP_BASE + COUNT_OFFSET) & 0xFU;
```

資料路徑：

```text
CPU 提供讀取位址 0x04
    ↓
IP 選擇 led_count
    ↓
rdata_reg
    ↓
S_AXI_RDATA
    ↓
CPU 的 LedValue
```

`S_AXI_RDATA` 是資料線，`rdata_reg` 是回應暫存器，`led_count` 才是 IP 實際保存的計數。

讀取回應等待 CPU 接收期間，`rdata_reg` 保持不變；即使 LED 同時加一，也不會改寫尚未完成的那筆回應。

## 專案模組架構

| 原始檔／元件 | 主要作用 |
|---|---|
| `led_counter_v1_0.v` | 自訂 IP 頂層，連接外部腳位、AXI 介面與內部模組。 |
| `led_counter_v1_0_S00_AXI.v` | AXI 交易、按鈕同步、防彈跳、計數及中斷邏輯。 |
| `processing_system7_0` | 提供 ARM CPU、PS UART、AXI Master 與 PL 時脈。 |
| AXI Interconnect | 將 PS 的 AXI 存取導向自訂 IP。 |
| Processor System Reset | 產生周邊與 AXI 所需的重置信號。 |
| `helloworld.c` | 初始化中斷、處理按鈕事件、讀取 LED 值並輸出 UART 訊息。 |
| `xparameters.h` | BSP 產生的硬體位址與裝置編號。 |
| `lscript.ld` | 決定程式、資料、heap 與 stack 的記憶體配置。 |
| `pin.xdc` | 指定按鈕、LED 的封裝腳位與 I/O 標準。 |

### `led_counter_v1_0.v` 頂層

| 項目 | 訊號／參數 | 作用 |
|---|---|---|
| 功能時脈參數 | `CLK_FREQ_HZ` | 預設 100 MHz，傳入內部模組計算一秒與防彈跳時間。 |
| 按鈕輸入 | `btn` | 連接中央按鈕。 |
| LED 輸出 | `led[3:0]` | 連接四顆 LED。 |
| 中斷輸出 | `interrupt` | 連接 PS 的 `IRQ_F2P[0]`。 |
| AXI 介面 | `S00_AXI` | 接收 CPU 讀寫交易。 |
| 內部實例 | `led_counter_v1_0_S00_AXI_inst` | 執行功能邏輯。 |

### 按鈕與計數邏輯

| 內部訊號 | 作用 |
|---|---|
| `btn_meta` | 非同步按鈕輸入的第一級同步暫存器。 |
| `btn_sync` | 第二級同步暫存器，供防彈跳邏輯使用。 |
| `debounce_count` | 計算新輸入狀態持續的週期數。 |
| `btn_stable` | 防彈跳後確認的按鈕狀態。 |
| `btn_stable_d` | 保存上一拍的穩定狀態。 |
| `button_press` | 穩定按鈕狀態由低轉高時產生一拍事件。 |
| `irq_pending` | 保存尚未由 CPU 清除的中斷要求。 |
| `second_count` | 一秒計時器，正常範圍為 `0～99,999,999`。 |
| `led_count` | 4-bit 計數，範圍為 `0～15`。 |
| `reset_command` | CPU 正確寫入命令後，觸發計數與中斷清除。 |

### AXI 寫入邏輯

| 訊號 | 作用 |
|---|---|
| `S_AXI_AWADDR` | CPU 提供的寫入位址。 |
| `S_AXI_AWVALID`／`S_AXI_AWREADY` | 同時為 `1` 時接收寫入位址。 |
| `awaddr_hold` | 保存已接收的寫入位址。 |
| `aw_pending` | 表示已保存位址，等待完成這筆交易。 |
| `S_AXI_WDATA` | CPU 傳來的 32-bit 寫入資料。 |
| `S_AXI_WSTRB` | 指定哪些位元組有效。 |
| `S_AXI_WVALID`／`S_AXI_WREADY` | 同時為 `1` 時接收寫入資料。 |
| `wdata_hold`／`wstrb_hold` | 保存資料與位元組有效遮罩。 |
| `w_pending` | 表示已保存寫入資料。 |
| `write_commit` | 位址、資料皆備妥，執行一次寫入處理。 |
| `bvalid_reg` | 保存寫入回應有效狀態，直到 CPU 接收。 |

### AXI 讀取邏輯

| 訊號 | 作用 |
|---|---|
| `S_AXI_ARADDR` | CPU 提供的讀取位址。 |
| `S_AXI_ARVALID`／`S_AXI_ARREADY` | 同時為 `1` 時接受讀取要求。 |
| `rdata_reg` | 保存這次讀取回傳的資料。 |
| `rvalid_reg` | 表示讀取回應有效。 |
| `S_AXI_RDATA` | 將 `rdata_reg` 輸出到 AXI。 |
| `S_AXI_RVALID`／`S_AXI_RREADY` | 同時為 `1` 時完成讀取回應。 |

## PS 軟體架構

### 中斷初始化

| 函式 | 作用 |
|---|---|
| `XScuGic_LookupConfig()` | 查詢 GIC 的硬體設定。 |
| `XScuGic_CfgInitialize()` | 初始化 GIC 驅動及相關設定。 |
| `XScuGic_SetPriorityTriggerType()` | 設定中斷 61 的優先權與高電位觸發方式。 |
| `XScuGic_Connect()` | 將中斷 61 對應至 `LedInterruptHandler()`。 |
| `Xil_ExceptionRegisterHandler()` | 將 CPU IRQ 入口交給 GIC 共用處理函式。 |
| `XScuGic_Enable()` | 開啟指定中斷來源。 |
| `Xil_ExceptionEnable()` | 允許 CPU 接收 IRQ。 |

中斷呼叫路徑：

```text
IRQ_F2P
    ↓
GIC：中斷 61
    ↓
CPU IRQ 入口
    ↓
XScuGic_InterruptHandler()
    ↓
LedInterruptHandler()
```

### `LedInterruptHandler()`

| 程式動作 | 作用 |
|---|---|
| 讀取 `PENDING_OFFSET` | 確認 IP 的 `irq_pending` 為 `1`。 |
| 對 `COMMAND_OFFSET` 寫入 `1` | 命令 IP 歸零、重新計時並清除中斷。 |
| 讀回 `PENDING_OFFSET` | 在命令寫入後執行周邊讀回。 |
| `InterruptCount++` | 累計 CPU 已處理的中斷次數。 |

中斷函式不直接列印 UART 訊息，避免延長處理時間。

### `main()` 主迴圈

| 變數／動作 | 作用 |
|---|---|
| `InterruptCount` | 中斷函式更新的處理次數，宣告為 `volatile`。 |
| `CurrentInterruptCount` | 主程式這一輪讀到的次數。 |
| `LastInterruptCount` | 上次已列印的次數，避免重複輸出。 |
| `LedValue` | CPU 從 IP 讀回的 LED 計數。 |
| `LastLedValue` | 上次已列印的 LED 值。 |
| `Xil_In32(IP_BASE + 0x04)` | 透過 AXI 讀回 PL 計數。 |
| `xil_printf()` | 將計數及中斷資訊送往 UART。 |

`LastLedValue` 初始化為 `0xFFFFFFFFU`，確保第一次讀到的 `0～15` 計數會被印出。

## 使用的腳位

| 板上資源 | FPGA 腳位 | 訊號 | 用途 |
|---|---|---|---|
| BTNC | P16 | `btn` | 觸發按鈕中斷 |
| LED0 | T22 | `led[0]` | 計數最低位元 |
| LED1 | T21 | `led[1]` | 計數 bit 1 |
| LED2 | U22 | `led[2]` | 計數 bit 2 |
| LED3 | U21 | `led[3]` | 計數最高位元 |

以上 PL 接腳使用 `LVCMOS33`。

```tcl
set_property PACKAGE_PIN P16 [get_ports {btn}]
set_property IOSTANDARD LVCMOS33 [get_ports {btn}]

set_property PACKAGE_PIN T22 [get_ports {led[0]}]
set_property PACKAGE_PIN T21 [get_ports {led[1]}]
set_property PACKAGE_PIN U22 [get_ports {led[2]}]
set_property PACKAGE_PIN U21 [get_ports {led[3]}]

set_property IOSTANDARD LVCMOS33 [get_ports {led[*]}]
```

## 操作與觀察

1. 在 Vivado 產生 bitstream，匯出硬體時勾選 Include bitstream。
2. SDK 更新 Hardware Platform 與 BSP。
3. 確認程式使用新版 IP 位址與中斷編號。
4. 保留目前可運作的 `ps7_ram_0` 記憶體配置。
5. 下載新版 bitstream 與 ELF。
6. 若偵錯停在 `main()`，按 F8 繼續。
7. 以 UART 終端機連接板子，通訊參數須與 BSP 一致。
8. 觀察 LED 每秒計數，並按 BTNC 測試歸零。

### 預期 UART 輸出

以下為輸出格式示例，不是擷取的實測紀錄：

```text
LED counter started. Press BTNC to reset.
[LED] Value = 0, binary = 0000
[LED] Value = 1, binary = 0001
[LED] Value = 2, binary = 0010
[INTERRUPT] Button pressed, reset command sent! Total = 1
[LED] Value = 0, binary = 0000
[LED] Value = 1, binary = 0001
```

`[LED]` 是 CPU 透過 AXI 讀回的 PL 計數；`[INTERRUPT]` 表示 CPU 已執行中斷處理並送出歸零命令。兩者列印順序可能因事件時間而不同。

## 模擬結果與驗證狀態

目前未提供自訂 IP 的 testbench、模擬波形及完整 UART 擷取，因此本節列出應驗證的項目，不宣稱已完成模擬。

| 驗證項目 | 預期結果 |
|---|---|
| 重置 | LED 計數、秒計時與中斷旗標為 0。 |
| 一秒計時 | 累積指定時脈週期後，LED 加一。 |
| 計數溢位 | `15 → 0`。 |
| 短暫按鈕彈跳 | 未持續穩定 20 ms，不應形成有效按下事件。 |
| 持續按住按鈕 | 只產生一次按下事件。 |
| 中斷保持 | PS 未清除前，`interrupt` 持續為高。 |
| 命令寫入 | 對 `0x00` 寫入 `1` 後，計數與秒計時歸零、中斷清除。 |
| 位元組遮罩 | `WSTRB[0] = 0` 時，不執行 bit 0 命令。 |
| AXI 位址與資料分開到達 | 兩者皆收到後才執行寫入。 |
| AXI 讀取背壓 | `RVALID = 1`、`RREADY = 0` 時，回傳資料保持穩定。 |
| 新事件與清除同拍 | 保留新事件，`irq_pending = 1`。 |

### 已知限制

- `irq_pending` 只有一個位元；尚未清除前的多次按壓不會排成事件佇列。
- UART 顯示目前採主迴圈輪詢，可能略過 CPU 未及讀取的中間計數。
- LED 計數可在 CPU 暫停時繼續；只看到 LED 加一，不能單獨證明中斷成功。
- 先前程式改放內部 RAM 後可執行，DDR 問題尚未獨立定位；目前保留 `ps7_ram_0`。
- `CLK_FREQ_HZ` 必須等於實際 AXI 時脈頻率，否則計時與防彈跳時間會改變。
