# 期末專案：ResNet50 第一層卷積硬體加速器

實作及驗證紀錄：2026/12/30～2026/12/31。

使用 PolarFire SoC Icicle Kit ES（MPFS250T_ES），將 ResNet50-v2 第一層 7 × 7 卷積交給 FPGA，其餘網路由 RISC-V CPU 搭配 ONNX Runtime 執行。硬體採用 8 × 147 DOTP 平行運算架構，輸入與權重為 INT8，結果為 INT32。

| 名詞 | 說明 |
| --- | --- |
| Conv1 | ResNet50 的第一層卷積 |
| Filter | 一組卷積權重；本專案共有 64 組 |
| Channel | 影像或特徵圖的通道 |
| MAC | 將輸入與權重相乘，再累加 |
| DOTP | 將多個乘積加總的運算 |
| INT8 / INT32 | 8 位元 / 32 位元有號整數 |
| Scale | 量化時使用的比例，用於將 INT32 結果還原為 FP32 |

| 專案成果 | 結果 |
| --- | --- |
| Conv1 正確性 | 802,816 個 INT32 結果全部一致 |
| Conv1 加速倍率 | 15.832 倍（CPU 單核心 C 程式與 FPGA 比較） |
| 完整 ResNet50 | CPU 平均 29,763.720 ms；FPGA 加速版 29,611.760 ms |
| 分類結果 | 同一張影像 Top-1、Top-5 順序相同 |
| 工作時脈 | 60 MHz，Setup / Hold PASS |

**目錄**： [1 規格](#1-規格specifications) ｜ [2 分析](#2-分析analysis) ｜ [3 設計](#3-設計design) ｜ [4 程式碼](#4-程式碼code) ｜ [5 驗證](#5-驗證verification) ｜ [參考資料](#參考資料)

## 1. 規格（Specifications）

### 1.1 問題定義

ResNet50 是影像分類的神經網路。第一層卷積需對每個輸出位置進行 147 項乘積加總，共產生 64 張 112 × 112 的特徵圖。本專案透過 FPGA 同時運算 8 個 Filter，減少第一層卷積的運算時間。

| 項目 | 規格 |
| --- | --- |
| 開發板 | PolarFire SoC Icicle Kit ES |
| 開發環境 | Libero SoC 2023.2.0.8、ModelSim Microsemi Pro 2023.1 |
| Linux | 6.1.74-linux4microchip+fpga-2024.02 |
| 模型 | resnet50-v2-7.onnx |
| 推論工具 | ONNX Runtime 1.32.0（RISC-V 64-bit） |
| Input | 3 × 224 × 224 |
| Weight | 64 × 3 × 7 × 7 |
| Kernel | 7 × 7 |
| Stride | 2 |
| Padding | 3（補 0） |
| Output | 64 × 112 × 112 |
| 運算架構 | 8 × 147 |
| 輸入、權重 | Signed INT8 |
| 輸出 | Signed INT32 |

### 1.2 功能與效能規格

| 編號 | 項目 | 規格 |
| --- | --- | --- |
| F1 | 卷積 | 完成第一層 64 個 Filter 的卷積 |
| F2 | AXI Master | 從 DDR 讀取影像、權重，寫回卷積結果 |
| F3 | AXI Slave | CPU 設定地址、啟動運算、讀取狀態 |
| F4 | Linux Driver | 透過 /dev/conv1 控制加速器 |
| F5 | 模型整合 | FPGA 執行 Conv1，其餘網路由 CPU 執行 |
| P1 | 正確性 | INT32 輸出與 CPU 參考值相同 |
| P2 | 效能 | 比較純 CPU 與 FPGA 的運算時間 |
| P3 | 時脈 | 60 MHz，Setup / Hold 通過 |

### 1.3 介面

| 介面 | 規格 |
| --- | --- |
| AXI4-Lite Slave | 32-bit，控制基底地址 `0x60040000` |
| AXI4 Master | 32-bit DDR 讀取與寫入 |
| Linux Driver | `/dev/conv1`，ioctl、Polling |
| FPGA 時脈 | 60 MHz（週期約 16.667 ns） |

目前 Driver 不使用中斷，透過 Polling 等待 DONE。加速範圍只有 Conv1，並非整個 ResNet50。

## 2. 分析（Analysis）

### 2.1 運算量、Profiling 與軟硬體分工

每個 Filter 的大小為 3 × 7 × 7 = 147。64 個 Filter、每個 Filter 共有 112 × 112 個輸出位置，合計 802,816 個輸出，需要約 1.18 億次 MAC 運算（含補零位置）。

| 項目 | 數量 |
| --- | ---: |
| 每個視窗的像素數 | 147 |
| 同時計算的 Filter 數 | 8 |
| 每組權重大小 | 1,176 Bytes |
| Filter 批數 | 8 |
| 每批輸出位置 | 12,544 |
| 總輸出數量 | 802,816 |

**Profiling：第一層卷積**

| 執行方式 | 運算時間 |
| --- | ---: |
| CPU（單核心 C，GCC -O2） | 3,749.899 ms |
| FPGA（8 × 147） | 236.857 ms |
| 加速倍率 | **15.832 倍** |

**Profiling：完整 ResNet50（五次平均）**

| 執行方式 | 推論時間 |
| --- | ---: |
| CPU FP32（ONNX Runtime） | 29,763.720 ms |
| FPGA Conv1 + CPU 其餘網路 | 29,611.760 ms |
| 減少時間 | 151.960 ms |

兩個測試使用不同的軟體基準，因此 15.832 倍只代表單獨 Conv1 的比較，不能直接當成完整 ResNet50 的加速倍率。未另外量測各軟體層的執行時間。

**軟硬體分工**

| 步驟 | 執行者 | 做法 | 分工理由 |
| --- | --- | --- | --- |
| 影像前處理 | CPU | 準備輸入影像 | 由軟體處理較方便 |
| Conv1 前的 BN | CPU | 執行 prefix ONNX | 保留原本模型的前段 |
| INT8 量化 | CPU | 將輸入及權重轉成 INT8 | 符合 FPGA 的資料格式 |
| 第一層卷積 | FPGA | 8 個 Filter 平行運算 | 大量重複乘加，適合平行處理 |
| INT32 反量化 | CPU | 還原為 FP32 | 交給原本的 ONNX 網路 |
| 其餘網路 | CPU | 執行 suffix ONNX | 本專案只實作第一層卷積 |
| Softmax、Top-5 | CPU | 輸出分類結果 | 使用軟體取得分類排名 |

### 2.2 Breakdown

```mermaid
flowchart TD
    A[ResNet50 Conv1] --> B[開發平台]
    A --> C[Application]
    A --> D[Linux Driver]
    A --> E[FPGA]
    B --> B1[Icicle Kit]
    B --> B2[RISC-V CPU]
    B --> B3[DDR]
    C --> C1[prepare_conv1.py]
    C --> C2[resnet50_app.cpp]
    C --> C3[ONNX Runtime]
    D --> D1[conv1.c]
    D --> D2[conv1_ioctl.h]
    D --> D3[conv1.ko]
    E --> E1[AXI Slave]
    E --> E2[AXI Master]
    E --> E3[Conv1 Accelerator]
```

<details>
<summary>Conv1 Accelerator 內部的 Breakdown</summary>

```mermaid
flowchart TD
    A[CONV147_ACCEL] --> B[conv147_board_adapter]
    A --> C[conv147_sidebands]
    B --> D[c147_board_conv1_axi_top]
    D --> E[c147_board_conv1_axi_lite_regs]
    D --> F[c147_board_conv1_integrated_8x147]
    F --> G[c147_board_conv_axi_read]
    F --> H[c147_board_conv_image_bank]
    F --> I[c147_board_conv_weight_group_buf]
    F --> J[c147_board_conv_mac_8x147]
    F --> K[c147_board_conv_axi_write_8]
    J --> L[c147_board_conv147_dotp_pair]
```

DOTP Pair 是 MAC 檔案內的子模組，不是額外的 HDL 檔案。上圖依模組階層拆分，箭頭代表包含關係，而不是資料流。

</details>

### 2.3 演算法

| 步驟 | 計算 | 說明 |
| --- | --- | --- |
| 1. 量化 | FP32 → INT8 | 輸入使用一組 Scale，權重每個 Filter 使用一組 Scale |
| 2. Padding | 影像外補 0 | 讓邊界也能取 7 × 7 視窗 |
| 3. Window | 3 × 7 × 7 | 取得 147 個輸入值 |
| 4. DOTP | 147 項乘積加總 | 8 組權重同時使用相同視窗 |
| 5. Write Back | INT32 × 8 | 將結果寫到對應的 Channel 地址 |
| 6. 反量化 | INT32 → FP32 | 乘上輸入及對應 Filter 的 Scale |

每個 Filter 的 147 項乘積補成 148 項（最後一項為 0），使用 74 個 DOTP Pair，再透過加法樹加總。8 個 Filter 合計使用 592 個 DOTP Pair，Libero 報告顯示使用 592 顆 Math Block。

## 3. 設計（Design）

### 3.1 方塊圖

```mermaid
flowchart LR
    CPU[RISC-V CPU] --> DRV[Linux Driver]
    DRV -->|設定地址與 START| REG[AXI Slave]
    CPU -->|準備影像與權重| DDR[(DDR)]
    REG --> CORE[Conv1 Accelerator]
    DDR -->|AXI Master Read| CORE
    CORE -->|AXI Master Write| DDR
    DDR -->|讀回結果| CPU
```

<details>
<summary>Conv1 Accelerator 內部方塊圖</summary>

```mermaid
flowchart LR
    R[c147_board_conv1_axi_lite_regs] --> C[c147_board_conv1_integrated_8x147]
    C --> RD[c147_board_conv_axi_read]
    DDR[(DDR)] --> RD
    RD --> I[c147_board_conv_image_bank]
    RD --> W[c147_board_conv_weight_group_buf]
    I -->|147 個 INT8| M[c147_board_conv_mac_8x147]
    W -->|8 組權重| M
    M -->|8 個 INT32| WR[c147_board_conv_axi_write_8]
    WR --> DDR
```

| HDL 模組 | 功能 |
| --- | --- |
| `conv147_board_adapter.v` | 連接開發板與加速器，處理時脈、Reset 與介面 |
| `conv147_sidebands.v` | 處理回應 ID 等輔助訊號 |
| `c147_board_conv1_axi_top.sv` | 加速器頂層 |
| `c147_board_conv1_axi_lite_regs.sv` | 控制暫存器 |
| `c147_board_conv1_integrated_8x147.sv` | 控制卷積流程 |
| `c147_board_conv_axi_read.sv` | 從 DDR 讀取影像、權重 |
| `c147_board_conv_image_bank.sv` | 儲存完整影像，取得 147 個視窗值 |
| `c147_board_conv_weight_group_buf.sv` | 儲存 8 組 Filter 權重 |
| `c147_board_conv_mac_8x147.sv` | 同時計算 8 個卷積結果 |
| `c147_board_conv_axi_write_8.sv` | 將 8 個 INT32 結果寫回 DDR |

</details>

### 3.2 FSM

系統由 Application 啟動 Driver，硬體運算完成後回傳 DONE。

```mermaid
flowchart TD
    A([開始]) --> B[準備影像與權重]
    B --> C[Driver 啟動 FPGA]
    C --> D[等待 DONE]
    D --> E{ERROR?}
    E -- 否 --> F[讀回結果]
    E -- 是 --> H[回報錯誤]
    F --> G([結束])
    H --> G
```

<details>
<summary>Conv1 Accelerator 內部 FSM</summary>

```mermaid
stateDiagram-v2
    [*] --> IDLE
    IDLE --> IMG_START: START
    IMG_START --> IMG_WAIT
    IMG_WAIT --> WGT_START: 影像讀取完成
    WGT_START --> WGT_WAIT
    WGT_WAIT --> WIN_REQ: 權重讀取完成
    WIN_REQ --> MAC_WAIT: 視窗接受
    MAC_WAIT --> OFFER: MAC 結果有效
    OFFER --> WRITE_WAIT: 寫入器接受
    WRITE_WAIT --> WIN_REQ: 下一個位置
    WRITE_WAIT --> WGT_START: 下一批 Filter
    WRITE_WAIT --> IDLE: 全部寫完且 DONE
    IMG_WAIT --> FAIL_DRAIN: 讀取錯誤
    WGT_WAIT --> FAIL_DRAIN: 讀取錯誤
    FAIL_DRAIN --> FAILED: 讀取停止
    OFFER --> FAILED: 寫入錯誤
    WRITE_WAIT --> FAILED: 寫入錯誤
    FAILED --> IDLE: 協調 Reset
```

正常運算會依序處理影像、權重、視窗和寫入，完成 8 批後回到 IDLE 並設定 DONE。圖中省略無效地址等細部錯誤轉移。

</details>

### 3.3 Timespec

以下為真實 ResNet50 Conv1 板測的整體時序示意，起點與各模組內部動作位置不是量測波形。

```mermaid
sequenceDiagram
    participant CPU as Application
    participant D as Linux Driver
    participant F as FPGA
    participant M as DDR
    CPU->>M: 寫入影像與權重
    CPU->>D: CONV1_RUN
    D->>F: START
    F->>M: 讀取影像與權重
    M-->>F: 資料
    Note over F: 視窗擷取、MAC、寫回
    F->>M: 寫入 INT32 結果
    F-->>D: DONE（Polling 讀取）
    D-->>CPU: 回傳狀態
    CPU->>M: 讀回結果
```

| 項目 | 實測 |
| --- | ---: |
| 時脈 | 60 MHz |
| 真實 Conv1 Cycle Count | 14,212,346 clk |
| 真實 Conv1 Hardware Time | 236.872 ms |
| Driver 測試 Hardware Time | 236.866 ms |
| Driver 測試 Elapsed Time | 237.178 ms |

Driver 與真實模型的數據來自不同測試。各子模組延遲未獨立量測，不填入推測值。

### 3.4 AOV

AOV 表示運算相依關係，不畫迴圈。每個節點為一項工作。

```mermaid
flowchart TD
    A[Input Image] --> B[Prefix ONNX]
    B --> C[INT8 Quantization]
    W[INT8 Weight] --> D[FPGA Conv1]
    C --> D
    D --> E[FP32 Dequantization]
    E --> F[Suffix ONNX]
    F --> G[Softmax]
    G --> H[Top-5]
```

<details>
<summary>Conv1 Accelerator 內部的 AOV</summary>

```mermaid
flowchart TD
    A[設定地址及 START] --> B[讀取完整影像]
    A --> C[讀取一批權重]
    B --> D[儲存影像]
    D --> E[取得視窗]
    C --> F[儲存權重]
    E --> G[8 × 147 MAC]
    F --> G
    G --> H[寫回 8 個結果]
    H --> I[完成全部 8 批運算]
    I --> J[DONE]
```

此圖表示資料相依性，不代表影像與權重必須同時從 DDR 讀取；實際設計共用 Reader，依 FSM 順序讀取。8 批與各座標的重複運算由 FSM 負責。

</details>

### 3.5 暫存器

Base Address：`0x60040000`

| Offset | 名稱 | 存取 | 說明 |
| --- | --- | --- | --- |
| 0x00 | CONTROL | W | bit 0：START；bit 1：清除 DONE |
| 0x04 | STATUS | R | bit 0：BUSY；bit 1：DONE；bit 2：ERROR |
| 0x08 | INPUT_ADDR | R/W | 輸入影像存放地址 |
| 0x0C | INPUT_ADDR_HI | R/W | 只接受 0 |
| 0x10 | WEIGHT_ADDR | R/W | 權重存放地址 |
| 0x14 | WEIGHT_ADDR_HI | R/W | 只接受 0 |
| 0x18 | OUTPUT_ADDR | R/W | 輸出資料存放地址 |
| 0x1C | OUTPUT_ADDR_HI | R/W | 只接受 0 |
| 0x20 | CYCLE_COUNT | R | 記錄硬體運算時脈數 |
| 0x24 | CYCLE_COUNT_HI | R | 固定為 0 |
| 0x28 | ERROR_CODE | R | 回報錯誤代碼 |
| 0x2C | HW_ID | R | `0x08147001` |

### 3.6 軟體介面

Linux Driver 提供 `/dev/conv1`。Application 使用預留 DDR 空間準備資料，再透過 ioctl 啟動硬體。Driver 使用 Polling 等待 DONE 或 ERROR。

| API | 說明 |
| --- | --- |
| CONV1_GET_INFO | 讀取 HW_ID、STATUS、CYCLE_COUNT、ERROR_CODE |
| CONV1_RUN | 設定固定 DDR 地址、啟動運算並等待完成 |

| 資料 | DDR 位址 | 大小 |
| --- | --- | ---: |
| Input | `0xC8000000` | 150,528 Bytes |
| Weight | `0xC8040000` | 9,408 Bytes |
| Output | `0xC8080000` | 3,211,264 Bytes |

以上地址位於板上 Device Tree 已預留的 32 MiB Non-Cached Buffer。本專案使用其中 4 MiB；不得任意更改地址或讓多個測試同時使用同一區域。

Driver 以 `readl()` / `writel()` 存取控制暫存器，並使用 Polling 等待完成。地址暫存器內存的是資料位置，而非影像或權重本身。

Driver 使用 WSL 與 RISC-V 交叉編譯器，搭配板上相同版本的 Linux Kernel 設定進行編譯，產生 `conv1.ko`。

## 4. 程式碼（Code）

| 資料夾 / 檔案 | 內容 |
| --- | --- |
| `rtl/` | RTL 設計、API 說明 |
| `driver/` | Linux Driver、ioctl header、Makefile |
| `test/` | FPGA、CPU、Driver、真實模型與效能測試 |
| `software/` | 模型分割、量化、CPU / FPGA 推論 |
| `images/` | 板測截圖 |

**模型與測試資料檔案**

| 檔名 | 用途 |
| --- | --- |
| `prepare_conv1.py` | 模型分割、量化及產生 CPU 參考值 |
| `resnet50_normalized.onnx` | 完整 FP32 模型 |
| `resnet50_prefix.onnx` | Conv1 前的 Batch Normalization |
| `resnet50_suffix.onnx` | Conv1 後剩餘的模型 |
| `resnet50.input.f32` | 模型輸入影像資料 |
| `conv1_input.i8` | Conv1 INT8 輸入 |
| `conv1_weight.i8` | INT8 權重 |
| `conv1_expected.i32` | CPU INT32 參考值 |
| `conv1_actual.i32` | FPGA INT32 結果 |
| `conv1_scale.f32` | 反量化比例 |
| `conv1_weight_scale.f32` | 64 個 Filter 的量化比例 |
| `resnet50_app.cpp` | CPU / FPGA 完整推論 |
| `compare_resnet.py` | 比對完整模型分類結果 |

上表為專案整理方式；尚未上傳的原始程式資料夾仍需補到 GitHub。Driver、test 及 software 如採用後續整理版，需再上板確認；本文數據為原先成功板測的程式結果。

<details>
<summary>模擬、Libero、Linux、ResNet50 的執行指令</summary>

**ModelSim（在原 AXI_Slave_8x147 工程資料夾）**

```powershell
& "D:/libero/ModelSimPro/win32acoem/vsim.exe" -c -do "do run_system.do portable small; quit -f"
```

**Libero**

將 Root 設為 `MPFS_ICICLE_KIT_BASE_DESIGN`，依序執行 Synthesis、Place and Route、Verify Timing，最後使用 FlashPro 燒錄。

**Icicle Kit Linux（已配置保留 DDR、Driver、模型及 Runtime）**

```bash
cd /root
# 尚未載入模組時執行
insmod conv1.ko
./test_driver
./test_resnet_conv1
```

純 CPU 與 FPGA 加速版：

```bash
/root/resnet_runtime/ld-linux-riscv64-lp64d.so.1 \
    --library-path /root/resnet_runtime:/root \
    ./resnet50_app cpu

/root/resnet_runtime/ld-linux-riscv64-lp64d.so.1 \
    --library-path /root/resnet_runtime:/root \
    ./resnet50_app fpga

./benchmark_resnet.sh
```

使用獨立的 RISC-V Runtime 函式庫，避免覆蓋 Linux 原有 GLIBC 和 libstdc++。

</details>

## 5. 驗證（Verification）

### 5.1 規格對照

| 規格 | 驗證方法 | 量測值 / 結果 | 判定 |
| --- | --- | --- | --- |
| F1、P1 卷積正確性 | 真實模型與 CPU INT32 參考結果比較 | 802,816 PASS、0 FAIL | PASS |
| F2 AXI Master | DDR 整合模擬與上板 | 256 筆模擬寫入正確，完整板測成功 | PASS |
| F3 AXI Slave | 板上暫存器讀寫 | HW_ID = 0x08147001；三個地址讀寫成功 | PASS |
| F4 Linux Driver | test_driver | 802,816 PASS、0 FAIL | PASS |
| F5 模型整合 | 完整推論比較 | 同一張影像 Top-5 順序一致 | PASS |
| P2 效能 | 單獨 Conv1 比較 | 15.832 倍 | PASS |
| P3 時脈 | SmartTime | 60 MHz 時脈域 Worst Setup Slack +0.544 ns | PASS |

### 5.2 模擬

| 測試項目 | 測試內容 | 結果 |
| --- | --- | --- |
| MAC Portable | 13 個視窗，104 個 INT32 結果 | PASS |
| MAC PolarFire | 原生 Math Block 模型 | PASS |
| Window | 6 個座標，48 個 INT32 結果 | PASS |
| AXI 整合 | 完整影像與 8 批權重，256 個寫入結果 | PASS |

```text
PASS: 39984 DDR read words, 256 verified INT32 writes, cycles=197051
PASS: AXI slave + read + buffer + MAC + write suite
Errors: 0, Warnings: 0
```

### 5.3 上板結果

#### 5.3.1 AXI 與 DDR 測試

| 項目 | 讀回結果 | 判定 |
| --- | --- | --- |
| HW_ID | `0x08147001` | PASS |
| INPUT_ADDR | `0x12345678` | PASS |
| WEIGHT_ADDR | `0x23456780` | PASS |
| OUTPUT_ADDR | `0x34567890` | PASS |

地址讀寫測試使用測試值，實際啟動運算時則使用 3.6 的保留 DDR 地址。最初以 Python 讀取 HW_ID 得到 `0x00000001`，改用 C 的 `volatile uint32_t` 進行 32-bit MMIO 讀取後，取得正確硬體 ID。

#### 5.3.2 第一層卷積、Driver 與真實模型

| 項目 | Cycle Count | Hardware Time | PASS / FAIL |
| --- | ---: | ---: | ---: |
| 第一層卷積 | 14,211,403 | 236.857 ms | 802,816 / 0 |
| Linux Driver | 14,211,938 | 236.866 ms | 802,816 / 0 |
| 真實 ResNet50 Conv1 | 14,212,346 | 236.872 ms | 802,816 / 0 |

![第一層卷積驗證](images/conv1_verification.webp)

第一層初次板測使用像素值 1 與不同 Filter 權重。Driver 測試讀回 `STATUS = 0x00000002`（DONE），Driver Elapsed Time 為 237.178 ms。

<details>
<summary>真實 ResNet50 Conv1 測試紀錄</summary>

```text
ResNet50 data loaded
HW_ID = 0x08147001
DDR data ready
Start ResNet50 Conv1...
Convolution DONE
CYCLE_COUNT = 14212346
Hardware time = 236.872 ms

===== REAL RESNET50 TEST =====
PASS: 802816
FAIL: 0
TOTAL: 802816
ALL RESNET50 TESTS PASSED
Output save: PASS
```

</details>

#### 5.3.3 完整 ResNet50 Top-5 比較

| 排名 | Class ID | CPU FP32 | FPGA 加速版 |
| --- | ---: | ---: | ---: |
| 1 | 283 | 64.741934% | 65.906524% |
| 2 | 281 | 9.966092% | 9.946849% |
| 3 | 282 | 8.306185% | 8.077381% |
| 4 | 285 | 2.407002% | 2.138015% |
| 5 | 588 | 0.845560% | 0.845273% |

Top-1 與 Top-5 順序相同，分類分數因 INT8 量化稍有差異。此為單張影像的一致性測試，不代表整個 ImageNet 資料集的準確率。

### 5.4 功耗、效能、面積（PPA）

**效能：第一層卷積**

| CPU（單核心 C） | FPGA | 加速倍率 |
| ---: | ---: | ---: |
| 3,749.899 ms | 236.857 ms | 15.832 倍 |

![CPU 與 FPGA 第一層效能比較](images/conv1_performance.webp)

**效能：完整 ResNet50**

| 測試 | CPU（ms） | FPGA 加速版（ms） |
| --- | ---: | ---: |
| 1 | 29767.8 | 29615.6 |
| 2 | 29757.2 | 29610.9 |
| 3 | 29761.3 | 29612.0 |
| 4 | 29762.0 | 29613.0 |
| 5 | 29770.3 | 29607.3 |
| 平均 | **29763.720** | **29611.760** |

| 項目 | 數值 |
| --- | ---: |
| 平均節省時間 | 151.960 ms |
| 完整模型加速倍率 | 1.005132 倍 |
| 推論時間減少 | 0.5106% |

![完整 ResNet50 五次效能比較](images/resnet50_performance.webp)

完整模型在同一塊 Icicle Kit 使用 ONNX Runtime 單執行緒，交替測試 CPU 與 FPGA 版本各五次。FPGA 版本計時包含量化、DDR 存取、Driver 控制、反量化及後續 CPU 運算；不包含模型載入及最後 Softmax。由於其他各層仍由 CPU 運算，因此整體推論改善較小。

**面積（Area）**

資料來源：Libero Compile Netlist Resource Report，整個 MPFS_ICICLE_KIT_BASE_DESIGN。

| 資源 | 使用量 | 可用量 | 使用率 |
| --- | ---: | ---: | ---: |
| 4LUT | 90,942 | 254,196 | 35.78% |
| DFF | 81,416 | 254,196 | 32.03% |
| Math Block | 592 | 784 | 75.51% |
| LSRAM | 187 | 812 | 23.03% |
| uSRAM | 286 | 2,352 | 12.16% |

加速器 CONV147_ACCEL 階層（含介面）使用 4LUT 45,086、DFF 49,408、Math Block 592、LSRAM 98、uSRAM 0。

**功耗（Power）**

資料來源：SmartPower Power Report（2026/12/31 01:28，Typical / Active）。

| 項目 | 功耗（mW） | 占比 |
| --- | ---: | ---: |
| Static Power | 419.323 | 17.9% |
| Dynamic Power | 1,929.279 | 82.1% |
| Total Power | **2,348.603** | 100% |

約 2.349 W，為整個 FPGA SoC 設計的工具估算值，不是實際板上功耗或單獨加速器功耗。尚未進行實測。

**時序驗證（SmartTime）**

原本 65 MHz 時，AXI Reader 至 Weight Buffer 的路徑發生 Setup Timing Violation。將 PF_CCC_C1 輸出調為 60 MHz，重新產生 Derived Constraints 並執行 Synthesis、Place and Route 及 Verify Timing，成功通過時序並燒錄。

| 項目 | 結果 |
| --- | --- |
| 原本 65 MHz | Worst Slack -0.734 ns，FAIL |
| 調整時脈 | 60 MHz |
| 60 MHz 時脈域 Worst Setup Slack | +0.544 ns |
| Setup / Hold（Multi Corner） | PASS / PASS |
| Timing Constraint Coverage | 99.65% |
| FlashPro PROGRAM | PASS |

### 5.5 結論

本專案已完成 AXI Master / Slave、RTL Modules、Linux Driver、FPGA 上板及真實 ResNet50 模型整合。Conv1 的 802,816 個 INT32 輸出與 CPU 參考值全部相同；同一張影像完整推論的 Top-5 順序一致。單獨 Conv1 加速 15.832 倍，完整模型加速 1.005132 倍。

後續可進行更多影像測試、各層推論時間分析及板上實際功耗量測。

## 參考資料

- [PolarFire SoC Icicle Kit Reference Design](https://github.com/polarfire-soc/icicle-kit-reference-design)
- K. He et al., *Deep Residual Learning for Image Recognition*, 2016.
- [ONNX Runtime](https://github.com/microsoft/onnxruntime)
