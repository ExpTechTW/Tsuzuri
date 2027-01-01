<div align="center">

<img src=".github/assets/banner.png" width="100%" alt="綴（つづり）— Tsuzuri" />

# 綴（つづり）

**Tsuzuri —— 不切模式、不外掛詞庫，靠單一小型 int8 神經網路直接混打中、英、日的實驗性桌面輸入法。**

**繁體中文** • [English](README.en.md) • [日本語](README.ja.md)

[![Releases](https://img.shields.io/github/v/tag/ExpTechTW/Tsuzuri?sort=date&label=%E7%89%88%E6%9C%AC&color=orange)](https://github.com/ExpTechTW/Tsuzuri/releases)
[![Hugging Face](https://img.shields.io/badge/Hugging%20Face-Tsuzuri--v1--preview-FFD21E?logo=huggingface&logoColor=black)](https://huggingface.co/YuYu1015/Tsuzuri-v1-preview)
[![License: AGPL-3.0](https://img.shields.io/badge/License-AGPL--3.0-blue)](LICENSE)
[![Linux CI](https://img.shields.io/github/actions/workflow/status/ExpTechTW/Tsuzuri/linux.yml?branch=main&label=Linux)](https://github.com/ExpTechTW/Tsuzuri/actions/workflows/linux.yml)
[![Windows CI](https://img.shields.io/github/actions/workflow/status/ExpTechTW/Tsuzuri/windows.yml?branch=main&label=Windows)](https://github.com/ExpTechTW/Tsuzuri/actions/workflows/windows.yml)

[輸入與輸出](#輸入什麼輸出什麼) • [運作原理](docs/how-it-works.md) • [自我 Benchmark](docs/benchmark.md) • [模型權重](https://huggingface.co/YuYu1015/Tsuzuri-v1-preview) • [下載來玩](#下載與建置) • [回報問題](https://github.com/ExpTechTW/Tsuzuri/issues)

</div>

---

## 先說在前面

這個專案純粹是我（[@whes1015](https://github.com/whes1015)）**出於興趣好玩、隨手做出來的玩具**。

市面上成熟又好用的輸入法已經非常多了，隨便搜尋就有一大堆，這邊就不多介紹。**綴（Tsuzuri）**沒有要取代誰，也沒有打算跟誰比高下——只是想走一條比較冷門怪奇的路線，當成是「搞怪組」的實驗方向。

> [!NOTE]
> **這不是一個適合當成日常主力或正式環境使用的產品。** 目前內附的模型為 **[Tsuzuri v1 preview](https://huggingface.co/YuYu1015/Tsuzuri-v1-preview)**，實際打起來還有不少會讓人覺得不舒服的地方（**最主要是多音字問題**）。這些問題預計會在正式版 **Tsuzuri v1** 中解決，不過最近正在忙期末考加上算力不足，還需要一點時間；之後畢業了，或許還可以拿來水一篇碩士論文（？）。
>
> 所有 benchmark 都只會**自己跟自己比**，不會跟其他輸入法比較。如果你也覺得這種做法有意思，歡迎下載來玩玩看。

## 為什麼叫「綴（つづり）」

名字取自日文的 **「綴る（つづる）」**（名詞形為 **「綴り（つづり / Tsuzuri）」**），意思是「綴字、拼寫、把零散文字編織成句」。

剛好呼應這個輸入法的想法：不管敲下的是中文大千注音、英文字母還是日文羅馬字，都不用切模式，直接把零散按鍵串連編織成一句自然的話——鍵盤左上角那顆「**綴**」字鍵帽，就是從這裡來的。

## 一張圖看懂在幹嘛

業界常見的成熟輸入法，大多建立在詞庫、統計模型與分階段候選重排等穩定架構上，並將不同語言分開處理。**綴（Tsuzuri）** 換了一條路：直接把原始鍵盤按鍵送進**單一小型 int8 模型**（8 層稠密 Transformer ＋ Engram 條件記憶查表，執行期零外部相依的純 Rust 核心、本機離線推論），一次輸出三語混合文字。

![綴（Tsuzuri）不切模式直出三語文字總覽](docs/assets/overview.svg)

## 輸入什麼，輸出什麼

全程維持同一個輸入狀態，直接在美式鍵盤上敲（繁體中文走大千注音、英文直打字母、日文打羅馬字）：

| 情境 | 鍵盤實際輸入 | 直接輸出 |
| :--- | :--- | :--- |
| 繁體中文（大千注音） | `rup wu0 wu0 fu4cp3cl3` | `今天天氣很好` |
| 中英混打（免切英文） | `ji3m/4 python vu,3t/6g4` | `我用 python 寫程式` |
| 日文（免切日文） | `toukyouniikitai` | `東京に行きたい` |
| 中英日同句混打 | `ji3m/4` `Space` `Shift+M` `ac` `Space` `vu,3t/6g4` `Shift+,` `arigatou` | `我用 Mac 寫程式，ありがとう` |

## 深入閱讀

想看模型裡面怎麼接 Engram 查表、怎麼靠 KV Cache 在 CPU 上逐鍵跑得動，或是想看 **Tsuzuri v1 preview** 在 120 題地獄級難題上的真實表現與翻車現場：

| 文件 | 裡面有什麼 |
| :--- | :--- |
| **[運作原理與架構](docs/how-it-works.md)** | 單一序列格式、8 層 Transformer ＋ Engram 條件記憶圖解、KV Cache 前綴重用、跨平台執行期零相依 Rust 引擎流程 |
| **[自我 Benchmark（120 題地獄級測試集）](docs/benchmark.md)** | 只跟自己比的 8 大魔王關卡（無空白中英、極限三語、台灣多音字與常見誤讀字、日文繞口令、程式碼符號等）、`v1 preview` 成績圖表、翻車紀錄與本機重跑指令 |

## 下載與建置

目前尚未發佈預編譯安裝檔（待後續整理至 [GitHub Releases](https://github.com/ExpTechTW/Tsuzuri/releases)），請先從原始碼建置（需先安裝 [Git LFS](https://git-lfs.com/) 下載模型權重，或直接從 [Hugging Face](https://huggingface.co/YuYu1015/Tsuzuri-v1-preview) 取得，並安裝 **Rust 1.85+**）：

| 平台 | 前端 | 快速建置指令 |
| :--- | :--- | :--- |
| **macOS**（13+，Universal） | InputMethodKit + SwiftUI 設定 App | `platform/macos/build.sh && platform/macos/install.sh` |
| **Linux**（fcitx5 5.0+） | fcitx5 addon | `cmake -S platform/linux -B build/linux && cmake --build build/linux -j && sudo cmake --install build/linux` |
| **Windows**（10 / 11，64 位元） | TSF text service（`x64`／Win11 `ARM64`；另有 `x86` DLL 供 32 位元 App） | `cargo build --release -p tsuzuri-ffi && cmake -S platform/windows -B build/windows -A x64 && cmake --build build/windows --config Release` |

> **建置與安裝補充**：
> - **macOS**：需先安裝 Xcode Command Line Tools。預設建置 Universal 二進位（先執行 `rustup target add aarch64-apple-darwin x86_64-apple-darwin`，或改用 `ARCHS=$(uname -m) platform/macos/build.sh` 只編本機架構）；覆蓋重裝請加 `platform/macos/install.sh --replace`。若由他機傳入未簽章 `.pkg` 被 Gatekeeper 擋下，請右鍵「打開」或於 macOS 15+ 至「系統設定 › 隱私權與安全性」允許執行；安裝後至「系統設定 › 鍵盤 › **輸入方式** › 繁體中文」加入 **Tsuzuri**。
> - **Linux**：需先安裝 `cmake`（3.16+）、C++20 編譯器、`extra-cmake-modules`、`fcitx5` 開發套件與 `gettext`（`msgfmt`）；安裝後重啟 `fcitx5`，並於 fcitx5 設定工具加入 **Tsuzuri**。
> - **Windows**：需先安裝 `cmake`（3.20+）與 Visual Studio（MSVC C++ 工具組）。上列手動指令僅編 `x64`（ARM64 Windows 請改用 `--target aarch64-pc-windows-msvc` 搭配 `-A ARM64`，原生 ARM64 Rust 環境可省略 `--target`；32 位元 App 另需 `i686-pc-windows-msvc` 與 `-A Win32` 並以 `SysWOW64\regsvr32` 註冊）。編出 `build\windows\Release\Tsuzuri.dll` 後，須以**系統管理員身分**執行 `regsvr32 build\windows\Release\Tsuzuri.dll`（或將 `platform\windows\installer\register.bat` 複製至 `Tsuzuri.dll` 同層目錄後以系統管理員執行），並將 `models\tsuzuri-v1.tsz` 複製為 `model.tsz` 放到 `Tsuzuri.dll` 同層／上層目錄或 `%ProgramFiles%\Tsuzuri\`（UWP App 須讓 DLL 與模型位於系統可讀路徑如 `Program Files`），再到「設定 › 時間與語言 › 語言與地區 › 中文（台灣）› 語言選項 › 鍵盤」加入。
>
> **常用按鍵**：`Enter` 送出、`↓` 開候選（整句候選最後一格固定為「原字」）、`Backspace` 一次刪整個字（音節／假名）、`Shift`＋標點輸入全形（英文後自動半形；終端機自動半形支援 **macOS／Windows**，Linux 僅英文後半形）、`Caps Lock` 預設直出英文（macOS 可於設定切換）；`←`/`→` 句中移動修改與句中候選目前僅支援 **macOS**（Windows／Linux 組字時按 `←`/`→`/`↑` 會直接送出）；未組字時不搶 `Tab`／`Enter`／`Esc`／方向鍵。

不想裝輸入法、只想在終端機直接試打或跑一次 120 題自我基準（Windows 請將第二行改為 `target\release\tsuzuri.exe`）：

```sh
cargo run --release -p tsuzuri-cli -- convert models/tsuzuri-v1.tsz "ji3m/4 python vu,3t/6g4"
python3 benchmarks/run.py target/release/tsuzuri models/tsuzuri-v1.tsz
```

## 未來展望（實驗構想）

以下皆為規劃中的方向，**目前尚未實作**：

- **正式版 `Tsuzuri v1`**：優先把目前 `v1 preview` 最容易打到不舒服的多音字、常見符號與無空白混打問題修順。
- **依焦點程式自動切換／疊加 Engram 情境記憶包**：因為 **綴（Tsuzuri）** 把「8 層語意主幹」與「`mmap` 條件記憶查表（Engram）」拆成獨立模組，未來希望讓各平台前端直接讀取目前焦點應用程式（例如 **VS Code**、終端機、**Discord**、瀏覽器等），在不更換主幹、不切換輸入模式的前提下，依情境即時掛載或疊加輕量級的 **Residual Engram** 記憶包：
  - **寫程式／終端機（VS Code、Terminal 等）**：疊加偏向程式碼、指令、套件名與技術中英混打的記憶包，同時保留通用底層能力，寫中文註解或 commit 訊息也不會退化。
  - **通訊聊天（Discord、LINE 等）**：疊加偏向台灣日常口語、輕聲與流行語的記憶包。
  - **本機個人記憶包（延伸構想）**：沿用同一套疊加介面，留一層只存在本機的個人小記憶表，記住自己常用的專有名詞、人名與習慣詞彙，完全離線不離開你的電腦。

## 授權

| 範圍 | 授權條款 |
| :--- | :--- |
| **原始碼**（引擎、三平台前端、CLI、Benchmark 與文件） | **[GNU AGPL-3.0](LICENSE)** |
| **模型權重**（`models/tsuzuri-v1.tsz` 及 [Hugging Face](https://huggingface.co/YuYu1015/Tsuzuri-v1-preview) 發佈之權重） | **[CC BY-NC-SA 4.0](https://creativecommons.org/licenses/by-nc-sa/4.0/)**（姓名標示－非商業性－相同方式分享 4.0） |
| **吉祥物角色插畫**（`.github/assets/mascot.jpg` 與 Banner／預覽圖中之角色圖樣） | **保留一切權利（All Rights Reserved）** |

> 個人在日常或工作電腦上免費下載安裝使用沒有問題；若需將模型權重納入商業產品或收費服務，請另行聯繫取得授權。
