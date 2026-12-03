# HW3｜EGO-XZ7 從 MicroSD 開機執行 Linux

本實驗使用 EGO-XZ7（Zynq-7020）從 MicroSD 啟動 Linux，並透過 PuTTY 觀察開機訊息、登入系統與檢查根檔案系統。

## 開機環境

| 項目 | 設定 |
| --- | --- |
| 開發板 | EGO-XZ7 |
| 開機媒體 | MicroSD，插入 J15 |
| 開機模式 | SW8 第 1 至 6 位依序為 **ON、ON、OFF、OFF、ON、ON** |
| 串口連接 | 電腦透過 MicroUSB 連到板上的 J1 |
| PuTTY 設定 | 本次使用 COM3，鮑率 115200，8 個資料位元、無同位元、1 個停止位元、無流量控制 |

## 操作步驟

1. 準備包含開機載入程式、Linux 核心、裝置樹與根檔案系統的 MicroSD。若使用整合式映像，核心和根檔案系統可包在同一個映像檔。
2. 關閉板子電源，設定 SW8，將 MicroSD 插入 J15。
3. 將 J1 接到電腦並開啟 PuTTY。選擇 `Serial`，輸入對應的 COM 編號及串口參數。
4. 板子重新上電後，在 PuTTY 保留從開機載入程式讀取 SD 卡到 Linux 出現登入提示的完整紀錄。
5. 登入後執行以下指令，確認核心、裝置樹與檔案系統。

   ```sh
   uname -a
   cat /proc/device-tree/model
   cat /proc/mounts
   df -h
   ls /
   ```

## 實測結果

PuTTY 曾出現串口亂碼，後續已能正常顯示 `zynq login:`。輸入帳號後，畫面回傳 `Login incorrect`，因此目前確認 Linux 已進入登入階段。成功進入 shell、核心版本、根檔案系統掛載狀態，以及從 MicroSD 開機的完整紀錄仍待補驗。

| 驗收項目 | 狀態 |
| --- | --- |
| PuTTY 能讀到 Linux 串口輸出 | 已確認 |
| Linux 進入登入階段 | 已確認 |
| 記錄由 MicroSD 讀取開機映像的完整過程 | 待補紀錄 |
| 登入後驗證核心與根檔案系統 | 待驗證 |

## Bonus

自行從原始碼建置 bootloader、Linux kernel 與 rootfs，記錄實際使用的原始碼網址、版本、設定與建置指令。上板時進入 bootloader 主控台，手動選擇開機設定，再展示進入 Linux 的過程。此項目前待完成。
