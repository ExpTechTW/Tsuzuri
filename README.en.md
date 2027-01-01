<div align="center">

<img src=".github/assets/banner.png" width="100%" alt="綴（つづり）— Tsuzuri" />

# 綴（つづり）

**Tsuzuri — An experimental desktop input method that mixes Traditional Chinese, English, and Japanese with a single small int8 neural network and no mode switching.**

[繁體中文](README.md) • **English** • [日本語](README.ja.md)

[![Releases](https://img.shields.io/github/v/tag/ExpTechTW/Tsuzuri?sort=date&label=Release&color=orange)](https://github.com/ExpTechTW/Tsuzuri/releases)
[![Linux CI](https://img.shields.io/github/actions/workflow/status/ExpTechTW/Tsuzuri/linux.yml?branch=main&label=Linux)](https://github.com/ExpTechTW/Tsuzuri/actions/workflows/linux.yml)
[![Windows CI](https://img.shields.io/github/actions/workflow/status/ExpTechTW/Tsuzuri/windows.yml?branch=main&label=Windows)](https://github.com/ExpTechTW/Tsuzuri/actions/workflows/windows.yml)

[Input & Output](#what-goes-in-what-comes-out) • [How It Works](docs/how-it-works.md) • [Self Benchmark](docs/benchmark.md) • [Download & Build](#download--build) • [Issues](https://github.com/ExpTechTW/Tsuzuri/issues)

</div>

---

## Up front

This is purely a **hobby project built for fun** by me ([@whes1015](https://github.com/whes1015)).

There are plenty of mature, battle-tested input methods a quick search away, so I will not bother listing them here. **Tsuzuri (綴)** is not trying to replace anything or compete with anyone — I simply wanted to explore an oddball, off-the-beaten-path direction and treat it as a "novelty track."

> [!NOTE]
> **This is not a production-ready product or a serious daily driver.** The bundled model is **Tsuzuri v1 preview**, and it still has rough edges that feel awkward in everyday typing (**mostly around Chinese polyphonic characters / multiple readings**). These issues are expected to be resolved in the full **Tsuzuri v1** release, though I am currently busy with final exams and short on compute, so it will take some time — and maybe it can turn into an easy master's thesis after graduation (?).
>
> All benchmarks here are strictly **self-comparisons across Tsuzuri's own versions**, never comparisons against other input methods. If this quirky approach sounds interesting, feel free to download it and play around.

## Why "綴（つづり）"?

The name comes from the Japanese verb **綴る (*tsuzuru*)** — noun form **綴り (*tsuzuri*)** — meaning *to spell, weave, or piece words together into text*.

It captures what the project tries to do: take raw, scattered keystrokes — whether Traditional Chinese Dachen Zhuyin, English letters, or Japanese romaji — and weave them directly into mixed-language sentences without switching modes. That is also why the mascot wears the character **綴** on her hairclip and on the Esc key of her keyboard.

## At a glance

Most mature input methods rely on proven, dependable architectures built around lexicons, statistical language models, and multi-stage candidate reranking, typically separating languages into distinct modes. **Tsuzuri (綴)** tries something completely different: feeding raw keystrokes straight into a **single small int8 model** (an 8-layer dense Transformer + Engram conditional-memory lookup, running fully offline in a zero-runtime-dependency Rust core) to emit mixed ZH/EN/JA text in one pass.

![Tsuzuri end-to-end overview](docs/assets/overview.svg)

## What goes in, what comes out

Stay in one mode the entire time and type naturally on a US layout (Dachen Zhuyin for Traditional Chinese, plain letters for English, romaji for Japanese):

| Scenario | Keys typed | Output |
| :--- | :--- | :--- |
| Traditional Chinese (Dachen Zhuyin) | `rup wu0 wu0 fu4cp3cl3` | `今天天氣很好` |
| Mixed Chinese & English (no switch) | `ji3m/4 python vu,3t/6g4` | `我用 python 寫程式` |
| Japanese (no switch) | `toukyouniikitai` | `東京に行きたい` |
| All three in one sentence | `ji3m/4` `Space` `Shift+m` `ac` `Space` `vu,3` `Space` `Shift+r` `ust` `Shift+,` `arigatou` | `我用 Mac 寫 Rust，ありがとう` |

## Dive deeper

Curious how the Engram lookup table works, how KV Cache prefix reuse keeps CPU typing responsive, or where **Tsuzuri v1 preview** shines and stumbles on a brutal 120-case gauntlet?

| Doc | What is inside |
| :--- | :--- |
| **[How It Works & Architecture](docs/how-it-works.md)** *(zh-TW + SVG diagrams)* | Token layout, 8-layer Transformer + Engram conditional-memory diagrams, KV Cache reuse, and the cross-platform zero-dependency Rust engine |
| **[Self-Comparison Benchmark (120 hard cases)](docs/benchmark.md)** *(zh-TW + SVG chart)* | 8 brutal self-comparison categories (spaceless mixed input, trilingual switching, polyphonic words, Japanese tongue twisters, code & symbols), `v1 preview` chart, candid failure log, and local runner |

## Download & build

Check [GitHub Releases](https://github.com/ExpTechTW/Tsuzuri/releases) for prebuilt packages, or build from source (requires [Git LFS](https://git-lfs.com/) for the model weights and **Rust 1.85+**):

| Platform | Front end | Quick build |
| :--- | :--- | :--- |
| **macOS** (13+, Universal) | InputMethodKit + SwiftUI settings app | `platform/macos/build.sh && platform/macos/install.sh` |
| **Linux** (fcitx5 5.0+) | fcitx5 addon | `cmake -S platform/linux -B build/linux && cmake --build build/linux -j` |
| **Windows** (10 / 11) | TSF text service (`x64`/`x86`/`ARM64`) | `cargo build --release -p tsuzuri-ffi && cmake -S platform/windows -B build/windows -A x64 && cmake --build build/windows --config Release` |

> macOS packages are not currently signed with a Developer ID. If Gatekeeper blocks the installer, right-click and choose **Open**, then add **Tsuzuri** under **System Settings › Keyboard › Input Sources**.
>
> **Basic keys**: `Enter` commits, `↓` opens candidates (the last slot is always "as typed"), `Backspace` deletes a whole character (syllable/kana), `Shift` + punctuation types full-width (automatically half-width after English; automatic half-width in terminals is supported on **macOS & Windows**, while Linux fcitx5 only switches after English), and `Caps Lock` types raw English by default. Moving the cursor inside a composition with `←`/`→` (and mid-composition candidates) is currently **macOS-only** (on Windows and Linux, arrow keys commit while composing). When not composing, `Tab`, `Enter`, `Esc`, and arrow keys pass straight to the app.

Try conversion or run the 120-case self-benchmark straight from your terminal:

```sh
cargo run --release -p tsuzuri-cli -- convert models/tsuzuri-v1.tsz "ji3m/4 python vu,3t/6g4"
python3 benchmarks/run.py target/release/tsuzuri models/tsuzuri-v1.tsz
```

## License

TBD (non-commercial hobby use only for now).
