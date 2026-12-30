# 期末專案：ResNet50 第一層卷積硬體加速器

本專案使用 PolarFire SoC Icicle Kit，將 ResNet50 的第一層卷積交由 FPGA 運算，其餘網路由 RISC-V Linux 執行，希望透過平行運算減少卷積所需的時間。

## 1. 題目與目標

ResNet50 是一種用於影像辨識的神經網路。本專案選擇加速第一層 7×7 卷積，使用 FPGA 同時計算 8 個濾波器的結果。

| 項目 | 說明 |
|---|---|
| 開發板 | PolarFire SoC Icicle Kit ES |
| 開發工具 | Libero SoC 2023.2 |
| 模擬工具 | ModelSim 2023.1 |
| 硬體語言 | SystemVerilog |
| 加速對象 | ResNet50 Conv1 |
| 運算架構 | 8×147 DOTP |
| 加速器設定時脈 | 60 MHz |

## 2. 演算法

### 第一層卷積

| 項目 | 數值 |
|---|---:|
| 輸入影像 | 3 × 224 × 224 |
| Filter 大小 | 7 × 7 |
| Filter 數量 | 64 |
| Stride | 2 |
| Padding | 3 |
| 輸出大小 | 64 × 112 × 112 |
| 輸入與權重 | INT8 |
| 輸出資料 | INT32 |

RGB 影像有 3 個 Channel，每個 Channel 取出 7×7 個像素，因此每個輸出值需要進行：

```text
3 × 7 × 7 = 147 次乘加運算
```

完整第一層共有 802,816 個輸出值，需要約 1.18 億次乘加運算。

### 8×147 架構

FPGA 一次使用相同的 147 個輸入像素，與 8 組不同的權重進行卷積運算，同時產生 8 個結果。64 個 Filter 分為 8 組，全部算完即完成第一層卷積。

```mermaid
flowchart LR
    A[7×7×3 視窗] --> C[8×147 DOTP]
    B[8 組權重] --> C
    C --> D[8 個 INT32 結果]
```

DOTP 可以將兩組乘積相加，利用 FPGA 內建的 Math Block 減少所需的乘法硬體。本設計使用 592 顆 Math Block。

## 3. 軟硬體分工

| 功能 | 執行位置 |
|---|---|
| 影像前處理與量化 | RISC-V Linux |
| 第一層 7×7 卷積 | FPGA |
| BN、ReLU、Max Pooling | RISC-V Linux |
| ResNet50 其餘運算層 | RISC-V Linux |
| 影像分類結果 | RISC-V Linux |

本專案目前只加速 Conv1，不是將整個 ResNet50 放入 FPGA。

## 4. 系統架構與模組

```mermaid
flowchart LR
    CPU[RISC-V Linux] -->|AXI Slave / FIC0| R[控制暫存器]
    R --> A[卷積加速器]
    DDR[(DDR)] -->|AXI Master Read / FIC2| B[影像與權重 Buffer]
    B --> A
    A -->|AXI Master Write / FIC2| DDR
```

AXI Slave 負責讓 CPU 設定地址、啟動運算及查看狀態；AXI Master 負責讀取 DDR 的影像與權重，並將結果寫回 DDR。

| RTL 模組 | 功能 |
|---|---|
| `conv1_axi_top` | 加速器頂層 |
| `conv1_axi_lite_regs` | 控制暫存器 |
| `conv1_integrated_8x147` | 控制整體運算流程 |
| `conv_axi_read` | 讀取 DDR 資料 |
| `conv_image_bank` | 儲存影像、取得 7×7 視窗 |
| `conv_weight_group_buf` | 儲存 8 組 Filter 權重 |
| `conv_mac_8x147` | 平行卷積乘加運算 |
| `conv_axi_write_8` | 寫回 8 個卷積結果 |

### 運算流程（Flowchart）

```mermaid
flowchart TD
    A([開始]) --> B[CPU 設定資料地址並啟動]
    B --> C[讀取影像與一組權重]
    C --> D[取得 7×7×3 視窗]
    D --> E[計算 8 個卷積結果]
    E --> F[結果寫回 DDR]
    F --> G{本組座標算完?}
    G -- 否 --> D
    G -- 是 --> H{64 個 Filter 算完?}
    H -- 否 --> I[讀取下一組權重]
    I --> D
    H -- 是 --> J[設定 DONE]
    J --> K([結束])
```

### AXI Slave 控制暫存器（API）

控制基底位址：`0x60040000`。以下是主要暫存器。

| Offset | 名稱 | 功能 |
|---|---|---|
| 0x00 | CONTROL | 啟動運算、清除 DONE |
| 0x04 | STATUS | 查看 BUSY、DONE、ERROR |
| 0x08 | INPUT_ADDR | 輸入影像地址 |
| 0x10 | WEIGHT_ADDR | 權重地址 |
| 0x18 | OUTPUT_ADDR | 結果存放地址 |
| 0x20 | CYCLE_COUNT | 記錄運算時脈數 |
| 0x28 | ERROR_CODE | 錯誤代碼 |
| 0x2C | HW_ID | 硬體版本識別 |

## 5. 驗證結果（Verification）

### ModelSim 功能驗證

| 測試項目 | 測試內容 | 結果 |
|---|---|---|
| MAC Portable | 13 個視窗、104 個結果 | PASS |
| MAC PolarFire | 使用實際 Math Block 模型 | PASS |
| Window | 6 個座標、48 個卷積結果 | PASS |
| AXI 整合 | 讀取完整影像與權重、256 個輸出結果比對 | PASS |

AXI 整合測試結果：

```text
PASS: 39984 DDR read words, 256 verified INT32 writes, cycles=197051
PASS: AXI slave + read + buffer + MAC + write suite
Errors: 0, Warnings: 0
```

上述為 ModelSim 小規模測試。後續已完成完整板上測試，真實 ResNet50 INT8 卷積的 802,816 個輸出全部正確。

### Libero 整板合成結果

已完成 SmartDesign 整合及 Synthesis，以下為整板 Compile Netlist Resource Report 的數據。

| 資源 | 使用數量 | 使用率 |
|---|---:|---:|
| LUT | 90,942 | 35.78% |
| DFF | 81,416 | 32.03% |
| Math Block | 592 | 75.51% |
| LSRAM | 187 | 23.03% |
| uSRAM | 286 | 12.16% |

### 效能比較（PPA）

| 項目 | 結果 |
|---|---|
| 純軟體 Conv1 執行時間（C、單核心） | 3749.899 ms |
| FPGA Conv1 執行時間 | 236.857 ms |
| Conv1 加速倍數 | 15.832× |
| 整板設計功耗（SmartPower 估算） | 2348.603 mW |

完整模型推論（ONNX Runtime、單執行緒，各測試五次）：

| 項目 | 平均結果 |
|---|---:|
| CPU ResNet50 | 29763.720 ms |
| FPGA 加速 ResNet50 | 29611.760 ms |
| 節省時間 | 151.960 ms |
| 加速倍數 | 1.005132× |
| 推論時間減少 | 0.5106% |

第一層單獨測試與完整模型使用不同的軟體基準。因為其餘網路仍由 CPU 運算，所以完整模型的加速倍率較小。SmartPower 是工具估算，不是實際板上功耗量測。

![第一層效能比較](images/conv1_performance.webp)

![完整模型效能比較](images/resnet50_performance.webp)

### 上板及時序驗證

- 60 MHz 時序域 Worst Setup Slack：+0.544 ns。
- Setup / Hold：PASS；FlashPro 燒錄：PASS。
- Linux Driver、真實 ResNet50 Conv1：802,816 個輸出皆正確，FAIL = 0。
- 同一張影像的完整模型 Top-1 與 Top-5 分類順序一致（並非整個資料集的準確率測試）。

![FPGA 卷積驗證](images/conv1_verification.webp)

詳細數據見 [README_Verification.md](README_Verification.md)。

## 6. Linux Driver

已完成 Linux Driver（`conv1.ko`）。Application 負責將影像與權重放進 DDR，Driver 負責設定硬體暫存器、啟動 FPGA 並等待 DONE，最後由 Application 讀回結果。

| API | 功能 |
|---|---|
| `CONV1_GET_INFO` | 讀取硬體 ID、狀態及時脈數 |
| `CONV1_RUN` | 啟動卷積並等待完成 |

Driver 使用 `/dev/conv1`、ioctl 與 Polling，未使用中斷。DDR 資料放在板上 Device Tree 預留的 Non-Cached Buffer（`0xC8000000`）。

程式碼：[driver/](driver/)

## 7. 執行方式

在 `AXI_Slave_8x147` 資料夾下，以 ModelSim 執行：

```powershell
& "D:\libero\ModelSimPro\win32acoem\vsim.exe" -c -do "do run_system.do portable small; quit -f"
```

Libero 工程的 Root 為 `MPFS_ICICLE_KIT_BASE_DESIGN`，依序執行 Synthesize、Place and Route 與 Verify Timing。

已完成配置的 Icicle Kit 上，可執行以下指令（先確認 Driver 尚未載入）：

```bash
cd /root
insmod conv1.ko
./test_driver
./test_resnet_conv1
```

完整模型執行方式及 Runtime 設定見 [實際操作](README_Verification.md#8-實際操作)。

## 8. 專案進度

| 項目 | 狀態 |
|---|---|
| 卷積運算核心 | 完成 |
| AXI Master / Slave | 完成 |
| RTL 小規模整合模擬 | 完成 |
| Libero SmartDesign 整合 | 完成 |
| 整板 Synthesis | 完成 |
| 整板 P&R 與時序驗證 | 完成 |
| Linux Driver | 完成 |
| 實際上板與加速測試 | 完成 |
| 真實 ResNet50 完整推論 | 完成 |

## 9. 檔案

| 資料夾 / 檔案 | 功能 |
|---|---|
| [rtl/](rtl/) | RTL API 與設計說明 |
| [rtl/source/](rtl/source/) | Libero 中使用的 10 個 HDL 原始檔 |
| [driver/](driver/) | Linux Driver、ioctl 定義與 Makefile |
| [test/](test/) | FPGA、CPU、Driver、真實模型及效能測試程式 |
| [software/](software/) | 模型分割、INT8 量化、CPU/FPGA 推論程式 |
| [README_Verification.md](README_Verification.md) | 完整板測、PPA 與執行紀錄 |
| [images/](images/) | 實際測試截圖 |

### 程式碼說明

RTL 原始檔取自本專案 Libero 工程。Driver、測試與軟體為依先前成功板測的流程整理的可重現版本，並非從板子逐字取回的原檔；本次整理後尚未重新上板測試。上方的實測數據是先前已完成的板測紀錄。

本資料夾不包含整個 Libero Reference Design、Linux Kernel、ONNX Runtime 函式庫、模型或影像資料。重新編譯及測試前需先準備這些原有環境，並確認 DDR 預留區域、硬體版本及暫存器地址相符。測試應單獨執行，勿同時操作同一個 DDR Buffer。

## 參考資料

- [PolarFire SoC Icicle Kit Reference Design](https://github.com/polarfire-soc/icicle-kit-reference-design)
- ResNet50：Deep Residual Learning for Image Recognition，2016。
