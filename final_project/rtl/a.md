# ResNet50 Conv1 硬體加速器 – Analysis（Breakdown）

## 1. 專案分析

本專案使用 PolarFire SoC Icicle Kit 實作 ResNet50 第一層卷積硬體加速器。為了降低 CPU 的卷積運算負擔，將第一層卷積工作拆分為控制、DDR 資料讀取、影像視窗擷取、權重儲存、平行乘加及結果寫回等功能。

CPU 負責準備影像與權重、設定運算地址及取得運算結果；FPGA 負責執行第一層卷積。其餘 ResNet50 網路層不在本硬體設計範圍內。

## 2. 卷積工作分析

| 項目 | 規格 |
| --- | --- |
| 輸入影像 | 3 × 224 × 224 |
| Kernel | 7 × 7 |
| Stride | 2 |
| Padding | 3（補 0） |
| Filter 數量 | 64 |
| 輸出尺寸 | 64 × 112 × 112 |
| 影像及權重 | Signed INT8 |
| 卷積結果 | Signed INT32 |
| 平行運算架構 | 8 × 147 DOTP |

一個輸出位置需要 3 × 7 × 7，共 147 個像素。每個 Filter 使用 147 個權重，將對應的像素與權重相乘並加總。

因為第一層有 64 個 Filter，本設計每次平行運算 8 個 Filter，分成 8 批完成。每批使用相同的權重計算全部 112 × 112 個輸出位置。

| 工作 | 數量 |
| --- | ---: |
| 每個視窗的像素數 | 147 |
| 每次平行運算的 Filter 數 | 8 |
| 每次輸出的 INT32 結果 | 8 |
| 每批輸出位置 | 12,544 |
| Filter 批數 | 8 |
| 完整卷積輸出數量 | 802,816 |

## 3. 系統功能拆解（Breakdown）

```mermaid
flowchart TD
    S["ResNet50 Conv1 加速器"]
    S --> A["控制與介面"]
    S --> B["資料讀取"]
    S --> C["資料準備"]
    S --> D["卷積運算"]
    S --> E["結果寫回"]
    A --> A1["c147_board_conv1_axi_top.sv"]
    A --> A2["c147_board_conv1_axi_lite_regs.sv"]
    A --> A3["c147_board_conv1_integrated_8x147.sv"]
    A --> A4["conv147_board_adapter.v"]
    A --> A5["conv147_sidebands.v"]
    B --> B1["c147_board_conv_axi_read.sv"]
    C --> C1["c147_board_conv_image_bank.sv"]
    C --> C2["c147_board_conv_weight_group_buf.sv"]
    D --> D1["c147_board_conv_mac_8x147.sv"]
    E --> E1["c147_board_conv_axi_write_8.sv"]
```

將完整加速器分成五個功能區塊，每個區塊負責不同工作，避免將所有功能集中在同一個模組。

| 功能區塊 | 負責工作 | 拆分原因 |
| --- | --- | --- |
| 控制與介面 | 設定參數、啟動運算、管理執行順序 | 讓控制與資料運算分開 |
| 資料讀取 | 從 DDR 讀取影像與權重 | 將記憶體傳輸與卷積運算分開 |
| 資料準備 | 儲存影像、擷取視窗、儲存權重 | 減少重複讀取 DDR |
| 卷積運算 | 同時計算 8 個 Filter | 提高乘加運算的平行度 |
| 結果寫回 | 將 INT32 結果寫到 DDR | 管理各 Channel 的輸出地址 |

## 4. HDL 模組 Breakdown

### 4.1 c147_board_conv1_axi_top.sv

- **功能：** 加速器頂層，連接控制暫存器與整體卷積控制器。
- **輸入：** 工作時脈、Reset、CPU 控制指令。
- **輸出：** 完成或錯誤通知、DDR 資料傳輸。
- **設計原因：** 提供統一的硬體連接介面，讓內部控制與運算模組可以獨立設計。

### 4.2 c147_board_conv1_axi_lite_regs.sv

- **功能：** 儲存影像、權重及輸出地址，產生 START 並回傳運算狀態。
- **輸入：** CPU 設定、busy、done、error、error_code、cycle_count。
- **輸出：** start、input_base、weight_base、output_base、irq。
- **設計原因：** CPU 只需設定三組資料位址及啟動指令，不必直接控制每一次卷積乘加。

### 4.3 c147_board_conv1_integrated_8x147.sv

- **功能：** 使用 FSM 控制完整卷積運算順序。
- **輸入：** start、input_base、weight_base、output_base。
- **輸出：** busy、done、error、error_code、cycle_count。
- **設計原因：** 統一協調資料讀取、Buffer、MAC 與結果寫回，確認前一個工作完成後才執行下一步。

### 4.4 c147_board_conv_axi_read.sv

- **功能：** 從 DDR 讀取影像或權重。
- **輸入：** start、base_addr、byte_count、word_ready。
- **輸出：** word_data、word_index、word_valid、busy、done、error、error_code。
- **設計原因：** Image Bank 與 Weight Buffer 可共用同一個 Reader，依照控制器設定的地址及長度讀取資料。

### 4.5 c147_board_conv_image_bank.sv

- **功能：** 儲存完整影像，擷取指定輸出座標的 7 × 7 × 3 視窗。
- **輸入：** load_start、img_word_data、img_word_valid、window_req、out_y、out_x。
- **輸出：** load_busy、image_loaded、img_word_ready、window_ready、window_valid、window_data。
- **設計原因：** 影像只需要從 DDR 載入一次；將資料分散至 147 個 RAM Bank 並平行讀取，提供 MAC 所需的 147 個像素。

### 4.6 c147_board_conv_weight_group_buf.sv

- **功能：** 儲存目前 8 個 Filter 的全部權重。
- **輸入：** load_start、load_group、weight_word_data、weight_word_valid。
- **輸出：** load_busy、weights_loaded、current_group、weight_word_ready、weight_data。
- **設計原因：** 同一批權重可重複使用於所有輸出位置，完成該批運算後才載入下一批。

### 4.7 c147_board_conv_mac_8x147.sv

- **功能：** 同時執行 8 個 Filter 的卷積乘加。
- **輸入：** in_valid、activation、weight。
- **輸出：** out_valid、result。
- **設計原因：** 8 個 Filter 共用相同影像視窗，但各自使用不同權重，平行產生 8 個 INT32 結果。

同檔案內的 DOTP 子模組負責兩組 INT8 乘積加總。每個 Filter 的 147 項補零成 148 項，共使用 74 個 DOTP 單元，再經過加法樹得到卷積結果。原生 RTL 合計例化 592 個 DSP DOTP 單元；實際資源使用量以 Libero 報告為準。

### 4.8 c147_board_conv_axi_write_8.sv

- **功能：** 將 8 個 INT32 結果寫入 DDR。
- **輸入：** output_base、write_valid、write_offset、write_data。
- **輸出：** write_ready、group_done、write_error。
- **設計原因：** 8 個 Filter 的結果位於不同 Channel，因此需要獨立的位址偏移量。每筆寫入成功後再處理下一筆。

### 4.9 conv147_board_adapter.v

- **功能：** 連接 Icicle Kit 板級設計與硬體加速器。
- **輸入：** clk_accel、reset_n、pll_lock、板級控制介面。
- **輸出：** irq，並在內部提供加速器 Reset 與控制地址 Offset。
- **設計原因：** 將板級 Reset 與 32-bit 控制地址轉換成加速器所需的內部介面，讓卷積模組不必處理板級差異。

### 4.10 conv147_sidebands.v

- **功能：** 處理板級傳輸識別編號與未使用的輔助訊號。
- **輸入：** clk、板級傳輸識別與輔助訊號。
- **輸出：** 對應回應 ID、unused_response。
- **設計原因：** 滿足板級介面連接要求，本身不參與卷積運算。

以上著重功能拆分及自訂資料介面，標準匯流排訊號的完整定義不在本 Breakdown 內。

## 5. 資料流（Data Flow）

```mermaid
flowchart TD
    CPU["CPU"] --> REG["控制暫存器"]
    REG -->|"START、三組 DDR 位址"| CTRL["Integrated 控制器"]
    CTRL -.->|"讀取控制"| READ["DDR Reader"]
    DDR["DDR Memory"] -->|"32-bit words"| READ
    READ -->|"影像資料"| IMG["Image Bank"]
    READ -->|"權重資料"| WGT["Weight Buffer"]
    CTRL -.->|"視窗座標"| IMG
    CTRL -.->|"批次控制"| WGT
    IMG -->|"147 個 INT8：1176 bits"| MAC["MAC 8×147"]
    WGT -->|"1176 個 INT8：9408 bits"| MAC
    MAC -->|"8 個 INT32：256 bits"| RES["Integrated 結果暫存"]
    CTRL -.->|"8 個位址偏移"| RES
    RES -->|"結果與位址"| WRITE["DDR Writer"]
    WRITE -->|"INT32 結果"| DDR
    WRITE -.->|"group_done"| CTRL
    CTRL -.->|"BUSY、DONE、ERROR"| REG
    REG -.->|"運算狀態"| CPU
```

實線表示資料傳輸，虛線表示控制或狀態資訊。Image Bank 與 Weight Buffer 是分階段由同一個 Reader 載入，而非同時從 DDR 讀取。

## 6. 功能區塊的資料量

| 資料 | 格式 | 大小 |
| --- | --- | ---: |
| 完整影像 | INT8 CHW，3 × 224 × 224 | 150,528 bytes |
| 完整權重 | INT8 OIHW，64 × 3 × 7 × 7 | 9,408 bytes |
| 一批權重 | 8 × 147 INT8 | 1,176 bytes |
| 單一視窗 | 147 INT8 | 1,176 bits |
| 一批平行權重 | 8 × 147 INT8 | 9,408 bits |
| 單次 MAC 結果 | 8 INT32 | 256 bits |
| 完整輸出 | INT32 CHW，64 × 112 × 112 | 3,211,264 bytes |

## 7. 活動頂點網路（AOV）

AOV（Activity On Vertex）使用節點表示工作，並以有向邊表示工作之間的先後相依關係。AOV 必須為有向無環圖（DAG），不使用返回前一節點的迴圈箭頭。

### 7.1 整體工作相依

```mermaid
flowchart TD
    A([開始]) --> B[設定影像、權重、輸出位址]
    B --> C[啟動卷積]
    C --> D[載入完整影像]
    D --> G0[完成 Group 0 運算與寫回]
    G0 --> G1[完成 Group 1 運算與寫回]
    G1 --> G2[完成 Group 2 運算與寫回]
    G2 --> G3[完成 Group 3 運算與寫回]
    G3 --> G4[完成 Group 4 運算與寫回]
    G4 --> G5[完成 Group 5 運算與寫回]
    G5 --> G6[完成 Group 6 運算與寫回]
    G6 --> G7[完成 Group 7 運算與寫回]
    G7 --> H[設定 DONE]
    H --> I([結束])
```

每個 Group 節點代表先載入該批 8 個 Filter 的權重，再完成 12,544 個輸出座標的運算與寫回。各批次依序相依，符合目前 FSM 的執行方式。

### 7.2 單一視窗工作相依

```mermaid
flowchart TD
    A([開始]) --> B[確認影像已載入]
    A --> C[確認本批權重已載入]
    B --> D[設定輸出座標]
    D --> E[擷取 147 個像素]
    E --> F[平行乘加運算]
    C --> F
    F --> G[取得 8 個 INT32 結果]
    G --> H[計算 8 個輸出位址]
    H --> I[寫回 8 筆結果]
    I --> J[確認 group_done]
    J --> K([結束])
```

本圖只描述單一視窗的工作相依關係，沒有迴圈。實際 FSM 會依序處理所有座標與批次；執行上的重複是控制流程，不是 AOV 中的循環相依。
## 8. 驗證與限制

| 功能 | 驗證方式 | 已有紀錄 |
| --- | --- | --- |
| MAC | 比對預期 INT32 結果 | 13 windows、104 outputs PASS（portable 與原生 PolarFire 模型） |
| 視窗擷取 | 測試內部與邊界位置 | 6 windows、48 outputs PASS |
| 整體資料流 | ModelSim portable small 整合測試 | 39,984 DDR read words、256 筆 INT32 結果 PASS |
| 整體運算週期 | 測試期間 Cycle Count | 197,051 cycles（small 測試） |

目前整合控制器每次只處理一個視窗，等待該視窗的 8 筆結果寫回後才處理下一個，因此 MAC 可連續接受輸入的能力不等於整個系統的實際資料吞吐率。完整輸出運算時間與板級速度應以相應測試為準，不以 small 模擬結果直接代替。



