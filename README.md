# Meso-4 CNN Accelerator

An INT8 CNN accelerator in Verilog with four convolutional layers, two fully connected layers and a self-checking testbench.

這是深度學習硬體設計課程的團隊專案。輸入為一張 128 × 128 的 RGB 影像。加速器逐層執行卷積及全連接運算，最後比較兩個有號 INT32 分數，輸出類別 0 或 1。

**我的貢獻**  
我向團隊提出採用 row-stationary 資料流，並負責第一層卷積（Conv1）的 Verilog RTL 設計與功能驗證。我用 3 × 5 輸入視窗讓三個相鄰的輸出位置共用像素，以 3 × 3 PE 陣列進行乘加。完整運算組的峰值為每拍 9 次 MAC。

**團隊成果**  
團隊整合六層 RTL。端到端測試共排程 15,011,872 次 MAC，逐筆比對 32,768 筆 Conv1 輸出，整體測試回報 0 筆錯誤。[原始 Vivado 實作報告](#vivado-results)顯示整體設計符合 30 ns 時脈約束。

## 快速重跑功能模擬

測試程式自行產生一張固定的 RGB 測試影像、權重與偏置，並用獨立的整數運算計算參考值。無需下載資料集或權重檔。這組測試驗證 RTL 行為，無法據此推算模型在真實資料集上的分類準確率。

### Vivado 與 XSim

1. 開啟 Vivado，從沒有開啟專案的視窗進入 Tcl Console。將以下路徑改為本機的儲存庫根目錄。
2. 執行下列兩行指令。腳本會在 `build/vivado/` 建立專案。第二次使用時可直接開啟該目錄的 `meso4.xpr`。

```tcl
cd {D:/GitHub/Meso4-CNN-Accelerator}
source scripts/create_project.tcl
```

3. 在 Flow Navigator 點選 **Run Simulation → Run Behavioral Simulation**。
4. 模擬視窗開啟後，在 Tcl Console 執行 `run all`。若模擬停在 1000 ns，測試還沒完成。
5. 確認輸出符合下方結果。完整逐層數值與校驗和收錄於 [tb/meso4_expected.txt](tb/meso4_expected.txt)。

手動建立專案時，將 [rtl/](rtl/) 內全部 38 個 Verilog 檔加入 Design Sources，指定 `meso4_top` 為頂層。將 [tb/tb_meso4_top.v](tb/tb_meso4_top.v) 加入 Simulation Sources，指定 `tb_meso4_top` 為模擬頂層。功能模擬不需要腳位約束。

### Verilator

在 Linux 環境準備 Verilator 5、GNU Make、Bash 與支援 C++20 的 GCC，於儲存庫根目錄執行以下指令。

```bash
bash scripts/run_verilator.sh
```

腳本會將輸出存入 `build/sim.log`，從測試起始訊息到通過訊息逐行比對預期結果。編譯器會列出位元寬度延伸與截斷警告。比對失敗或缺少通過訊息時，腳本以非零狀態結束。

### 預期結果節錄

```text
FC2 neuron 0: logit=-3599
FC2 neuron 1: logit=-1300
Final predicted class = 1
Total scheduled MACs = 15011872
Total errors = 0
ALL MESO4 CONV1 CONV2 CONV3 CONV4 FC1 FC2 TESTS PASSED!
```

## 六層運算與資料傳遞

| 層 | 運算 | 送往下一層或輸出的資料 | 排程 MAC 次數 |
| --- | --- | --- | ---: |
| Conv1 | 3 × 3 卷積、2 × 2 池化 | 64 × 64 × 8 | 3,538,944 |
| Conv2 | 5 × 5 卷積、2 × 2 池化 | 32 × 32 × 8 | 6,553,600 |
| Conv3 | 5 × 5 卷積、2 × 2 池化 | 16 × 16 × 16 | 3,276,800 |
| Conv4 | 5 × 5 卷積、4 × 4 池化 | 4 × 4 × 16 | 1,638,400 |
| FC1 | 全連接、ReLU 與重新量化 | 16 筆 INT8 | 4,096 |
| FC2 | 全連接與有號比較 | 2 筆 INT32 與類別 | 32 |

卷積層依序執行加偏置、定點批次正規化、ReLU、最大池化與 INT8 重新量化。上層 FSM 從前一層的輸出 RAM 讀取資料，再寫入下一層的輸入 RAM。詳細設定與時序見[介面說明](docs/interface.md)。

### Conv1 的資料重用

每個 RGB 通道輪流載入一個 3 × 5 視窗。以其中一橫列的五筆樣本 A、B、C、D、E 為例，各欄 PE 先存下三筆輸入。三個 PE 共用同一列的權重，每個 tap 取出各自的樣本。

| 乘加週期 | 同列廣播的權重 | 左欄 PE | 中欄 PE | 右欄 PE |
| --- | --- | --- | --- | --- |
| tap 0 | w0 | A | B | C |
| tap 1 | w1 | B | C | D |
| tap 2 | w2 | C | D | E |

三列同時運算。每個 PE 在 RGB 三個通道間保留部分和，完成九拍乘加後，逐欄加總並加上偏置。每組最多輸出三個相鄰位置。每列末組只計算 x = 126 和 127。視窗載入與輸出也占用時脈，因此每拍 9 次 MAC 是乘加階段的峰值。

建議從下列四個模組閱讀 Conv1。

| 原始檔 | 功能 |
| --- | --- |
| [conv1_stage5_top.v](rtl/conv1_stage5_top.v) | 串接卷積、後處理與輸出 RAM |
| [conv1_rs2d_stage5.v](rtl/conv1_rs2d_stage5.v) | 載入權重與視窗、邊界補零、控制乘加與輸出 |
| [rs2d_array3x3.v](rtl/rs2d_array3x3.v) | 配置 9 個 PE、廣播權重與逐欄加總 |
| [rs2d_pe.v](rtl/rs2d_pe.v) | 選取通道與 tap，執行有號 INT8 乘法及 INT32 累加 |

<a id="vivado-results"></a>

## 團隊的 Vivado 實作結果

原專案使用 Vivado 2022.1，目標元件為 Artix-7 XC7A200T-FBG676-1。以下數據涵蓋整個加速器。30 ns 是實作時的目標週期，測試程式使用的 10 ns 時脈僅供行為模擬。

| 項目 | 原專案報告 |
| --- | --- |
| [時序](docs/timing.webp) | 30 ns（約 33.33 MHz），WNS +1.886 ns，WHS +0.035 ns |
| [資源](docs/resources.png) | 37,939 LUT、25,606 FF、50.5 BRAM、16 DSP |
| [晶片功耗估計](docs/power.webp) | 0.240 W，Vivado 標示低信賴度，未做板上量測 |

![原專案設計時序摘要](docs/timing.webp)

此儲存庫以重跑 RTL 功能模擬為主。[建專案腳本](scripts/create_project.tcl)與[時脈範例](constraints/clock_only.xdc)依原報告整理，未附完整的原專案 XDC、開發板腳位或 bitstream。若要在板上使用，需依目標元件與介面補齊約束，重新實作及檢查時序。
