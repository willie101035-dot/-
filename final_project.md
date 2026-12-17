# 期末專案：ResNet50 第一層卷積 FPGA 硬體加速器

平台：Microchip PolarFire SoC Icicle Kit ES（MPFS250T_ES-FCVG484E），開發環境 Libero SoC 2023.2、ModelSim Microsemi Pro 2023.1，RISC-V Linux。

> **目前進度（2026-12-17）：** 8×147 DOTP 運算核心、AXI4 Master、AXI4-Lite 控制暫存器及整合 RTL 已完成小規模模擬驗證；SmartDesign 整合與整板 Synthesis 已完成。整板 Place and Route、SmartTime、Linux Driver 與實際上板比較仍待完成。

## 題目

### ResNet50 影像辨識

ResNet50 是由卷積、殘差區塊、池化及全連接層組成的影像分類網路。本專案將第一層卷積（Conv1）移至 FPGA 執行，其餘網路維持在 RISC-V Linux 上執行。目的是分析平行乘加、記憶體資料重複利用與 AXI 資料傳輸對推論速度的影響。

### 加速對象：第一層 7×7 卷積

第一層對 224×224 的 RGB 影像使用 64 個濾波器。每一個濾波器大小為 3×7×7，因此每個輸出元素需要 147 次乘加（MAC）。

| 項目 | 規格 |
|---|---:|
| 輸入影像（CHW） | 3 × 224 × 224 |
| Kernel | 7 × 7 |
| Stride | 2 |
| Padding | 3 |
| Filter 數量 | 64 |
| 輸出（CHW） | 64 × 112 × 112 |
| 每個輸出 MAC 數 | 147 |
| 輸出元素數 | 802,816 |
| 整層 MAC 數 | 118,013,952 |

輸出尺寸：

$$H_{out}=W_{out}=\left\lfloor\frac{224+2\times3-7}{2}\right\rfloor+1=112$$

運算量：

$$64\times112\times112\times3\times7\times7=118,013,952\ \text{MACs}$$

本專案以 8 組濾波器並行計算，相較於一個乘加單元依序處理各元素，可減少運算核心所需的時脈數。然而，實際的整層速度仍取決於 AXI 傳輸、緩衝區與控制器的排程。

| 實作方式 | Conv1 執行時間 | 備註 |
|---|---:|---|
| RISC-V 軟體 INT8 Conv1 | 待測 | 使用相同輸入、權重與數值格式 |
| FPGA 8×147 Conv1 | 待上板測量 | 含 DDR 讀取和結果寫入 |
| 加速倍數 | 待計算 | 軟體時間 / FPGA 時間 |

### 軟硬體分工

```mermaid
flowchart TD
    A([RGB 影像]) --> B[Linux：影像前處理與 INT8 量化]
    B --> C[DDR：輸入影像與權重]
    C --> D[FPGA：Conv1 7×7]
    D --> E[DDR：INT32 卷積結果]
    E --> F[Linux：反量化、BN、ReLU、Max Pooling]
    F --> G[Stage 1 至 Stage 4]
    G --> H[GAP、FC、Softmax]
    H --> I([Top-5 分類結果])
```

| 步驟 | 執行者 | 輸出尺寸 |
|---|---|---|
| 前處理、量化 | RISC-V Linux | 3×224×224 |
| Conv1 | FPGA | 64×112×112 |
| 反量化、BN、ReLU | Linux | 64×112×112 |
| Max Pooling | Linux | 64×56×56 |
| Stage 1 | Linux | 256×56×56 |
| Stage 2 | Linux | 512×28×28 |
| Stage 3 | Linux | 1024×14×14 |
| Stage 4 | Linux | 2048×7×7 |
| GAP、FC、Softmax | Linux | ImageNet 1000 類別 |

課程要求的 AXI Slave、AXI Master 和 RTL 已建置；Linux 驅動與 PPA 完整分析是後續工作。本專案不將整個 ResNet50 都搬入 FPGA。

## 演算法

### 步驟 1：取得卷積視窗（Window）

依照輸出位置 $(y,x)$，從三個輸入 channel 取出 7×7 視窗。左上角位置為 $(2y-3,2x-3)$；超出 224×224 影像範圍的位置填入零。

```text
RGB 影像                         Conv1 輸出
3 × 224 × 224                    64 × 112 × 112

R：7 × 7 = 49 個像素 ──┐
G：7 × 7 = 49 個像素 ──┼── 147 個 INT8 activation
B：7 × 7 = 49 個像素 ──┘
```

### 步驟 2：卷積乘加

神經網路的 Conv1 使用 cross-correlation 形式（權重不翻轉）：

$$Y[o,y,x]=\sum_{c=0}^{2}\sum_{i=0}^{6}\sum_{j=0}^{6}X[c,2y+i-3,2x+j-3]\cdot W[o,c,i,j]$$

簡化範例：將 activation `[2, -3, 4, 1]` 與 weight `[1, 2, -1, 3]` 進行內積：

```text
2 × 1 + (-3) × 2 + 4 × (-1) + 1 × 3
= 2 - 6 - 4 + 3
= -5
```

實際每個濾波器有 147 個乘積，全部累加後才得到一個 INT32 卷積輸出。

### 步驟 3：9×9 DOTP 乘法架構

本專案使用 PolarFire Math Block 的 `MACC_PA` DOTP 模式。兩組 signed INT8 運算元分別符號延伸成 9-bit，透過一顆 Math Block 計算兩組乘積的和。

```text
DOTP 單元 = x0 × w0 + x1 × w1

147 個乘積補 1 個 0 → 148 個乘積
148 ÷ 2 = 74 顆 Math Block / filter
74 × 8 = 592 顆 Math Block
```

```mermaid
flowchart LR
    A[147 個 activation] --> B[補零成 148 項]
    W[8 組 147 個權重] --> C[各組補零成 148 項]
    B --> D[8 組 × 74 個 DOTP]
    C --> D
    D --> E[7 層 Pipeline Adder Tree]
    E --> F[8 個 INT32 結果]
```

一個 DOTP 註冊級與七個加法樹註冊級構成八級資料管線。核心透過 `in_valid` / `out_valid` 對齊結果；單獨 MAC 在連續輸入下的 initiation interval（II）為 1。整合版控制器目前一次處理一個視窗，不能將核心 II=1 當作整個系統的吞吐量。

### 步驟 4：64 個濾波器分成 8 組

| Group | Filter 範圍 |
|---:|---|
| 0 | 0–7 |
| 1 | 8–15 |
| 2 | 16–23 |
| 3 | 24–31 |
| 4 | 32–39 |
| 5 | 40–47 |
| 6 | 48–55 |
| 7 | 56–63 |

每組掃描完整 112×112 輸出座標，一次產生 8 個不同輸出 channel 在相同座標的卷積值。完成一組後讀入下一組權重，重複使用相同運算核心及影像緩衝區。

## Specifications（規格）

| 項目 | 規格 |
|---|---|
| FPGA | PolarFire SoC MPFS250T_ES、FCVG484、STD |
| 處理器 | MSS RISC-V / Linux |
| RTL | SystemVerilog、Verilog |
| Activation / Weight | signed INT8、zero-point = 0 |
| 卷積結果 | signed INT32，不含 BN、ReLU |
| 運算平行度 | 8 個 filter × 147 個乘積 |
| Accelerator clock | 65 MHz（PLL 設定值） |
| FIC0 / FIC2 clock | 125 MHz |
| CPU 控制 | AXI4-Lite，32-bit data，4 KiB aperture |
| 資料傳輸 | AXI4 Master，32-bit address / data，經 FIC2 64-bit bridge |
| 錯誤處理 | AXI RRESP、RLAST、BRESP、位址檢查、STATUS / ERROR_CODE |
| 通知 | Linux 初版使用 polling；RTL IRQ 已有輸出，尚未接 MSS 中斷 |

限制：僅支援固定 Conv1 規格；對稱量化且 padding = 0；實際模型若採非零 zero-point 或不同量化規格，需先轉換資料或修改 RTL。Conv1 bias（若模型有）與量化尺度轉換由軟體處理。目前地址暫存器只支援 32-bit DMA 地址，實際可存取 DDR 範圍須由板測和 Linux Driver 確認。

## Analysis（Breakdown）

| 模組 | 工作內容 | 輸入 | 輸出 |
|---|---|---|---|
| `conv1_axi_lite_regs` | CPU 設定、啟動和狀態查詢 | AXI-Lite、busy/done/error | start、buffer addresses、IRQ |
| `conv_axi_read` | 自主 DDR 讀取 | base address、byte count | 32-bit word、valid/ready |
| `conv_image_bank` | 影像儲存、視窗產生、padding | 32-bit image word、x/y | 147×8-bit window |
| `conv_weight_group_buf` | 儲存單組 8 個濾波器 | 32-bit weight word、group | 8×147×8-bit weights |
| `conv_mac_8x147` | 8 組 147 項內積 | window、weights、valid | 8×32-bit result、valid |
| `conv_axi_write_8` | 將 8 個結果寫回 CHW DDR | 8 個結果、8 個 offset | AXI write、group_done |
| `conv1_integrated_8x147` | 控制讀取、座標、權重組和寫入 | start、3 個 base address | busy、done、error、cycles |
| `conv1_axi_top` | 整合 RTL 頂層 | clock、reset、AXI Slave/Master | AXI 回應、IRQ |

## Design（硬體設計）

### SoC 系統架構

```mermaid
flowchart LR
    subgraph MSS[PolarFire SoC MSS]
        CPU[RISC-V Linux]
        DDR[(DDR)]
    end
    subgraph FAB[FPGA Fabric]
        F0[FIC0 Initiator / Slave 5]
        CTRL[AXI4-Lite Registers]
        FSM[Conv1 Controller]
        RD[AXI4 Read Master]
        IMG[147 Image Banks]
        WGT[8×147 Weight Buffer]
        MAC[8×147 DOTP + Adder Tree]
        WR[AXI4 Write Master]
        F2[FIC2 Bridge / CDC / 32-to-64 bit]
        F0 <--> CTRL
        CTRL <--> FSM
        FSM --> RD
        RD --> IMG
        RD --> WGT
        IMG --> MAC
        WGT --> MAC
        MAC --> WR
        WR -->|完成或錯誤| FSM
        RD <--> F2
        WR --> F2
    end
    CPU <--> F0
    F2 <--> DDR
```

SmartDesign 整合於 `FIC_0_PERIPHERALS` 內，保留 Reference Design 原本的 Mi-V、DMA 與 SRAM。

| SmartDesign 元件 | 功能 |
|---|---|
| `FIC0_INITIATOR` Slave 5 | 控制地址 0x60040000–0x60040FFF，AXI4-Lite 轉換與 CDC |
| `CONV147_ACCEL` | 加速器包裝、reset 同步與 RTL core |
| `CONV147_SIDEBANDS` | 處理 AXI BIF 的額外訊號及控制端 response ID |
| `CONV147_FIC2_BRIDGE` | 32-bit accelerator bus 與 64-bit MSS FIC2 之間的資料寬度／跨時脈域轉換 |
| `MSS_WRAPPER_1:FIC_2_AXI4_TARGET` | FPGA Master 存取 MSS 記憶體的介面 |

整板 Root：`MPFS_ICICLE_KIT_BASE_DESIGN`。加速器使用既有的 65 MHz PLL，FIC2 使用 125 MHz；重用原有 Reference Design 的時脈與 reset 架構。

### 影像緩衝區 `conv_image_bank`

為避免每次卷積重新從 DDR 讀取 147 個像素，將整張影像預載入 FPGA 的 147 個獨立 bank：每個 channel 49 個 bank，每個 bank 深度 1024，資料寬度 8 bit。

```text
Bank ID = channel × 49 + (row mod 7) × 7 + (col mod 7)
Address = floor(row / 7) × 32 + floor(col / 7)
```

任意連續 7×7 視窗會在各 bank 中各取一個像素。RAM 同步讀取後，以列、行循環排序恢復原本的排列順序，再依邊界進行零填補。此做法需要較多獨立 RAM bank，但能平行提供 147 個像素。

### Weight buffer 與 MAC

每組權重大小為 8×147 = 1176 bytes；8 組合計 9408 bytes。權重依 OIHW 順序存放，單組載入後供該組所有 112×112 視窗重複使用。

### AXI4 讀取與寫入

| 介面 | 實作 |
|---|---|
| Read AR | INCR burst 最多 16 beats、單筆 outstanding、不跨 4 KiB |
| Read R | 32 bit × 每 beat，檢查 RRESP 與 RLAST |
| Write AW/W | 每個 INT32 結果單筆寫入，AW/W 可獨立握手，WSTRB = 0xF |
| Write B | 確認 BRESP 後才進入下一個 lane；8 筆完成產生 group_done |

輸出為 CHW 格式，因此同一座標的八個 channel 地址相隔 112×112×4 bytes，不是連續的八個 word。現階段採逐筆寫入以確保功能正確；後續可研究輸出暫存與 burst 合併以降低 DDR 開銷。

### 控制器 FSM

```mermaid
stateDiagram-v2
    [*] --> IDLE
    IDLE --> IMG_START: START 且地址合法
    IDLE --> FAILED: 地址錯誤
    IMG_START --> IMG_WAIT
    IMG_WAIT --> WGT_START: image loaded
    WGT_START --> WGT_WAIT
    WGT_WAIT --> WIN_REQ: weights loaded
    WIN_REQ --> MAC_WAIT: window accepted
    MAC_WAIT --> OFFER: MAC valid
    OFFER --> WRITE_WAIT: writer ready
    WRITE_WAIT --> WIN_REQ: 下一座標
    WRITE_WAIT --> WGT_START: 下一組 filter
    WRITE_WAIT --> IDLE: 最後一組及座標完成 / DONE
    IMG_WAIT --> FAIL_DRAIN: read error
    WGT_WAIT --> FAIL_DRAIN: read error
    FAIL_DRAIN --> FAILED: read drained
    OFFER --> FAILED: write error
    WRITE_WAIT --> FAILED: write error
    FAILED --> IDLE: coordinated reset
```

### CPU / FPGA 操作流程（AOV）

```mermaid
flowchart TD
    A([開始]) --> B[配置 DMA buffer]
    B --> C[寫入輸入與權重]
    C --> D[設定 3 個 DDR base address]
    D --> E[寫入 START]
    E --> F[讀取整張影像與第 0 組權重]
    F --> G[取 7×7×3 視窗]
    G --> H[8×147 DOTP 運算]
    H --> I[將 8 個 INT32 寫回 DDR]
    I --> J{本組座標完成?}
    J -- 否 --> G
    J -- 是 --> K{64 個 filter 完成?}
    K -- 否 --> L[換下一組權重並重設座標]
    L --> G
    K -- 是 --> M[設定 DONE]
    M --> N[Linux 讀取輸出及 cycle count]
    N --> O([結束])
```

### APIs：AXI4-Lite 暫存器

控制介面基底位址：`0x60040000`。下表皆為 byte offset，暫存器寬度 32 bit。

| Offset | Register | 存取 | 功能 |
|---:|---|---|---|
| 0x00 | CONTROL | W | bit 0 START；bit 1 清除 DONE 通知；讀回 0 |
| 0x04 | STATUS | R | bit 0 BUSY；bit 1 DONE；bit 2 ERROR |
| 0x08 | INPUT_ADDR_LO | R/W | 輸入影像 DMA 位址 |
| 0x0C | INPUT_ADDR_HI | R/W | 只接受 0 |
| 0x10 | WEIGHT_ADDR_LO | R/W | 權重 DMA 位址 |
| 0x14 | WEIGHT_ADDR_HI | R/W | 只接受 0 |
| 0x18 | OUTPUT_ADDR_LO | R/W | 輸出結果 DMA 位址 |
| 0x1C | OUTPUT_ADDR_HI | R/W | 只接受 0 |
| 0x20 | CYCLE_COUNT_LO | R | START 至 DONE 的 busy cycles |
| 0x24 | CYCLE_COUNT_HI | R | 固定為 0 |
| 0x28 | ERROR_CODE | R | 1 地址錯誤、2 讀取參數、3 RRESP、4 RLAST、5 BRESP |
| 0x2C | HW_ID | R | 0x08147001 |

BUSY 時不可修改地址或再次 START；錯誤需完成 outstanding transaction 的處理後，透過協調 reset 恢復。未配置的 offset 回 DECERR，違規寫入回 SLVERR。

### Linux Driver API（規劃）

| Method | Input | Output | 功能 |
|---|---|---|---|
| `conv1_open()` | device | device handle | 開啟加速器 |
| `conv1_run()` | image、weights、output buffer | status、cycles | 設定地址、啟動並等待完成 |
| `conv1_get_status()` | device handle | BUSY/DONE/ERROR | 取得硬體狀態 |
| `conv1_close()` | device handle | — | 釋放資源 |

上述為預計提供的軟體介面，尚未宣稱已實作。Driver 須以 Linux DMA API 配置硬體可達的 buffer，處理 cache coherency、DMA 地址映射、timeout 與錯誤回報。不能將一般使用者空間 virtual address 直接寫入硬體暫存器。

## Verification（驗證結果）

### 單元模擬

工具：ModelSim Microsemi Pro 2023.1。

| 測試 | 驗證內容 | 實際結果 |
|---|---|---|
| `tb_mac_8x147` Portable | 13 個 window、104 個 INT32 結果、II=1、valid bubbles | PASS，0 Errors / 0 Warnings |
| `tb_mac_8x147` PolarFire | 實際 MACC_PA primitive 模型，相同測試 | PASS，0 Errors / 0 Warnings |
| `tb_window_8x147` | 6 個座標、邊界 padding、48 個 INT32 結果 | PASS |

MAC 模擬輸出：

```text
# PASS: 13 windows, 104 INT32 outputs, II=1, valid bubbles
# Errors: 0, Warnings: 0
```

Window 測試座標：

```text
# PASS window (0,0), 8 INT32 outputs
# PASS window (2,2), 8 INT32 outputs
# PASS window (111,111), 8 INT32 outputs
# PASS window (0,111), 8 INT32 outputs
# PASS window (111,0), 8 INT32 outputs
# PASS window (55,56), 8 INT32 outputs
# PASS: 6 windows, 48 INT32 outputs
```

### AXI 系統整合模擬

`tb_conv1_axi_top` 模擬 CPU 經 AXI4-Lite 設定三個地址與 START；硬體讀取完整輸入影像與全部 64 個 filter 權重。Small test 只計算每組左上角 2×2 個輸出座標，依 CHW 地址逐筆確認 64×2×2 = 256 個 INT32 結果。

測試使用固定影像／權重資料與依有效 padding 像素數計算的整數參考結果，並以 AXI 記憶體行為模型檢查讀寫地址、讀寫 burst 參數和數值。此測試不等同於完整真實 ImageNet 推論。

| 項目 | 預期 | 實際 |
|---|---:|---:|
| 完整輸入影像 | 150,528 bytes | 150,528 bytes |
| 權重組數 | 8 | 8 |
| DDR 讀取 word 數 | 39,984 | 39,984 |
| INT32 輸出數 | 256 | 256 |
| 輸出數值與地址 | 全部相同 | PASS |
| Cycle count | 由模擬量測 | 197,051 |
| Error / Warning | 0 / 0 | 0 / 0 |

```text
# PASS read complete image, 150528 bytes
# PASS read weight group 0
# PASS group 0, 32/256 verified writes
...
# PASS read weight group 7
# PASS group 7, 256/256 verified writes
# PASS: 39984 DDR read words, 256 verified INT32 writes, cycles=197051
# PASS: AXI slave + read + buffer + MAC + write suite
# Errors: 0, Warnings: 0
```

Full test 預期應完成 802,816 個 INT32 結果比對。完整 PolarFire 系統模型、真實模型量化權重與上板輸出仍待驗證。

### 整板合成與資源使用量（PPA）

整板根模組 `MPFS_ICICLE_KIT_BASE_DESIGN`，報告日期 2026-12-17，Libero 2023.2.0.8 / Synplify Pro T-2022.09M-SP2-1。

Synplify 報告出現 `Mapper successful!`，其後 Compile Netlist Resource Report 記錄如下：

| 資源 | Used | Total | 使用率 |
|---|---:|---:|---:|
| 4LUT | 90,942 | 254,196 | 35.78% |
| DFF | 81,416 | 254,196 | 32.03% |
| Math Block | 592 | 784 | 75.51% |
| LSRAM | 187 | 812 | 23.03% |
| uSRAM | 286 | 2,352 | 12.16% |
| User I/O | 67 | 144 | 46.53% |
| PLL | 2 | 8 | 25.00% |

以上為整個 SoC Fabric 的 Compile Netlist 結果，包含 Reference Design 與新增的加速器，不是單獨 Conv1 的資源報告，也不是最終 P&R 後的量測。592 顆 Math Block 符合理論 74×8 顆 DOTP 的配置。

| 項目 | 結果 |
|---|---|
| 單獨運算 Probe 的 100 MHz SmartTime 測試 | 先前已完成，可作核心設計參考 |
| 整板設定時脈 | 65 MHz，約束週期 15.3846 ns |
| 整板 Synthesis / Compile Netlist | 完成，已有資源報告 |
| 整板 Place and Route / SmartTime WNS、WHS | 待驗證 |
| 功耗 | 待 SmartPower / 板上量測 |

### DDR 記憶體存取分析

| 資料 | 格式 | 元素數 | Bytes | 32-bit AXI word 數 |
|---|---|---:|---:|---:|
| 輸入影像 | INT8 CHW | 150,528 | 150,528 | 37,632 |
| 權重 | INT8 OIHW | 9,408 | 9,408 | 2,352 |
| 輸出結果 | INT32 CHW | 802,816 | 3,211,264 | 802,816 |
| 合計 | — | — | 3,371,200 | 842,800 |

輸入影像預載一次，單組權重亦僅載入一次。表中為演算法要求的有效資料量及 accelerator-side word 數；實際 FIC2 寬度轉換後的 DDR transaction 數、burst overhead 和傳輸效率須另行量測。

### 效能估算

| 項目 | 理論值 |
|---|---:|
| MAC 核心每次接受的有效乘積 | 8×147 = 1,176 |
| 完整 Conv1 的 window-group 數 | 112×112×8 = 100,352 |
| 65 MHz、核心 II=1 的峰值 | 76.44 GMAC/s |
| 理想純核心運算時間下界 | 約 1.54 ms（不含 pipeline 填充與資料搬移） |

目前整合 RTL 逐一等待 window、MAC 和八筆 AXI write response，沒有讓每一拍都輸入新視窗。因此理論峰值不是實際板上 throughput，不能直接宣稱為 Conv1 延遲或加速倍數。

實際比較將使用同一張影像與相同 INT8 權重：

$$T_{FPGA}=\frac{\text{CYCLE\_COUNT}}{65\times10^6}$$

$$Speedup=\frac{T_{CPU}}{T_{FPGA}}$$

另外記錄 Linux Driver 呼叫的端到端時間，並將輸出與軟體 golden model 逐元素比較。

## 執行方式

### 1. ModelSim 模擬

在 Windows PowerShell 執行。路徑依實際安裝位置調整。

單獨 MAC 及舊版 window 驗證：

```powershell
cd D:\ResNet50_8x147_DOTP\sv
& "D:\libero\ModelSimPro\win32acoem\vsim.exe" -c -do "do run.do portable mac; quit -f"
& "D:\libero\ModelSimPro\win32acoem\vsim.exe" -c -do "do run.do pf mac; quit -f"
```

完整 RTL 封裝中的測試：

```powershell
cd D:\ResNet50_8x147_DOTP\AXI_Slave_8x147
& "D:\libero\ModelSimPro\win32acoem\vsim.exe" -c -do "do run_slave.do; quit -f"
& "D:\libero\ModelSimPro\win32acoem\vsim.exe" -c -do "do run_system.do portable small; quit -f"
```

後續測試（尚待取得執行結果）：

```powershell
& "D:\libero\ModelSimPro\win32acoem\vsim.exe" -c -do "do run_system.do pf small; quit -f"
& "D:\libero\ModelSimPro\win32acoem\vsim.exe" -c -do "do run_system.do portable full; quit -f"
```

`portable` 使用行為模型；`pf` 使用 PolarFire 模型庫。需依 `run_system.do` 中的 `pfpath` 確認 library 路徑。正式硬體合成使用 MACC_PA primitive，不定義 `CONV147_PORTABLE`。

### 2. Libero SmartDesign

使用 Icicle Kit Reference Design 建立專案，匯入已驗證的 RTL，設置 FIC0 控制 Slave 與 FIC2 Master Bridge。現有專案已完成接線，不應再次執行已用過的補接腳本。

1. 開啟 `MPFS_ICICLE_RESNET50.prjx`。
2. 確認 `MPFS_ICICLE_KIT_BASE_DESIGN` 為 Root。
3. 在 `FIC_0_PERIPHERALS` 確認加速器、sidebands 和 FIC2 bridge。
4. 在 Constraint Manager 重新 Derive Constraints。
5. 整板使用 derived constraints、`fic_clocks.sdc` 與 `user.sdc`；取消單獨 Probe 的 SDC 關聯。舊的 70 MHz `mivuse` 時脈已註解，由 PLL 衍生約束定義 65 MHz。
6. 執行 Synthesize、Place and Route、Verify Timing。
7. 確認 timing、資源、DRC 與 I/O 設定後再建立 Programming Data。

### 3. Linux 上板驗證（規劃）

1. 透過 Linux Driver 取得可供 FPGA 存取的 DMA buffer。
2. 讀取 `HW_ID`，確認值為 `0x08147001`。
3. 將 image 與 weights 放入 DMA buffer，設定三個 DMA base address。
4. 寫入 START，輪詢 STATUS，遇到 ERROR 或 timeout 立即停止等待並診斷。
5. DONE 後讀取 CYCLE_COUNT，取得 INT32 卷積結果。
6. 比較完整 802,816 個元素，記錄錯誤數、最大誤差及時間。
7. 轉換輸出量化尺度，將資料接回 ResNet50 軟體後半部，檢查最終分類結果。

## 進度

| 項目 | 狀態 |
|---|---|
| Conv1 規格與 8×147 DOTP 設計 | 完成 |
| MAC Portable / PolarFire 模擬 | 完成 |
| Window、padding 測試 | 完成 |
| AXI4 Read / Write、Buffer、AXI-Lite RTL | 完成 |
| AXI Slave + Master 整合 small test | 完成（256 筆比對 PASS） |
| 完整輸出尺寸 RTL 模擬 | 待驗證 |
| Icicle Kit SmartDesign 整合 | 完成 |
| 整板 Synthesis / Compile Netlist | 完成 |
| 整板 P&R / SmartTime | 待驗證 |
| Linux Driver / DMA buffer | 待完成 |
| 實際模型權重與軟體推論整合 | 待完成 |
| 上板數值、時間、加速倍率驗證 | 待完成 |
| PPA（面積、效能、功耗） | 面積已有報告；效能及功耗待量測 |

## 檔案

目前 RTL 與模擬封裝的實際結構如下：

```text
AXI_Slave_8x147/
├── rtl/
│   ├── conv1_axi_top.sv
│   ├── conv1_axi_lite_regs.sv
│   ├── conv1_integrated_8x147.sv
│   ├── conv_axi_read.sv
│   ├── conv_image_bank.sv
│   ├── conv_weight_group_buf.sv
│   ├── conv_mac_8x147.sv
│   └── conv_axi_write_8.sv
├── sim/
│   ├── tb_conv1_axi_lite_regs.sv
│   └── tb_conv1_axi_top.sv
├── run_slave.do
├── run_system.do
└── README.md
```

Libero 工程整合會另外匯入 `c147_board_` 前綴的 RTL 副本，避免與原本 8×49 或 Probe 的模組名稱衝突，並包含 `conv147_board_adapter.v`、`conv147_sidebands.v`。後續可將 Driver、軟體模型、PPA 報告與板測紀錄分別整理至 `driver/`、`model/`、`reports/`、`sw/`；這些目錄目前為建議的 GitHub 整理方式，不代表已存在。

## 參考資料

- ResNet50：He et al., *Deep Residual Learning for Image Recognition*, CVPR 2016。
- Microchip PolarFire SoC Icicle Kit Reference Design：https://github.com/polarfire-soc/icicle-kit-reference-design
- 專案排版參考：https://github.com/shj-F115112128/SOC_Practice/tree/master/Final
- 本專案實測依據：ModelSim Transcript、`synthesis/MPFS_ICICLE_KIT_BASE_DESIGN.srr`、`designer/MPFS_ICICLE_KIT_BASE_DESIGN/MPFS_ICICLE_KIT_BASE_DESIGN_compile_netlist_resources.rpt`。
