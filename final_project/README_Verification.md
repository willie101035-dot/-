# ResNet50 第一層 FPGA 硬體加速 — 實作與驗證紀錄

日期：2026/12/30～2026/12/31

## 1. 專案目標

使用 PolarFire SoC Icicle Kit 實作 ResNet50 的第一層卷積硬體加速器。第一層由 FPGA 運算，其餘網路由 RISC-V CPU 搭配 ONNX Runtime 執行，並比較軟硬體的運算結果及執行時間。

| 項目 | 規格 |
| --- | --- |
| 開發板 | PolarFire SoC Icicle Kit ES（MPFS250T_ES） |
| 設計工具 | Libero SoC 2023.2.0.8 |
| 加速器時脈 | 60 MHz |
| MAC 架構 | 8 × 147 |
| Input | 3 × 224 × 224 |
| Weight | 64 × 3 × 7 × 7 |
| Stride / Padding | 2 / 3 |
| Output | 64 × 112 × 112 |
| 輸入及權重 / 輸出 | INT8 / INT32 |
| Linux Kernel | 6.1.74-linux4microchip+fpga-2024.02 |
| ONNX Runtime | 1.32.0（RISC-V 64-bit） |
| 模型 | resnet50-v2-7.onnx |

## 2. 時序驗證與燒錄

原本在 65 MHz 時，AXI 讀取介面至 Weight Buffer 的路徑發生 Setup Timing Violation，Worst Slack 為 -0.734 ns。

調整 PF_CCC_C1 的輸出為 60 MHz，並重新產生 Derived Constraints，執行 Synthesis、Place and Route、Verify Timing，最後成功燒錄至 Icicle Kit。

| 項目 | 結果 |
| --- | --- |
| 時脈週期 | 16.667 ns |
| 60 MHz 時脈域 Worst Setup Slack | +0.544 ns |
| Setup / Hold Timing（Multi Corner） | PASS / PASS |
| Timing Constraint Coverage | 99.65% |
| FlashPro PROGRAM | PASS |

## 3. AXI 與 DDR 驗證

CPU 透過 AXI Slave 設定控制暫存器，FPGA 透過 AXI Master 從 DDR 取得影像與權重，並將卷積結果寫回 DDR。

### 控制暫存器

Base Address：`0x60040000`

| Offset | 名稱 | 功能 |
| --- | --- | --- |
| 0x00 | CONTROL | 啟動運算、清除 DONE |
| 0x04 | STATUS | BUSY、DONE、ERROR |
| 0x08 | INPUT_ADDR | 影像存放地址 |
| 0x10 | WEIGHT_ADDR | 權重存放地址 |
| 0x18 | OUTPUT_ADDR | 輸出存放地址 |
| 0x20 | CYCLE_COUNT | 記錄運算時脈數 |
| 0x28 | ERROR_CODE | 錯誤代碼 |
| 0x2C | HW_ID | 硬體版本識別 |

板測 HW_ID = `0x08147001`，三個地址暫存器讀寫測試皆 PASS。

一開始 Python 讀取 HW_ID 得到 `0x00000001`，改用 C 語言的 `volatile uint32_t` 進行 32-bit MMIO 讀取後，成功取得正確值。

### DDR 記憶體配置

使用 Linux Device Tree 預留的 Non-Cached Buffer（`0xC8000000`，32 MiB），本專案固定使用其中 4 MiB 範圍。

| 資料 | 地址 | 大小 |
| --- | --- | ---: |
| Image | 0xC8000000 | 150,528 Bytes |
| Weight | 0xC8040000 | 9,408 Bytes |
| Output | 0xC8080000 | 3,211,264 Bytes |

初次完整卷積測試使用像素值 1、不同 Filter 權重，全部 802,816 個輸出結果皆正確，運算時間為 236.857 ms。

## 4. Linux Driver

建立 Character Device Driver（`conv1.ko`），提供 `/dev/conv1` 介面，Application 使用 ioctl 操作 FPGA。

| API / 方法 | 功能 |
| --- | --- |
| CONV1_GET_INFO | 讀取 HW_ID、STATUS、CYCLE_COUNT、ERROR_CODE |
| CONV1_RUN | 設定固定 DDR 地址、啟動運算並等待完成 |
| readl / writel | 存取 AXI 控制暫存器 |
| Polling | 等待 DONE 或 ERROR |

```mermaid
flowchart TD
    A[Application] --> B["/dev/conv1"]
    B --> C[conv1.ko]
    C --> D[AXI Slave]
    D --> E[conv1_integrated_8x147]
    E --> F[conv_axi_read]
    F --> G[conv_image_bank]
    F --> H[conv_weight_group_buf]
    G --> I[conv_mac_8x147]
    H --> I
    I --> J[conv_axi_write_8]
    J --> K[DDR Output]
```

使用 WSL 及 RISC-V 交叉編譯器，搭配與板子相符的 Kernel 原始碼及設定編譯 Driver。

```bash
insmod /root/conv1.ko
./test_driver
```

| Driver 板測項目 | 結果 |
| --- | --- |
| HW_ID | 0x08147001 |
| STATUS | 0x00000002（DONE） |
| Cycle Count | 14,211,938 |
| Hardware Time | 236.866 ms |
| Driver Elapsed Time | 237.178 ms |
| PASS / FAIL | 802,816 / 0 |

目前 Driver 使用 Polling，不使用中斷。DDR 採固定預留區域，Application 負責寫入與讀回 DDR 資料。

## 5. 真實 ResNet50 模型整合

ResNet50-v2 的第一層卷積之前有 Batch Normalization，因此將模型分割成前段和後段，並在中間接入 FPGA。

```mermaid
flowchart TD
    A[Input Image] --> B["resnet50_prefix.onnx (CPU BatchNorm)"]
    B --> C[INT8 Quantization]
    C --> D["Conv1 8x147 (FPGA, INT32)"]
    D --> E[FP32 Dequantization]
    E --> F["resnet50_suffix.onnx (CPU)"]
    F --> G[Softmax]
    G --> H[Top-5]
```

第一層權重採對稱 INT8 量化，每個 Filter 使用自己的 Scale；輸入影像使用一組 Scale。FPGA 完成 INT32 卷積後，再還原為 FP32 交給剩餘 ONNX 網路。

| 檔案 | 用途 |
| --- | --- |
| prepare_conv1.py | 分割模型、量化權重、產生 CPU 參考結果 |
| resnet50_prefix.onnx | 第一層卷積之前的 BatchNorm |
| resnet50_suffix.onnx | 第一層卷積之後的網路 |
| conv1_input.i8 | INT8 輸入 |
| conv1_weight.i8 | INT8 權重 |
| conv1_expected.i32 | CPU INT32 參考結果 |
| conv1_actual.i32 | FPGA INT32 運算結果 |
| conv1_weight_scale.f32 | 64 個 Filter 的量化 Scale |
| resnet50_app.cpp | 完整 CPU / FPGA 推論程式 |

真實影像及權重板測：

| 項目 | 結果 |
| --- | --- |
| Cycle Count | 14,212,346 |
| Hardware Time | 236.872 ms |
| PASS | 802,816 |
| FAIL | 0 |

## 6. Verification（驗證）

| 測試項目 | 結果 |
| --- | --- |
| MAC、Window 和 AXI 整合模擬 | PASS |
| Synthesis、Place and Route、Verify Timing | PASS |
| FPGA 燒錄 | PASS |
| AXI Slave Read / Write | PASS |
| DDR 讀取、卷積與 DDR 寫回 | PASS |
| Linux Driver 板測 | PASS |
| 真實 INT8 卷積（CPU vs FPGA） | 802,816 / 802,816 一致 |
| 完整 ResNet50 推論 | CPU、FPGA 皆成功 |

### 完整模型 Top-5 比對

以下為 Icicle Kit 上對同一張測試影像的 Softmax 結果。

| 排名 | Class ID | CPU FP32 | FPGA 加速版 |
| --- | ---: | ---: | ---: |
| 1 | 283 | 64.741934% | 65.906524% |
| 2 | 281 | 9.966092% | 9.946849% |
| 3 | 282 | 8.306185% | 8.077381% |
| 4 | 285 | 2.407002% | 2.138015% |
| 5 | 588 | 0.845560% | 0.845273% |

Top-1、Top-5 類別及排名順序皆相同。分數因 INT8 量化而稍有差異，這是單張影像的一致性驗證，並非完整 ImageNet 分類準確率測試。

## 7. PPA（Power、Performance、Area）

### Performance

第一層 INT8 卷積測試：CPU 單核心 C 程式（GCC -O2）與 FPGA 對照。

| CPU | FPGA | 加速倍率 |
| ---: | ---: | ---: |
| 3,749.899 ms | 236.857 ms | 15.832× |

完整 ResNet50：在同一塊 Icicle Kit 使用 ONNX Runtime 單執行緒，交替執行 CPU 與 FPGA 版本，各測試五次。計時不包含模型載入及最後 Softmax；FPGA 版本包含量化、DDR 存取、Driver 控制、反量化及後續 CPU 運算。

| 測試 | CPU（ms） | FPGA（ms） |
| --- | ---: | ---: |
| 1 | 29767.8 | 29615.6 |
| 2 | 29757.2 | 29610.9 |
| 3 | 29761.3 | 29612.0 |
| 4 | 29762.0 | 29613.0 |
| 5 | 29770.3 | 29607.3 |
| 平均 | **29763.720** | **29611.760** |

| 比較結果 | 數值 |
| --- | ---: |
| 平均節省時間 | 151.960 ms |
| 完整模型加速倍率 | 1.005132× |
| 推論時間減少 | 0.5106% |

第一層與完整推論使用不同的比較基準，不能直接將 15.832× 當成完整模型的加速倍率。完整推論的其他網路層仍由 CPU 執行。

### Area

資料來源：Libero Compile Netlist Resource Report（整個 MPFS_ICICLE_KIT_BASE_DESIGN）。

| 資源 | 使用量 | 可用量 | 使用率 |
| --- | ---: | ---: | ---: |
| 4LUT | 90,942 | 254,196 | 35.78% |
| DFF | 81,416 | 254,196 | 32.03% |
| Math Blocks | 592 | 784 | 75.51% |
| LSRAM | 187 | 812 | 23.03% |
| uSRAM | 286 | 2,352 | 12.16% |

其中 CONV147_ACCEL 階層的使用量為 4LUT 45,086、DFF 49,408（皆含介面邏輯）、Math Blocks 592、LSRAM 98、uSRAM 0。

### Power

資料來源：SmartPower Power Report（2026/12/31 01:28，Typical / Active）。

| 項目 | 功耗（mW） | 占比 |
| --- | ---: | ---: |
| Static Power | 419.323 | 17.9% |
| Dynamic Power | 1,929.279 | 82.1% |
| Total Power | **2,348.603** | 100.0% |

總估算功耗約 2.349 W。這是整個 FPGA SoC 設計的工具估算值，不是單獨加速器的功耗，也不是電源供應器的實際板上量測值。尚未進行實際推論活動波形校正或板上功耗量測，因此不將此數值直接用於宣稱實測能耗改善。

## 8. 實際操作

Icicle Kit 上使用獨立的 RISC-V Runtime 函式庫，避免覆蓋 Linux 原有 GLIBC 與 libstdc++。

```bash
cd /root
# 若重啟後尚未載入 Driver
insmod conv1.ko
```

純 CPU：

```bash
/root/resnet_runtime/ld-linux-riscv64-lp64d.so.1 \
    --library-path /root/resnet_runtime:/root \
    ./resnet50_app cpu
```

FPGA 加速：

```bash
/root/resnet_runtime/ld-linux-riscv64-lp64d.so.1 \
    --library-path /root/resnet_runtime:/root \
    ./resnet50_app fpga
```

五輪效能測試：`./benchmark_resnet.sh`

## 9. 結論

本次完成第一層 8×147 卷積加速器的時序收斂、燒錄、AXI 與 DDR 板測、Linux Driver 開發，以及真實 ResNet50 模型的 INT8 量化與完整推論整合。真實卷積的 802,816 個 INT32 輸出與 CPU 參考值完全一致；同一張圖片的 Top-5 分類順序也完全一致。

老師期末專案要求的 AXI Wrapper（Master / Slave）、RTL Modules、Linux Driver 均已完成實作及板測。PPA 已取得效能實測、資源報告及 SmartPower 功耗估算。

後續可繼續進行分層效能分析、多張影像準確率驗證及實際功耗量測。

## 10. 實際測試截圖

以下截圖為實際板測的佐證。上傳 GitHub 時，請將原始三張截圖放入與本 README 同一層的 `images/` 資料夾，並保留檔名。

### 第一層 FPGA 卷積測試

![第一層 FPGA 卷積測試](images/螢幕擷取畫面%202026-12-31%20000659.webp)

### CPU 與 FPGA 第一層效能比較

![CPU 與 FPGA 第一層效能比較](images/螢幕擷取畫面%202026-12-31%20000720.webp)

### 完整 ResNet50 五輪推論效能比較

![完整 ResNet50 五輪推論效能比較](images/螢幕擷取畫面%202026-12-31%20011626.webp)
