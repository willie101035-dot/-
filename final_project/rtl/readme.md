# ResNet50 Conv1 8×147 – HDL API

本文件說明 PolarFire SoC Icicle Kit 的第一層卷積加速器 HDL 介面，共 10 個檔案（8 個 SystemVerilog、2 個 Verilog）。各檔案分別介紹功能、輸入、輸出、參數、運算方法與使用範例。

CPU 使用 AXI Slave 設定 DDR 位址與啟動運算；AXI Master 負責讀取影像及權重、寫回結果。

## 檔案清單

| 檔案 | 功能 |
| --- | --- |
| c147_board_conv1_axi_top.sv | 加速器頂層 |
| c147_board_conv1_axi_lite_regs.sv | 控制暫存器 |
| c147_board_conv1_integrated_8x147.sv | 整體流程控制 |
| c147_board_conv_axi_read.sv | DDR 讀取 |
| c147_board_conv_image_bank.sv | 影像 Buffer |
| c147_board_conv_weight_group_buf.sv | 權重 Buffer |
| c147_board_conv_mac_8x147.sv | 平行卷積運算 |
| c147_board_conv_axi_write_8.sv | DDR 結果寫回 |
| conv147_board_adapter.v | 板級介面及 Reset |
| conv147_sidebands.v | AXI ID 與輔助訊號 |


---

## 1. c147_board_conv1_axi_top.sv


### 1. 功能

連接 AXI Slave 控制暫存器與卷積系統，提供 CPU 控制、DDR 讀寫及 IRQ。

### 2. Inputs / Outputs

| 訊號 | 方向 | 位元數 | 功能 |
| --- | --- | ---: | --- |
| `clk_accel` | Input | 1 | 加速器時脈 |
| `rst` | Input | 1 | 高準位同步 Reset |
| `s_axi_awaddr`, `s_axi_awprot`, `s_axi_awvalid` | Input | 12、3、1 | 控制暫存器寫入 Offset、保護訊號、有效 |
| `s_axi_awready` | Output | 1 | 接收寫入位址 |
| `s_axi_wdata`, `s_axi_wstrb`, `s_axi_wvalid` | Input | 32、4、1 | CPU 寫入資料、byte mask、有效 |
| `s_axi_wready` | Output | 1 | 接收寫入資料 |
| `s_axi_bresp`, `s_axi_bvalid` | Output | 2、1 | 寫入回應 |
| `s_axi_bready` | Input | 1 | CPU 接收寫入回應 |
| `s_axi_araddr`, `s_axi_arprot`, `s_axi_arvalid` | Input | 12、3、1 | 控制暫存器讀取 Offset、保護訊號、有效 |
| `s_axi_arready` | Output | 1 | 接收讀取位址 |
| `s_axi_rdata`, `s_axi_rresp`, `s_axi_rvalid` | Output | 32、2、1 | 暫存器資料、回應、有效 |
| `s_axi_rready` | Input | 1 | CPU 接收讀取資料 |
| `m_axi_araddr`, `m_axi_arlen`, `m_axi_arsize`, `m_axi_arburst` | Output | 32、8、3、2 | DDR 讀取位址、長度、大小、模式 |
| `m_axi_arvalid` / `m_axi_arready` | Output / Input | 各 1 | 讀取位址握手 |
| `m_axi_rdata`, `m_axi_rresp`, `m_axi_rlast`, `m_axi_rvalid` | Input | 32、2、1、1 | DDR 讀取資料、回應、最後一筆、有效 |
| `m_axi_rready` | Output | 1 | 可接收讀取資料 |
| `m_axi_awaddr`, `m_axi_awlen`, `m_axi_awsize`, `m_axi_awburst` | Output | 32、8、3、2 | DDR 寫入位址、長度、大小、模式 |
| `m_axi_awvalid` / `m_axi_awready` | Output / Input | 各 1 | 寫入位址握手 |
| `m_axi_wdata`, `m_axi_wstrb`, `m_axi_wlast`, `m_axi_wvalid` | Output | 32、4、1、1 | 寫入資料、byte mask、最後一筆、有效 |
| `m_axi_wready` | Input | 1 | DDR 可接收寫入資料 |
| `m_axi_bresp`, `m_axi_bvalid` | Input | 2、1 | DDR 寫入回應 |
| `m_axi_bready` | Output | 1 | 接收寫入回應 |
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
| `s_axi_awaddr`, `s_axi_awprot`, `s_axi_awvalid` | Input | 12、3、1 | 控制暫存器寫入 Offset、保護訊號、有效 |
| `s_axi_awready` | Output | 1 | 接收寫入位址 |
| `s_axi_wdata`, `s_axi_wstrb`, `s_axi_wvalid` | Input | 32、4、1 | CPU 寫入資料、byte mask、有效 |
| `s_axi_wready` | Output | 1 | 接收寫入資料 |
| `s_axi_bresp`, `s_axi_bvalid` | Output | 2、1 | 寫入回應 |
| `s_axi_bready` | Input | 1 | CPU 接收寫入回應 |
| `s_axi_araddr`, `s_axi_arprot`, `s_axi_arvalid` | Input | 12、3、1 | 控制暫存器讀取 Offset、保護訊號、有效 |
| `s_axi_arready` | Output | 1 | 接收讀取位址 |
| `s_axi_rdata`, `s_axi_rresp`, `s_axi_rvalid` | Output | 32、2、1 | 暫存器資料、回應、有效 |
| `s_axi_rready` | Input | 1 | CPU 接收讀取資料 |
| `input_base`, `weight_base`, `output_base` | Output | 各 32 | 設定的 DMA 位址 |
| `start` | Output | 1 | 啟動脈衝 |
| `busy`, `done`, `error` | Input | 各 1 | 運算狀態 |
| `error_code` | Input | 4 | 錯誤代碼 |
| `cycle_count` | Input | 32 | 運算週期 |
| `irq` | Output | 1 | DONE 或 ERROR 通知 |

### 3. Parameters

AXI4-Lite、32-bit data、12-bit local offset。無可調參數。

#### 暫存器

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
| `m_axi_araddr`, `m_axi_arlen`, `m_axi_arsize`, `m_axi_arburst` | Output | 32、8、3、2 | DDR 讀取位址、長度、大小、模式 |
| `m_axi_arvalid` / `m_axi_arready` | Output / Input | 各 1 | 讀取位址握手 |
| `m_axi_rdata`, `m_axi_rresp`, `m_axi_rlast`, `m_axi_rvalid` | Input | 32、2、1、1 | DDR 讀取資料、回應、最後一筆、有效 |
| `m_axi_rready` | Output | 1 | 可接收讀取資料 |
| `m_axi_awaddr`, `m_axi_awlen`, `m_axi_awsize`, `m_axi_awburst` | Output | 32、8、3、2 | DDR 寫入位址、長度、大小、模式 |
| `m_axi_awvalid` / `m_axi_awready` | Output / Input | 各 1 | 寫入位址握手 |
| `m_axi_wdata`, `m_axi_wstrb`, `m_axi_wlast`, `m_axi_wvalid` | Output | 32、4、1、1 | 寫入資料、byte mask、最後一筆、有效 |
| `m_axi_wready` | Input | 1 | DDR 可接收寫入資料 |
| `m_axi_bresp`, `m_axi_bvalid` | Input | 2、1 | DDR 寫入回應 |
| `m_axi_bready` | Output | 1 | 接收寫入回應 |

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

使用 AXI Master 讀取 DDR，將每筆 32-bit 資料交給影像或權重 Buffer。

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
| `m_axi_araddr`, `m_axi_arlen`, `m_axi_arsize`, `m_axi_arburst` | Output | 32、8、3、2 | DDR 讀取位址、長度、大小、模式 |
| `m_axi_arvalid` / `m_axi_arready` | Output / Input | 各 1 | 讀取位址握手 |
| `m_axi_rdata`, `m_axi_rresp`, `m_axi_rlast`, `m_axi_rvalid` | Input | 32、2、1、1 | DDR 讀取資料、回應、最後一筆、有效 |
| `m_axi_rready` | Output | 1 | 可接收讀取資料 |

### 3. Parameters

固定每 beat 32-bit（4 bytes），INCR Burst，最多 16 beats，且不得跨越 4KB 邊界。

### 4. Method

檢查地址與長度 → 發送 AR → 接收 R 資料 → Buffer ready 時交付資料 → 完成時 DONE=1。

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

固定 8 個 Filter，每個 147 個乘積；147 項補 1 個零供 DOTP 成對運算。8 級暫存 pipeline（DOTP + 7 級加法樹）。CONV147_PORTABLE 為模擬用條件編譯。

#### 同檔案內的 DOTP 子模組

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
| `m_axi_awaddr`, `m_axi_awlen`, `m_axi_awsize`, `m_axi_awburst` | Output | 32、8、3、2 | DDR 寫入位址、長度、大小、模式 |
| `m_axi_awvalid` / `m_axi_awready` | Output / Input | 各 1 | 寫入位址握手 |
| `m_axi_wdata`, `m_axi_wstrb`, `m_axi_wlast`, `m_axi_wvalid` | Output | 32、4、1、1 | 寫入資料、byte mask、最後一筆、有效 |
| `m_axi_wready` | Input | 1 | DDR 可接收寫入資料 |
| `m_axi_bresp`, `m_axi_bvalid` | Input | 2、1 | DDR 寫入回應 |
| `m_axi_bready` | Output | 1 | 接收寫入回應 |

### 3. Parameters

固定一次接受 8 筆 INT32，共 32 bytes；每筆獨立 AXI 32-bit 單 beat 寫入。

### 4. Method

接收 8 組 offset/data → 依序送出 AW 與 W → 等待 B 回應 → 下一筆 → 8 筆成功後 group_done 脈衝。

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
| `s_axi_awaddr`, `s_axi_araddr` | Input | 各 32 | CPU 寫入、讀取地址 |
| `s_axi_awprot`, `s_axi_arprot` | Input | 各 3 | AXI 保護訊號 |
| `s_axi_awvalid`, `s_axi_wvalid`, `s_axi_arvalid` | Input | 各 1 | 控制請求有效 |
| `s_axi_awready`, `s_axi_wready`, `s_axi_arready` | Output | 各 1 | 控制請求可接收 |
| `s_axi_wdata`, `s_axi_wstrb` | Input | 32、4 | CPU 寫入資料及 byte mask |
| `s_axi_bresp`, `s_axi_bvalid`, `s_axi_rdata`, `s_axi_rresp`, `s_axi_rvalid` | Output | 2、1、32、2、1 | CPU 讀寫回應及資料 |
| `s_axi_bready`, `s_axi_rready` | Input | 各 1 | CPU 接收回應 |
| `irq` | Output | 1 | 加速器中斷通知 |
| `m_axi_araddr`, `m_axi_arlen`, `m_axi_arsize`, `m_axi_arburst` | Output | 32、8、3、2 | DDR 讀取請求 |
| `m_axi_arvalid` / `m_axi_arready` | Output / Input | 各 1 | DDR 讀取地址握手 |
| `m_axi_rdata`, `m_axi_rresp`, `m_axi_rlast`, `m_axi_rvalid` | Input | 32、2、1、1 | DDR 回傳資料 |
| `m_axi_rready` | Output | 1 | 可接收 DDR 資料 |
| `m_axi_awaddr`, `m_axi_awlen`, `m_axi_awsize`, `m_axi_awburst` | Output | 32、8、3、2 | DDR 寫入請求 |
| `m_axi_awvalid` / `m_axi_awready` | Output / Input | 各 1 | DDR 寫入地址握手 |
| `m_axi_wdata`, `m_axi_wstrb`, `m_axi_wlast`, `m_axi_wvalid` | Output | 32、4、1、1 | DDR 寫入資料 |
| `m_axi_wready` | Input | 1 | DDR 可接收資料 |
| `m_axi_bresp`, `m_axi_bvalid` | Input | 2、1 | DDR 寫入回應 |
| `m_axi_bready` | Output | 1 | 可接收寫入回應 |

### Parameters

無可調參數。板級控制地址為 32-bit，內部控制地址為 12-bit。

### Method

當 reset_n 或 pll_lock 為 0 時，保持內部 Reset；兩者為 1 後，經兩個時脈同步釋放 Reset。將 CPU AXI 控制地址的低 12-bit 傳給加速器頂層，其他 AXI 資料與握手訊號直接傳遞。地址範圍由外部 interconnect 解碼。

### Use Case

CPU 對已映射的 0x60040008 進行寫入時，adapter 將低 12-bit 0x008 送至控制暫存器，代表 INPUT_ADDR。


---

## 10. conv147_sidebands.v

### 功能

處理 AXI 介面額外的 ID，讓讀取及寫入回應 ID 對應已接收的請求。其餘本加速器未使用的 AXI 輔助訊號集中接到 unused_response。

### Inputs / Outputs

| 訊號 | 方向 | 位元數 | 功能 |
| --- | --- | ---: | --- |
| `clk` | Input | 1 | 時脈 |
| `awid`, `arid` | Input | 各 9 | CPU 寫入及讀取 ID |
| `awvalid`, `awready`, `arvalid`, `arready` | Input | 各 1 | 地址握手 |
| `bid`, `rid` | Output | 各 9 | 對應寫入、讀取回應 ID |
| `awlen`, `arlen` | Input | 各 8 | AXI 傳輸長度 |
| `awsize`, `arsize` | Input | 各 3 | 傳輸大小 |
| `awburst`, `arburst`, `awlock`, `arlock` | Input | 各 2 | 傳輸與鎖定輔助訊號 |
| `awcache`, `arcache`, `awqos`, `arqos`, `awregion`, `arregion` | Input | 各 4 | AXI 輔助訊號 |
| `awuser`, `aruser`, `wuser`, `wlast` | Input | 各 1 | User 與最後一筆訊號 |
| `master_bid`, `master_rid` | Input | 各 3 | Master 回應 ID |
| `master_buser`, `master_ruser` | Input | 各 1 | Master User 回應 |
| `unused_response` | Output | 1 | 未使用訊號的 XOR 結果（非運算狀態） |

### Parameters

無可調參數。控制端 ID 9-bit；適用於目前單筆 outstanding 的 AXI 控制介面。

### Method

AWVALID 與 AWREADY 同時為 1 時，記錄 AWID 到 BID；ARVALID 與 ARREADY 同時為 1 時，記錄 ARID 到 RID。ID 暫存器沒有 Reset，需在對應地址握手之後才使用回應 ID。

### Use Case

當 CPU 寫入地址握手且 AWID=5，模組記錄 BID=5，供對應寫入回應使用。


---

## 驗證說明

使用範例為介面功能示意，非此次重新執行的測試。先前 ModelSim portable small 整合測試已通過 39,984 筆 DDR 讀取及 256 筆 INT32 寫入比對（197,051 cycles，0 errors、0 warnings）。此結果不代表完整影像或實體板卡驗證。

