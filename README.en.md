<div align="center">

<img src=".github/assets/banner.png" width="100%" alt="綴（つづり）— Tsuzuri" />

# 綴（つづり）

**Tsuzuri — An experimental desktop input method that mixes Traditional Chinese, English, and Japanese with a single small int8 neural network, no mode switching, and no external dictionary.**

[繁體中文](README.md) • **English** • [日本語](README.ja.md)

[![Releases](https://img.shields.io/github/v/tag/ExpTechTW/Tsuzuri?sort=date&label=Release&color=orange)](https://github.com/ExpTechTW/Tsuzuri/releases)
[![Hugging Face](https://img.shields.io/badge/Hugging%20Face-Tsuzuri--v1--preview-FFD21E?logo=huggingface&logoColor=black)](https://huggingface.co/YuYu1015/Tsuzuri-v1-preview)
[![License: AGPL-3.0](https://img.shields.io/badge/License-AGPL--3.0-blue)](LICENSE)
[![Linux CI](https://img.shields.io/github/actions/workflow/status/ExpTechTW/Tsuzuri/linux.yml?branch=main&label=Linux)](https://github.com/ExpTechTW/Tsuzuri/actions/workflows/linux.yml)
[![Windows CI](https://img.shields.io/github/actions/workflow/status/ExpTechTW/Tsuzuri/windows.yml?branch=main&label=Windows)](https://github.com/ExpTechTW/Tsuzuri/actions/workflows/windows.yml)

[Input & Output](#what-goes-in-what-comes-out) • [How It Works](docs/how-it-works.md) • [Self Benchmark](docs/benchmark.md) • [Model Weights](https://huggingface.co/YuYu1015/Tsuzuri-v1-preview) • [Download & Build](#download--build) • [Issues](https://github.com/ExpTechTW/Tsuzuri/issues)

</div>

---

## Up front

This is purely a **hobby project built for fun** by me ([@whes1015](https://github.com/whes1015)).

There are plenty of mature, battle-tested input methods a quick search away, so I will not bother listing them here. **Tsuzuri (綴)** is not trying to replace anything or compete with anyone — I simply wanted to explore an oddball, off-the-beaten-path direction and treat it as a "novelty track."

> [!NOTE]
> **This is not a production-ready product or a serious daily driver.** The bundled model is **[Tsuzuri v1 preview](https://huggingface.co/YuYu1015/Tsuzuri-v1-preview)**, and it still has rough edges that feel awkward in everyday typing (**mostly around Chinese polyphonic characters / multiple readings**). These issues are expected to be resolved in the full **Tsuzuri v1** release, though I am currently busy with final exams and short on compute, so it will take some time — and maybe it can turn into an easy master's thesis after graduation (?).
>
> All benchmarks here are strictly **self-comparisons across Tsuzuri's own versions**, never comparisons against other input methods. If this quirky approach sounds interesting, feel free to download it and play around.

## Why "綴（つづり）"?

The name comes from the Japanese verb **綴る (*tsuzuru*)** — noun form **綴り (*tsuzuri*)** — meaning *to spell, weave, or piece words together into text*.

It captures what the project tries to do: take raw, scattered keystrokes — whether Traditional Chinese Dachen Zhuyin, English letters, or Japanese romaji — and weave them directly into mixed-language sentences without switching modes. That is also why the mascot's keyboard carries the character **綴** on its Esc key.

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
| All three in one sentence | `ji3m/4` `Space` `Shift+M` `ac` `Space` `vu,3t/6g4` `Shift+,` `arigatou` | `我用 Mac 寫程式，ありがとう` |

## Dive deeper

Curious how the Engram lookup table works, how KV Cache prefix reuse keeps CPU typing responsive, or where **Tsuzuri v1 preview** shines and stumbles on a brutal 120-case gauntlet?

| Doc | What is inside |
| :--- | :--- |
| **[How It Works & Architecture](docs/how-it-works.md)** *(zh-TW + SVG diagrams)* | Token layout, 8-layer Transformer + Engram conditional-memory diagrams, KV Cache reuse, and the cross-platform zero-runtime-dependency Rust engine |
| **[Self-Comparison Benchmark (120 hard cases)](docs/benchmark.md)** *(zh-TW + SVG chart)* | 8 brutal self-comparison categories (spaceless mixed input, trilingual switching, polyphonic words, Japanese tongue twisters, code & symbols), `v1 preview` chart, candid failure log, and local runner |

## Download & build

Prebuilt packages are not published on [GitHub Releases](https://github.com/ExpTechTW/Tsuzuri/releases) yet; please build from source for now (requires [Git LFS](https://git-lfs.com/) to fetch model weights — or download them directly from [Hugging Face](https://huggingface.co/YuYu1015/Tsuzuri-v1-preview) — and **Rust 1.85+**):

| Platform | Front end | Quick build |
| :--- | :--- | :--- |
| **macOS** (13+, Universal) | InputMethodKit + SwiftUI settings app | `platform/macos/build.sh && platform/macos/install.sh` |
| **Linux** (fcitx5 5.0+) | fcitx5 addon | `cmake -S platform/linux -B build/linux && cmake --build build/linux -j && sudo cmake --install build/linux` |
| **Windows** (10 / 11, 64-bit) | TSF text service (`x64` / Win11 `ARM64`; plus `x86` DLL for 32-bit apps) | `cargo build --release -p tsuzuri-ffi && cmake -S platform/windows -B build/windows -A x64 && cmake --build build/windows --config Release` |

> **Build & install notes**:
> - **macOS**: Requires Xcode Command Line Tools. Builds a Universal binary by default (run `rustup target add aarch64-apple-darwin x86_64-apple-darwin` first, or use `ARCHS=$(uname -m) platform/macos/build.sh` for native-only; pass `--replace` to `platform/macos/install.sh` when reinstalling). Unsigned `.pkg` files transferred from another Mac may be blocked by Gatekeeper — right-click **Open** (or allow under **System Settings › Privacy & Security** on macOS 15+), then add **Tsuzuri** under **System Settings › Keyboard › Input Sources › Chinese, Traditional**.
> - **Linux**: Requires `cmake` (3.16+), a C++20 compiler, `extra-cmake-modules`, `fcitx5` dev headers, and `gettext` (`msgfmt`). Restart `fcitx5` after installing and add **Tsuzuri** in the fcitx5 configuration tool.
> - **Windows**: Requires `cmake` (3.20+) and Visual Studio (MSVC C++ toolset). The command above builds `x64` only (on ARM64 Windows, build with `--target aarch64-pc-windows-msvc` and `-A ARM64`, omitting `--target` on a native ARM64 Rust toolchain; 32-bit apps additionally require `i686-pc-windows-msvc`, `-A Win32`, and `SysWOW64\regsvr32`). After building `build\windows\Release\Tsuzuri.dll`, register it with **elevated** `regsvr32 build\windows\Release\Tsuzuri.dll` (or copy `platform\windows\installer\register.bat` next to `Tsuzuri.dll` and run it elevated), copy `models\tsuzuri-v1.tsz` as `model.tsz` next to `Tsuzuri.dll`, its parent directory, or `%ProgramFiles%\Tsuzuri\` (UWP/AppContainer apps require a readable system path such as `Program Files`), and enable the keyboard under **Settings › Time & language › Language & region › Chinese (Traditional, Taiwan) › Language options › Keyboards**.
>
> **Basic keys**: `Enter` commits, `↓` opens candidates (the last slot of whole-sentence candidates is always "as typed"), `Backspace` deletes a whole character (syllable/kana), `Shift` + punctuation types full-width (automatically half-width after English; automatic half-width in terminals is supported on **macOS & Windows**, while Linux fcitx5 only switches after English), and `Caps Lock` types raw English by default (configurable on macOS). Moving the cursor inside a composition with `←`/`→` (and mid-composition candidates) is currently **macOS-only** (on Windows and Linux, `←`/`→`/`↑` commit while composing). When not composing, `Tab`, `Enter`, `Esc`, and arrow keys pass straight to the app.

Try conversion or run the 120-case self-benchmark straight from your terminal (on Windows, use `target\release\tsuzuri.exe` on line 2):

```sh
cargo run --release -p tsuzuri-cli -- convert models/tsuzuri-v1.tsz "ji3m/4 python vu,3t/6g4"
python3 benchmarks/run.py target/release/tsuzuri models/tsuzuri-v1.tsz
```

## Future outlook (planned ideas)

The items below are **planned directions and not implemented yet**:

- **Full `Tsuzuri v1`**: Prioritize smoothing out the rough edges in `v1 preview` — mainly Chinese polyphonic characters, missing programming symbols, and spaceless mixed typing.
- **App-aware Engram memory packs**: Because **Tsuzuri** keeps its 8-layer dense Transformer backbone separate from its `mmap`-backed Engram conditional-memory table, a natural next step is to read the currently focused application (such as **VS Code**, a terminal, **Discord**, or a browser) and dynamically overlay or switch lightweight **Residual Engram** memory packs on top of the shared base model — still with zero mode switching:
  - **Coding & terminals (VS Code, terminals, etc.)**: Overlay a pack tuned for code identifiers, shell commands, package names, and technical mixed input, while keeping the shared base intact so Chinese comments and commit messages do not regress.
  - **Messaging & chat (Discord, chat apps, etc.)**: Overlay a pack geared toward everyday colloquial phrasing, light tones, and casual conversation.
  - **Local personal memory (stretch goal)**: Reuse the same overlay slot for a small, strictly local personal vocabulary table (names, jargon, nicknames) that never leaves your machine.

## License

| Scope | License |
| :--- | :--- |
| **Source code** (engine, platform front ends, CLI, benchmarks, and docs) | **[GNU AGPL-3.0](LICENSE)** |
| **Model weights** (`models/tsuzuri-v1.tsz` and weights published on [Hugging Face](https://huggingface.co/YuYu1015/Tsuzuri-v1-preview)) | **[CC BY-NC-SA 4.0](https://creativecommons.org/licenses/by-nc-sa/4.0/)** |
| **Mascot artwork** (`.github/assets/mascot.jpg` and character illustration in banners/previews) | **All Rights Reserved** |

> Everyday personal use — including installing Tsuzuri to type on your own work machine — is completely fine. Incorporating the model weights into commercial products or paid services requires separate permission.
