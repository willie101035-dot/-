###
第 1 題｜四張 Wrapper FSM
###AXI4 Master Wrapper
``` mermaid
flowchart TD
    I["IDLE｜等待內部命令"]
    AR["SEND_AR｜送出讀取位址"]
    R["RECV_R｜接收讀取資料"]
    W["SEND_AW_W｜獨立送出寫入位址與資料"]
    B["WAIT_B｜接收寫入回應"]
    D["DONE｜回報完成或錯誤"]

    I -->|"讀取命令"| AR
    AR -->|"ARVALID 和 ARREADY"| R
    R -->|"R 通道握手，RLAST = 0"| R
    R -->|"R 通道握手，RLAST = 1"| D
    I -->|"寫入命令"| W
    W -->|"AW 或最後一筆 W 尚未握手"| W
    W -->|"AW 和最後一筆 W 均已握手"| B
    B -->|"BVALID 和 BREADY"| D
    D --> I
```
### AXI4 Slave Wrapper
``` mermaid
flowchart TD
    I["IDLE｜依內部仲裁接受 AR 或 AW"]
    R["SEND_R｜回傳讀取資料"]
    W["RECV_W｜接收寫入資料"]
    B["SEND_B｜回傳寫入結果"]

    I -->|"AR 通道握手"| R
    R -->|"R 通道握手，還有下一筆"| R
    R -->|"R 通道握手，RLAST = 1"| I
    I -->|"AW 通道握手"| W
    W -->|"W 通道握手，還有下一筆"| W
    W -->|"W 通道握手，WLAST = 1"| B
    B -->|"B 通道握手"| I
```
### AHB Master Wrapper
```mermaid
flowchart TD
    I["IDLE｜等待讀寫命令"]
    A["FIRST_ADDR｜送出首筆位址，HTRANS = NONSEQ"]
    T["TRANSFER｜處理當前資料與下一筆位址"]
    E["ERROR｜取消下一筆位址並等待錯誤回應完成"]
    D["DONE｜回報完成或錯誤"]

    I -->|"收到命令，設定 HWRITE 與 HBURST"| A
    A -->|"HREADY = 1，首筆位址被接受"| T
    T -->|"HREADY = 0，維持傳輸"| T
    T -->|"HREADY = 1，資料完成且仍有後續 beat"| T
    T -->|"最後一筆資料完成"| D
    T -->|"偵測到 ERROR 回應"| E
    E -->|"HREADY = 1"| D
    D --> I
```
### AHB Slave Wrapper
```mermaid
flowchart TD
    I["IDLE｜等待有效位址"]
    D["DATA｜處理已鎖存的讀寫請求"]
    E1["ERROR 第 1 週期｜HRESP = 1，HREADYOUT = 0"]
    E2["ERROR 第 2 週期｜HRESP = 1，HREADYOUT = 1"]

    I -->|"HSEL 有效、HTRANS 為 NONSEQ 或 SEQ、HREADY = 1"| D
    D -->|"內部尚未完成，HREADYOUT = 0"| D
    D -->|"成功完成，同時接收下一筆有效位址"| D
    D -->|"成功完成，無下一筆有效位址"| I
    D -->|"位址或存取錯誤"| E1
    E1 --> E2
    E2 -->|"接收下一筆有效位址"| D
    E2 -->|"無下一筆有效位址"| I
```
## 第 2 題｜兩張 Message Sequence Chart
### AXI4 訊息時序圖
``` mermaid
sequenceDiagram
    participant C as CPU
    participant X as AXI Interconnect
    participant U as UART＋DMA
    participant M as Memory Controller

    loop 依序寫 SRC_ADDR、LEN、START
        C->>X: AW 位址與 W 資料，各自握手
        X->>U: 轉送 AW 與 W
        U-->>X: B 寫入回應
        X-->>C: 回傳 BRESP
    end

    U->>X: AR 讀取，ARLEN=3、ARSIZE=2、ARBURST=INCR
    X->>M: 轉送 AR，起始位址 0x8000_1000
    loop 第 1 至第 3 個 beat
        M-->>X: RDATA，RLAST=0
        X-->>U: 轉送 RDATA，RVALID 和 RREADY 握手
    end
    M-->>X: 第 4 個 beat，RLAST=1
    X-->>U: 最後一筆 R 資料完成握手
    Note over U: DMA 將資料送入 TX FIFO 後設 DMA_DONE

    C->>X: AR 讀取 STATUS
    X->>U: 轉送 STATUS 讀取
    U-->>X: R 回傳 DMA_DONE=1
    X-->>C: 回傳 STATUS
```
AHB 訊息時序圖
``` mermaid
sequenceDiagram
    participant C as CPU
    participant X as AHB Interconnect
    participant U as UART＋DMA
    participant M as Memory Controller

    loop 依序寫 SRC_ADDR、LEN、START
        C->>X: SINGLE 寫入的位址階段
        X->>U: 轉送位址與控制
        C->>X: 資料階段送出 HWDATA
        X->>U: 轉送 HWDATA
        U-->>X: HREADYOUT=1，HRESP=OKAY
        X-->>C: HREADY=1，寫入完成
    end

    U->>X: NONSEQ，位址 0x8000_1000，HBURST=INCR4
    X->>M: 轉送首筆位址與控制
    loop 三次重疊傳輸
        U->>X: SEQ，送出下一筆位址
        X->>M: 轉送下一筆位址
        M-->>X: 同一階段回傳前一筆 HRDATA
        X-->>U: HREADY=1，完成前一筆資料並接受下一筆位址
    end
    M-->>X: 回傳第 4 筆 HRDATA
    X-->>U: HREADY=1，最後一筆資料完成
    Note over U: DMA 將資料送入 TX FIFO 後設 DMA_DONE

    C->>X: SINGLE 讀取 STATUS
    X->>U: 轉送 STATUS 讀取
    U-->>X: HRDATA 含 DMA_DONE=1
    X-->>C: HREADY=1，回傳 STATUS
```
