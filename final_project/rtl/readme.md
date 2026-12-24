# ResNet50 Conv1 硬體加速器 IP 與 RTL API

本專案使用 PolarFire SoC Icicle Kit 實作 ResNet50 第一層卷積，採用 8×147 DOTP 平行乘加架構。

## 硬體架構

```text
ResNet50 Conv1 Accelerator
├── conv147_board_adapter.v
│   └── c147_board_conv1_axi_top.sv
│       ├── c147_board_conv1_axi_lite_regs.sv
│       └── c147_board_conv1_integrated_8x147.sv
│           ├── c147_board_conv_axi_read.sv
│           ├── c147_board_conv_image_bank.sv
│           ├── c147_board_conv_weight_group_buf.sv
│           ├── c147_board_conv_mac_8x147.sv
│           │   └── c147_board_conv147_dotp_pair（同一個 .sv）
│           └── c147_board_conv_axi_write_8.sv
└── conv147_sidebands.v（板級輔助模組）
```

以下 API 只列自訂功能相關的控制及資料介面，省略標準匯流排訊號。Method 與 Use Case 仍依照現有 HDL 設計說明。

## 1. c147_board_conv1_axi_top.sv


### 1. 功能

連接 CPU 控制暫存器及卷積控制器，提供 DDR 讀寫與完成通知。

### 2. Inputs / Outputs

| 訊號 | 方向 | 位元數 | 功能 |
| --- | --- | ---: | --- |
| `clk_accel` | Input | 1 | 加速器時脈 |
| `rst` | Input | 1 | 高準位同步 Reset |
| `irq` | Output | 1 | DONE 通知或 ERROR |

### 3. Parameters

| 參數 | 預設值 | 功能 |
| --- | ---: | --- |
| RUN_HEIGHT | 112 | 每個輸出通道處理的列數 |
| RUN_WIDTH | 112 | 每個輸出通道處理的欄數 |
| RUN_GROUPS | 8 | Filter 批數，每批 8 個 |

參數供縮小測試範圍；DDR 仍使用完整尺寸配置與固定 CHW stride，不是任意影像尺寸設定。

### 4. Method

CPU 設定三組 DDR 位址 → 啟動 → 卷積系統讀取資料、運算、寫回 → CPU 查詢 STATUS。

### 5. Use Case

CPU透過 0x60040008、0x60040010、0x60040018 寫入合法 DMA 位址，再寫 CONTROL=1；檢查 STATUS 的 DONE/ERROR。

---

## 2. c147_board_conv1_axi_lite_regs.sv


### 1. 功能

接收 CPU 暫存器讀寫，將位址與 start 送給卷積控制器，回傳狀態。

### 2. Inputs / Outputs

| 訊號 | 方向 | 位元數 | 功能 |
| --- | --- | ---: | --- |
| `clk_accel` | Input | 1 | 加速器時脈 |
| `rst` | Input | 1 | 高準位同步 Reset |
| `input_base`, `weight_base`, `output_base` | Output | 各 32 | 設定的 DMA 位址 |
| `start` | Output | 1 | 啟動脈衝 |
| `busy`, `done`, `error` | Input | 各 1 | 運算狀態 |
| `error_code` | Input | 4 | 錯誤代碼 |
| `cycle_count` | Input | 32 | 運算週期 |
| `irq` | Output | 1 | DONE 或 ERROR 通知 |

### 3. Parameters

無


### 控制暫存器

基底位址：`0x60040000`。Offset 如下。

| Offset | 名稱 | 存取 | 說明 |
| --- | --- | --- | --- |
| 0x00 | CONTROL | W | bit0 START、bit1 CLEAR_DONE；讀回 0 |
| 0x04 | STATUS | R | bit0 BUSY、bit1 DONE、bit2 ERROR |
| 0x08 | INPUT_ADDR | R/W | 影像 DDR 位址 |
| 0x0C | INPUT_ADDR_HI | R/W | 只能寫 0 |
| 0x10 | WEIGHT_ADDR | R/W | 權重 DDR 位址 |
| 0x14 | WEIGHT_ADDR_HI | R/W | 只能寫 0 |
| 0x18 | OUTPUT_ADDR | R/W | 輸出 DDR 位址 |
| 0x1C | OUTPUT_ADDR_HI | R/W | 只能寫 0 |
| 0x20 | CYCLE_COUNT | R | 運算週期 |
| 0x24 | CYCLE_COUNT_HI | R | 固定 0 |
| 0x28 | ERROR_CODE | R | 錯誤代碼 |
| 0x2C | HW_ID | R | 0x08147001 |

地址暫存器儲存位置，不是資料。

### 4. Method

CPU 設定地址 → CONTROL 寫入 1 → 輸出一個 start 脈衝 → 讀取 STATUS。BUSY 中禁止改地址或再啟動。CLEAR_DONE 不會清除 ERROR。

### 5. Use Case

CONTROL=1 啟動；STATUS bit0=BUSY、bit1=DONE、bit2=ERROR。CONTROL=2 清除 DONE。

---

## 3. c147_board_conv1_integrated_8x147.sv


### 1. 功能

控制影像載入、8 批權重讀取、視窗產生、MAC 與寫回，依序處理所有輸出位置。

### 2. Inputs / Outputs

| 訊號 | 方向 | 位元數 | 功能 |
| --- | --- | ---: | --- |
| `clk_accel` | Input | 1 | 加速器時脈 |
| `rst` | Input | 1 | 高準位同步 Reset |
| `input_base`, `weight_base`, `output_base` | Input | 各 32 | 影像、權重、輸出緩衝區 DMA 起始位址 |
| `start` | Input | 1 | 啟動一次運算 |
| `busy`, `done`, `error` | Output | 各 1 | 運算中、完成、錯誤 |
| `error_code` | Output | 4 | 錯誤代碼 |
| `cycle_count` | Output | 32 | 運算區間時脈數 |

### 3. Parameters

| 參數 | 預設值 | 功能 |
| --- | ---: | --- |
| RUN_HEIGHT | 112 | 每個輸出通道處理的列數 |
| RUN_WIDTH | 112 | 每個輸出通道處理的欄數 |
| RUN_GROUPS | 8 | Filter 批數，每批 8 個 |

參數供縮小測試範圍；DDR 仍使用完整尺寸配置與固定 CHW stride，不是任意影像尺寸設定。

### 4. Method

等待 START → 讀取 150,528 bytes 影像 → 讀取當批 1,176 bytes 權重 → 取得視窗 → MAC → 寫回 → 下一位置／下一批 → DONE。任何錯誤須妥善處理 outstanding AXI 再協調 reset。

### 5. Use Case

完整影像 INT8 CHW（3×224×224），權重 INT8 OIHW（64×3×7×7），輸出 INT32 CHW（64×112×112）。三個地址必須 4-byte 對齊，且 DDR 緩衝區合法、互不重疊。

---

## 4. c147_board_conv_axi_read.sv


### 1. 功能

依照起始位址與長度讀取 DDR，將每筆 32-bit 資料交給影像或權重 Buffer。

### 2. Inputs / Outputs

| 訊號 | 方向 | 位元數 | 功能 |
| --- | --- | ---: | --- |
| `clk_accel` | Input | 1 | 加速器時脈 |
| `rst` | Input | 1 | 高準位同步 Reset |
| `start` | Input | 1 | 啟動讀取 |
| `base_addr`, `byte_count` | Input | 各 32 | DDR 起始位址、讀取 byte 數 |
| `busy`, `done`, `error` | Output | 各 1 | 讀取狀態 |
| `error_code` | Output | 3 | 1 參數錯誤、2 RRESP、3 RLAST |
| `word_data`, `word_index` | Output | 各 32 | 資料、從 0 開始的 word 編號 |
| `word_valid` / `word_ready` | Output / Input | 各 1 | Buffer 資料握手 |

### 3. Parameters

無

### 固定規格

固定每 beat 32-bit（4 bytes），INCR Burst，最多 16 beats，且不得跨越 4KB 邊界。


### 4. Method

檢查地址與長度 → 讀取 DDR → Buffer ready 時交付資料 → 更新 word_index → 全部完成後 DONE=1。

### 5. Use Case

當 byte_count=1176 且位址對齊時，應交付 294 筆 32-bit 權重資料。byte_count 不可為 0，必須是 4 的倍數。

---

## 5. c147_board_conv_image_bank.sv


### 1. 功能

儲存完整 RGB 影像並依照輸出座標取得 7×7×3 卷積視窗。

### 2. Inputs / Outputs

| 訊號 | 方向 | 位元數 | 功能 |
| --- | --- | ---: | --- |
| `clk_accel` | Input | 1 | 加速器時脈 |
| `rst` | Input | 1 | 高準位同步 Reset |
| `load_start` | Input | 1 | 啟動影像載入 |
| `load_busy`, `image_loaded` | Output | 各 1 | 載入中、完成 |
| `img_word_data` | Input | 32 | 4 個 INT8 影像資料 |
| `img_word_valid` / `img_word_ready` | Input / Output | 各 1 | 影像資料握手 |
| `window_req` | Input | 1 | 要求視窗 |
| `out_y`, `out_x` | Input | 各 7 | 輸出座標（0 至 111） |
| `window_ready` | Output | 1 | 可接受視窗請求 |
| `window_valid` | Output | 1 | 視窗資料有效 |
| `window_data` | Output | 1176 | 147 個 INT8 像素 |

### 3. Parameters

無

### 固定規格

固定影像 3×224×224、Kernel 7×7、Stride 2、Padding 3（補零）；147 個 RAM bank，每個 1024×8 bits。


### 4. Method

讀入 37,632 個 little-endian 32-bit words → 依 CHW 儲存 → 接收座標 → 取得對應視窗，邊界以 0 填補。

### 5. Use Case

影像載入後，out_y=0、out_x=0，當 window_req 與 window_ready 同為 1 時接受請求，經 3 級暫存讀取流程後輸出 window_data。

---

## 6. c147_board_conv_weight_group_buf.sv


### 1. 功能

一次儲存 8 個 Filter 的 147 個 INT8 權重，提供給平行 MAC。

### 2. Inputs / Outputs

| 訊號 | 方向 | 位元數 | 功能 |
| --- | --- | ---: | --- |
| `clk_accel` | Input | 1 | 加速器時脈 |
| `rst` | Input | 1 | 高準位同步 Reset |
| `load_start` | Input | 1 | 開始載入權重 |
| `load_group` | Input | 3 | Filter 批次編號 0 至 7 |
| `load_busy`, `weights_loaded` | Output | 各 1 | 載入中、完成 |
| `current_group` | Output | 3 | 目前批次 |
| `weight_word_data` | Input | 32 | DDR 讀到的 4 個權重 |
| `weight_word_valid` / `weight_word_ready` | Input / Output | 各 1 | 權重資料握手 |
| `weight_data` | Output | 9408 | 8×147 個 INT8 權重 |

### 3. Parameters

無

### 固定規格

固定 8 個 Filter × 147 bytes＝1,176 bytes；294 筆 32-bit words，OIHW 順序。


### 4. Method

load_start → 依序接收 294 words → weights_loaded=1 → 將全部權重送給 MAC。

### 5. Use Case

load_group=0 時，先載入 Filter 0～7 的權重；完成後 weight_data 最低 1176 bits 為 Filter 0。

---

## 7. c147_board_conv_mac_8x147.sv


### 1. 功能

使用 PolarFire DSP DOTP 同時處理 8 個 Filter，將每個 Filter 的 147 個乘積加總。

### 2. Inputs / Outputs

| 訊號 | 方向 | 位元數 | 功能 |
| --- | --- | ---: | --- |
| `clk_accel` | Input | 1 | 加速器時脈 |
| `rst` | Input | 1 | 高準位同步 Reset |
| `in_valid` | Input | 1 | 視窗與權重有效 |
| `activation` | Input | 1176 | 147 個 signed INT8 像素 |
| `weight` | Input | 9408 | 8×147 個 signed INT8 權重 |
| `out_valid` | Output | 1 | 運算結果有效 |
| `result` | Output | 256 | 8 個 signed INT32 結果 |

### 3. Parameters

無

### 固定規格

固定 8 個 Filter，每個 147 個乘積；147 項補 1 個零供 DOTP 成對運算。8 級暫存 pipeline（DOTP + 7 級加法樹）。CONV147_PORTABLE 為模擬用條件編譯。


### 同檔案內的 DOTP 子模組

`c147_board_conv147_dotp_pair` 接收 `clk`（1 bit）、`x0`、`x1`、`w0`、`w1`（各 signed INT8），輸出 `pair_sum`（signed 17-bit），為兩組乘積加總。硬體使用 MACC_PA，portable 模擬使用乘加運算。

### 4. Method

輸入視窗與權重 → DOTP 成對乘加 → 加法樹加總 → 符號擴展為 INT32。MAC 本身可每拍接受一組，整合系統一次只處理一個視窗。

### 5. Use Case

若所有 147 個像素與 8 組權重均為 1，則 out_valid=1 時，8 個結果皆為 147。這是理論範例。

---

## 8. c147_board_conv_axi_write_8.sv


### 1. 功能

將 MAC 的 8 個 INT32 結果依序寫入 DDR 對應的輸出通道位置。

### 2. Inputs / Outputs

| 訊號 | 方向 | 位元數 | 功能 |
| --- | --- | ---: | --- |
| `clk` | Input | 1 | 加速器時脈 |
| `rst` | Input | 1 | 高準位同步 Reset |
| `output_base` | Input | 32 | DDR 輸出起始位址 |
| `write_valid` / `write_ready` | Input / Output | 各 1 | 寫入請求握手 |
| `write_offset` | Input | 176 | 8 個 22-bit byte offset |
| `write_data` | Input | 256 | 8 個 INT32 結果 |
| `group_done`, `write_error` | Output | 各 1 | 8 筆完成、寫入錯誤 |

### 3. Parameters

無

### 固定規格

固定一次接受 8 筆 INT32，共 32 bytes；每筆獨立 AXI 32-bit 單 beat 寫入。


### 4. Method

接收並保存 8 組 offset/data → 逐筆計算 DDR 位址、寫入並等待成功回應 → 8 筆均完成後 group_done 脈衝。

### 5. Use Case

第一個輸出座標 (0,0) 的 Filter 0～7，CHW 偏移為 0、50176、100352…351232 bytes；每筆位置為 output_base 加上相應 offset。

---

## 9. conv147_board_adapter.v

### 功能

連接 Icicle Kit SmartDesign 與加速器頂層，將控制地址轉換為低 12-bit Offset，並產生內部 Reset。DDR 讀寫訊號直接連接至頂層。

### Inputs / Outputs

| 訊號 | 方向 | 位元數 | 功能 |
| --- | --- | ---: | --- |
| `clk_accel` | Input | 1 | 加速器時脈 |
| `reset_n` | Input | 1 | 低準位板級 Reset |
| `pll_lock` | Input | 1 | PLL 時脈鎖定狀態 |
| `irq` | Output | 1 | 加速器中斷通知 |

### Parameters

無


### Method

當 reset_n 或 pll_lock 為 0 時，保持內部 Reset；兩者為 1 後，經兩個時脈同步釋放 Reset。將 CPU AXI 控制地址的低 12-bit 傳給加速器頂層，其他 AXI 資料與握手訊號直接傳遞。地址範圍由外部 interconnect 解碼。

### Use Case

CPU 對已映射的 0x60040008 進行寫入時，adapter 將低 12-bit 0x008 送至控制暫存器，代表 INPUT_ADDR。


---

## 10. conv147_sidebands.v

### 功能

板級輔助模組，處理傳輸識別編號與未使用的介面輔助訊號，本身不參與卷積運算。

### Inputs / Outputs

| 訊號 | 方向 | 位元數 | 功能 |
| --- | --- | ---: | --- |
| `clk` | Input | 1 | 時脈 |
| `unused_response` | Output | 1 | 未使用訊號的 XOR 結果（非運算狀態） |

### Parameters

無


### Method

當控制端接收讀寫請求時記錄對應 ID，供回應使用。其餘未使用的輔助訊號集中以 XOR 輸出；ID 暫存器無 Reset，須在相應握手後使用。

### Use Case

例如控制端接收 ID=5 的寫入請求，該筆回應使用相同的 ID=5，使請求與回應對應。


---

## 驗證說明

使用範例為介面功能示意，非此次重新執行的測試。先前 ModelSim portable small 整合測試已通過 39,984 筆 DDR 讀取及 256 筆 INT32 寫入比對（197,051 cycles，0 errors、0 warnings）。此結果不代表完整影像或實體板卡驗證。

