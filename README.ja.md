<div align="center">

<img src=".github/assets/banner.png" width="100%" alt="綴（つづり）— Tsuzuri" />

# 綴（つづり）

**Tsuzuri —— モード切替なし・外部辞書なし、小型 int8 ニューラルネットワーク単体で中国語・英語・日本語を混ぜて打つ実験的なデスクトップ入力メソッド。**

[繁體中文](README.md) • [English](README.en.md) • **日本語**

[![Releases](https://img.shields.io/github/v/tag/ExpTechTW/Tsuzuri?sort=date&label=%E3%83%90%E3%83%BC%E3%82%B8%E3%83%A7%E3%83%B3&color=orange)](https://github.com/ExpTechTW/Tsuzuri/releases)
[![Hugging Face](https://img.shields.io/badge/Hugging%20Face-Tsuzuri--v1--preview-FFD21E?logo=huggingface&logoColor=black)](https://huggingface.co/YuYu1015/Tsuzuri-v1-preview)
[![License: AGPL-3.0](https://img.shields.io/badge/License-AGPL--3.0-blue)](LICENSE)
[![Linux CI](https://img.shields.io/github/actions/workflow/status/ExpTechTW/Tsuzuri/linux.yml?branch=main&label=Linux)](https://github.com/ExpTechTW/Tsuzuri/actions/workflows/linux.yml)
[![Windows CI](https://img.shields.io/github/actions/workflow/status/ExpTechTW/Tsuzuri/windows.yml?branch=main&label=Windows)](https://github.com/ExpTechTW/Tsuzuri/actions/workflows/windows.yml)

[入力と出力](#何を入力して何が出るか) • [仕組みとアーキテクチャ](docs/how-it-works.md) • [自己ベンチマーク](docs/benchmark.md) • [モデル重み](https://huggingface.co/YuYu1015/Tsuzuri-v1-preview) • [ダウンロードとビルド](#ダウンロードとビルド) • [問題を報告](https://github.com/ExpTechTW/Tsuzuri/issues)

</div>

---

## はじめに

このプロジェクトは、私（[@whes1015](https://github.com/whes1015)）が純粋に**趣味で面白そうだから気ままに作ってみたおもちゃ**です。

完成度の高い実用的な入力メソッドは検索すればいくらでも見つかるので、ここではあえて紹介しません。**綴（Tsuzuri）**には既存の入力メソッドを置き換えるつもりも、誰かと優劣を競うつもりもありません。あえてちょっと変わった方向——いわば「変わり種枠」として進めている実験です。

> [!NOTE]
> **本番環境や普段使いのメイン入力メソッドとして使うための製品ではありません。** 同梱モデルは **[Tsuzuri v1 preview](https://huggingface.co/YuYu1015/Tsuzuri-v1-preview)** であり、実際に使うと違和感のある箇所がまだ多く残っています（**特に中国語の多音字まわり**）。これらの課題は正式版の **Tsuzuri v1** で解消する予定ですが、最近は期末試験に加えて計算資源も不足しているため、もう少し時間がかかります。卒業後にもしかしたら修士論文のネタくらいにはなるかも（？）、という気楽なノリです。
>
> ベンチマークは今後も**自分の過去バージョン同士だけで比較**し、他の入力メソッドとは比べません。この変わったアプローチに興味があれば、ぜひダウンロードして遊んでみてください。

## 名前の由来：「綴（つづり）」

名前は日本語の **「綴る（つづる）」**（名詞形は **「綴り（つづり / Tsuzuri）」**）から取りました。「文字を並べて言葉や文章に編み上げる」という意味があります。

繁体字中国語の大千注音・英語・日本語ローマ字のどれを打ってもモードを切り替えず、バラバラのキー入力をそのまま一つの文章へ綴っていく——キーボード左上の「**綴**」キーも、この名前が由来です。

## ひと目でわかる全体像

世の中の成熟した入力メソッドの多くは、辞書・統計言語モデル・多段リランキングといった安定した仕組みを土台にしており、言語ごとにモードを分けて信頼性の高い変換を行います。**綴（Tsuzuri）**はあえて別のやり方を取り、生のキー列をそのまま**小型 int8 単一モデル**（8 層 Dense Transformer ＋ Engram 条件付き記憶テーブル、実行時依存ゼロの純 Rust コアで完全ローカル推論）に渡して 3 言語混在テキストを直接生成します。

![綴（Tsuzuri）エンドツーエンド全体像](docs/assets/overview.svg)

## 何を入力して、何が出るか

入力モードは一切切り替えず、US キーボード配列のまま続けて打ち込みます（繁体字中国語は大千注音、英語はそのまま、日本語はローマ字）：

| シーン | キーボード入力 | 出力 |
| :--- | :--- | :--- |
| 繁体字中国語（大千注音） | `rup wu0 wu0 fu4cp3cl3` | `今天天氣很好` |
| 中国語＋英語（切替なし） | `ji3m/4 python vu,3t/6g4` | `我用 python 寫程式` |
| 日本語（切替なし） | `toukyouniikitai` | `東京に行きたい` |
| 3 言語を 1 文に混在 | `ji3m/4` `Space` `Shift+M` `ac` `Space` `vu,3t/6g4` `Shift+,` `arigatou` | `我用 Mac 寫程式，ありがとう` |

## もっと詳しく見る

Engram 記憶テーブルの仕組み、KV キャッシュ再利用で CPU でもリアルタイムに動く理由、そして **Tsuzuri v1 preview** が高難度 120 問でどこまで耐えてどこで盛大に外したのかはこちら：

| ドキュメント | 内容 |
| :--- | :--- |
| **[仕組みとアーキテクチャ](docs/how-it-works.md)** *（繁体字中国語＋SVG 図解）* | トークン構造、8 層 Transformer＋Engram 条件付き記憶の図解、KV キャッシュ再利用、実行時依存ゼロのクロスプラットフォーム Rust エンジンの流れ |
| **[自己ベンチマーク（高難度 120 問）](docs/benchmark.md)** *（繁体字中国語＋SVG グラフ）* | 自分同士だけで比べる 8 つの高難度カテゴリ（空白なし混在・3 言語連続切替・多音字・早口言葉・コード記号など）、`v1 preview` の結果と失敗例、ローカル再実行手順 |

## ダウンロードとビルド

現在 [GitHub Releases](https://github.com/ExpTechTW/Tsuzuri/releases) にビルド済みインストーラはまだ公開していないため、ソースからビルドしてください（モデル重みの取得に [Git LFS](https://git-lfs.com/) — または [Hugging Face](https://huggingface.co/YuYu1015/Tsuzuri-v1-preview) から直接取得 — と、ビルドに **Rust 1.85 以降**が必要です）：

| プラットフォーム | フロントエンド | ビルド手順 |
| :--- | :--- | :--- |
| **macOS**（13 以降、Universal） | InputMethodKit＋SwiftUI 設定アプリ | `platform/macos/build.sh && platform/macos/install.sh` |
| **Linux**（fcitx5 5.0 以降） | fcitx5 アドオン | `cmake -S platform/linux -B build/linux && cmake --build build/linux -j && sudo cmake --install build/linux` |
| **Windows**（10 / 11、64-bit） | TSF テキストサービス（`x64`／Win11 `ARM64`；32-bit アプリ向け `x86` DLL 対応） | `cargo build --release -p tsuzuri-ffi && cmake -S platform/windows -B build/windows -A x64 && cmake --build build/windows --config Release` |

> **ビルド・導入の補足**：
> - **macOS**：Xcode Command Line Tools が必要です。デフォルトで Universal ビルドを行うため、事前に `rustup target add aarch64-apple-darwin x86_64-apple-darwin` を実行するか、`ARCHS=$(uname -m) platform/macos/build.sh` でネイティブ単体ビルドを行ってください（上書き再インストール時は `platform/macos/install.sh --replace`）。別マシンから持ち込んだ未署名 `.pkg` が Gatekeeper に止められた場合は右クリック「開く」（macOS 15 以降は「システム設定 › プライバシーとセキュリティ」で許可）を実行し、「システム設定 › キーボード › 入力ソース › 中国語（繁体字）」から **Tsuzuri** を追加してください。
> - **Linux**：`cmake`（3.16+）、C++20 コンパイラ、`extra-cmake-modules`、`fcitx5` 開発パッケージ、`gettext`（`msgfmt`）が必要です。導入後は `fcitx5` を再起動し、fcitx5 設定ツールから **Tsuzuri** を追加してください。
> - **Windows**：`cmake`（3.20+）と Visual Studio（MSVC C++ ツールセット）が必要です。上記コマンドは `x64` 単体ビルドです（ARM64 Windows では `--target aarch64-pc-windows-msvc` と `-A ARM64` でビルドしてください。ネイティブ ARM64 版 Rust 環境では `--target` を省略可。32-bit アプリ向けには別途 `i686-pc-windows-msvc` と `-A Win32` でビルドし `SysWOW64\regsvr32` で登録します）。`build\windows\Release\Tsuzuri.dll` をビルド後、**管理者権限**で `regsvr32 build\windows\Release\Tsuzuri.dll` を実行（または `platform\windows\installer\register.bat` を `Tsuzuri.dll` と同じディレクトリにコピーしてから管理者権限で実行）したうえで、`models\tsuzuri-v1.tsz` を `model.tsz` として `Tsuzuri.dll` と同階層／親ディレクトリまたは `%ProgramFiles%\Tsuzuri\` に配置してください（UWP アプリからは `Program Files` 等の読み取り可能なパスが必要）。その後「設定 › 時刻と言語 › 言語と地域 › 中国語（繁体字、台湾）› 言語のオプション › キーボード」から有効化します。
>
> **基本操作**：`Enter` で確定、`↓` で候補表示（文全体の候補末尾は常に「原文」）、`Backspace` で 1 文字（1 音節／1 かな）削除、`Shift`＋記号で全角記号（英文の直後は自動で半角；ターミナル自動半角は **macOS／Windows** 対応、Linux fcitx5 は英文直後のみ半角）、`Caps Lock` はデフォルトで英字直接入力（macOS は設定で切替可）。`←`/`→` による途中移動・編集および途中候補は現在 **macOS 限定**（Windows／Linux では入力中の `←`/`→`/`↑` で確定）です。未入力時は `Tab`・`Enter`・`Esc`・矢印キーをそのままアプリへ渡します。

インストールせずにターミナルから試す／120 問の自己ベンチマークを回す（Windows は 2 行目を `target\release\tsuzuri.exe` に変更）：

```sh
cargo run --release -p tsuzuri-cli -- convert models/tsuzuri-v1.tsz "ji3m/4 python vu,3t/6g4"
python3 benchmarks/run.py target/release/tsuzuri models/tsuzuri-v1.tsz
```

## 今後の展望（実験アイデア）

以下はいずれも構想段階であり、**現時点では未実装**です：

- **正式版 `Tsuzuri v1`**：`v1 preview` で特に違和感の出やすい多音字・一部記号・空白なし混在入力の精度改善を優先します。
- **フォーカス中アプリに応じた Engram 記憶パックの自動切替・重畳**：**綴（Tsuzuri）** は「8 層 Transformer 主幹」と「`mmap` 条件付き記憶テーブル（Engram）」を分離しているため、将来的には各プラットフォームのフロントエンドが現在フォーカス中のアプリ（**VS Code**・ターミナル・**Discord**・ブラウザなど）を検知し、主幹を差し替えず・入力モードも切り替えずに軽量の **Residual Engram** 記憶パックを動的に重ねる仕組みを目指しています：
  - **コーディング／ターミナル（VS Code・端末など）**：コード識別子・コマンド・パッケージ名・技術系の日英中混在に強い記憶パックを重畳しつつ、共通ベースを保つことでコメントやコミット文の品質を落としません。
  - **チャット・会話（Discord など）**：日常的な口語表現・軽声・カジュアルな言い回しに強い記憶パックを自動適用します。
  - **ローカル個人記憶パック（将来拡張）**：同じ重畳スロットを活かし、よく使う固有名詞や人名を完全にローカルだけで覚える小型テーブルへの拡張も視野に入れています。

## ライセンス

| 対象 | ライセンス |
| :--- | :--- |
| **ソースコード**（エンジン、各プラットフォームフロントエンド、CLI、ベンチマーク、ドキュメント） | **[GNU AGPL-3.0](LICENSE)** |
| **モデル重み**（`models/tsuzuri-v1.tsz` および [Hugging Face](https://huggingface.co/YuYu1015/Tsuzuri-v1-preview) 公開モデル） | **[CC BY-NC-SA 4.0](https://creativecommons.org/licenses/by-nc-sa/4.0/)** |
| **マスコットイラスト**（`.github/assets/mascot.jpg` およびバナー・プレビュー内のキャラクター図版） | **All Rights Reserved** |

> 個人での日常利用（仕事用 PC にインストールして普段の文字入力に使う場合を含む）は問題ありません。モデル重みを商用製品や有料サービスに組み込む場合は、別途許諾が必要です。
