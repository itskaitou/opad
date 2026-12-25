# Third-party notices

The nine bundled colors.toml files come from [Omarchy](https://github.com/basecamp/omarchy/tree/894b1b34b3ac2a8bd2890de6c3c8c4d635d16e83/themes).

Copyright (c) David Heinemeier Hansson

Permission is hereby granted, free of charge, to any person obtaining
a copy of this software and associated documentation files (the
"Software"), to deal in the Software without restriction, including
without limitation the rights to use, copy, modify, merge, publish,
distribute, sublicense, and/or sell copies of the Software, and to
permit persons to whom the Software is furnished to do so, subject to
the following conditions:

The above copyright notice and this permission notice shall be
included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE
LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION
OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION
WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

## Launcher and fonts

The launcher vector preserves the U+E900 outline from Omarchy’s icon font. The other icon-font outlines are omitted. The launcher and the nine palettes use the Omarchy MIT notice above. [Pinned original icon font](https://github.com/basecamp/omarchy/tree/894b1b34b3ac2a8bd2890de6c3c8c4d635d16e83/default/fonts/omarchy)

OPad bundles five unmodified JetBrainsMono Nerd Font faces from Nerd Fonts v3.4.0. The Omarchy terminal selects the same font family. The bundle includes the upstream JetBrains Mono OFL and Nerd Fonts component license notices. [Omarchy terminal configuration](https://github.com/basecamp/omarchy/blob/894b1b34b3ac2a8bd2890de6c3c8c4d635d16e83/config/alacritty/alacritty.toml) · [Font release](https://github.com/ryanoasis/nerd-fonts/tree/fa7b859994228a9c8759f99c55a8d31ee92a1b5e/patched-fonts/JetBrainsMono/Ligatures) · [Included notices](Resources/Licenses)

## Game Vibes

The four bundled games in `Resources/Games/vibes/` (cards, checkmate, death-wish, neon-swarm, with their icons and scene images) come unchanged from Omarchy 4.6 `default/games/vibes/`, and the interactive CRT launcher `Resources/Games/vibes/vibes.html` is adapted from Omarchy 4.6 `default/games/vibes.html` (with OPad Option-key labels and touch swipe); all use the Omarchy MIT notice above. [Omarchy](https://github.com/basecamp/omarchy)

`Resources/Games/vibes/three.min.js` is three.js 0.180.0 with its EffectComposer, RenderPass, UnrealBloomPass and OutputPass add-ons, bundled into one file as Omarchy ships it. Copyright © 2010-2025 three.js authors, MIT License. [three.js](https://github.com/mrdoob/three.js) · [License text](Resources/Licenses/three.js-LICENSE.txt)

## App launcher icons

Omarchy 4.6 theme-colored app icons in `Resources/Icons/papercraft/` and `Resources/Icons/arcade/` (182 `.svg.tpl` templates each) are verbatim copies from Omarchy (`icons/papercraft/` and `icons/arcade/`), published under Omarchy's MIT license (Copyright (c) David Heinemeier Hansson), colored at runtime using a 1:1 port of `bin/omarchy-theme-icon-palette`.


The twenty-two app icons in `Resources/AppIcons/` are byte-for-byte copies of PNGs in Omarchy's `applications/icons/`, renamed without spaces (`appicon-` prefix). Omarchy publishes them under its MIT license, the notice at the top of this file: Copyright (c) David Heinemeier Hansson. Each app uses the icon its upstream `.desktop` file names. The product logos in these icons remain the trademarks of their owners. Apps upstream ships no PNG for use a JetBrainsMono Nerd Font glyph. [Pinned upstream icons](https://github.com/basecamp/omarchy/tree/c3bc97e5a35245fc57e81048227e214a1ca64ee5/applications/icons)

| App | Upstream file | Git blob SHA |
| --- | --- | --- |
| Amap | `applications/icons/Amap.png` | `3f367c5af6f1bac31b9028efdb21bb7a512be221` |
| Basecamp | `applications/icons/Basecamp.png` | `732c7ab0ad1588a63cdc6947d3c2e7e1a29c2202` |
| Bilibili | `applications/icons/Bilibili.png` | `845933f158031184018ff0d6875c450f0b247494` |
| ChatGPT | `applications/icons/ChatGPT.png` | `9907eaf826424796733a955e65cac33a045e69d2` |
| DeepSeek | `applications/icons/omarchy-agent-dsh.png` | `f9533df357f48dbffaf9d598e4c8e569121bcb00` |
| Discord | `applications/icons/omarchy-discord.png` | `a82dbc6456b497d13ce0c7536912bace1275fb27` |
| Google Contacts | `applications/icons/Google Contacts.png` | `6d99dc8e1085dd4da1f2d3d3ddfca47e0a92fe30` |
| Google Maps | `applications/icons/Google Maps.png` | `f4fc834dcfe220ca3e106ae4b6b92681aa44a63a` |
| Google Messages | `applications/icons/Google Messages.png` | `bc911a5f5b79058760efcd7cbb99abdef0bb5335` |
| Google Photos | `applications/icons/Google Photos.png` | `8b8c642a1f2306fc9f2ec8d88732f8d80eeaaa4b` |
| HEY | `applications/icons/HEY.png` | `3ac92d938ed50c10375f30408d89806a49149efb` |
| Lazydocker | `applications/icons/Docker.png` | `aeadd22947b794a222d24bb1f695d2a5f96cabcd` |
| Netflix | `applications/icons/Netflix.png` | `16e67be309d6e2579a550ceba3448c83b03acc10` |
| Qwen | `applications/icons/omarchy-agent-qwen.png` | `d5dcd2146562983806f42fe7a69214c1a0f0889a` |
| Spotify | `applications/icons/omarchy-spotify.png` | `c24e18365965cedd1a8cd4c669317588a23fa727` |
| Terminal | `applications/icons/omarchy-terminal.png` | `361d8d5c2ec640d31d0252c77bf8d83914976307` |
| Browser | `applications/icons/omarchy-browser.png` | `85fcbc1f29c0d3ba9be699d865c69fdc037ba5f4` |
| Weibo | `applications/icons/Weibo.png` | `8f9ba35a65efcdd1e98cb9ac93c46ddc58108eca` |
| WhatsApp | `applications/icons/WhatsApp.png` | `10ecdfb5f6e3c3cc0de2665c9e15116dbc49d50c` |
| X | `applications/icons/X.png` | `22fe6987a73a263a22dc214b9d40a1d6350a8cf9` |
| YouTube | `applications/icons/YouTube.png` | `46ed4ca7878d8e2c42fcc6bde8addae5af5ad9cc` |
| Zoom | `applications/icons/Zoom.png` | `622db52e252a1a4bd63f577b5028f6700a97da8c` |

## Desktop backgrounds

Twenty-three bundled backgrounds are byte-for-byte copies of stills in the Omarchy backgrounds distribution, which publishes its own MIT license. [Pinned image collection](https://github.com/omacom/omarchy-themes-backgrounds/tree/c07e4710e0645acd7959ad1fea6308017d46842e) · [Publisher’s license](Resources/Licenses/Omarchy-Backgrounds.txt)

| Theme | Upstream path | Git blob SHA |
| --- | --- | --- |
| Catppuccin | `catppuccin/2-waves.webp` | `a7cc4d4d7dff60ce07e9b2187f40dcfdb6833f82` |
| Everforest | `everforest/1-tree-tops.webp` | `04e48e8a4ed6cc51a5d9dbf709c167e663ecc3a4` |
| Everforest | `everforest/omarchy.webp` | `191773366e226ede09cf1804591101f98f36b114` |
| Gruvbox | `gruvbox/1-the-backwater.jpg` | `c9ff53168abfb50ca01239a118f24637ff43407d` |
| Gruvbox | `gruvbox/2-flower-basket.webp` | `c8648eff63fc9b905a013c2eda05fdf4c21e3e93` |
| Gruvbox | `gruvbox/5-leaves.jpg` | `fd318699368b48c20792732d30e39234bf43052e` |
| Kanagawa | `kanagawa/1-kanagawa.jpg` | `197c48d59dd26420009bf6e29b94789fc2144b1b` |
| Kanagawa | `kanagawa/omarchy.webp` | `f2d49eef2ad161d9f76a0764c6c4020248b8e9e8` |
| Matte Black | `matte-black/0-ship-at-sea.jpg` | `4375ee2bdd039723d74994503700053114641b86` |
| Matte Black | `matte-black/1-dark-waters.webp` | `9f381e7dfd9e9c416c2ce5c31ccf5cbd84726f81` |
| Matte Black | `matte-black/2-dot-hands.webp` | `173269661a0cef4c8b01382cb9d655ed390181cf` |
| Nord | `nord/0-black-moon.jpg` | `55df377484f1c5aaa0a376026f21720c015d560e` |
| Nord | `nord/1-city-view.webp` | `0dbc4b9e1e43a0d539f0a2742eb0a6f435d5257f` |
| Nord | `nord/2-night-hawks.webp` | `c2849d393d6c8ecdfca08f69b85eff4bccde7939` |
| Ristretto | `ristretto/0-launch.webp` | `f3930944e5f08be9d33cbac7ace79b07ee31150e` |
| Ristretto | `ristretto/1-color-curves.webp` | `ed4920e5a025165e1a1f11ec6859bf1f5a8b4d17` |
| Ristretto | `ristretto/3-industrial-moon.webp` | `f668555de6ce56459edc0499b7e08640417cce68` |
| Rose Pine | `rose-pine/1-funky-shapes.webp` | `3b6f58cbf875df983151ef4eaa3b3c4b1a41d919` |
| Rose Pine | `rose-pine/2-dot-map.webp` | `eec20e14a77432ebdff2aebcbb01309ef8bbe759` |
| Rose Pine | `rose-pine/3-omarchy-plants.webp` | `91c0142a3802f0ddd2861f4c5e665183bf96216b` |
| Tokyo Night | `tokyo-night/0-liftoff.webp` | `fafda03778361d61a391a769c27e460c332c654c` |
| Tokyo Night | `tokyo-night/1-winding-road.webp` | `cfae8bbbe26f31fd8f9a246a7798f7d5f91df1f3` |
| Tokyo Night | `tokyo-night/4-sunset-lake.webp` | `50d87e1ba6bd0a9280bb532146eba68a2a545d6f` |

Catppuccin omits `catppuccin/1-totoro.webp` because we could not verify a separate redistribution grant for the character depicted in that still. Alongside `catppuccin/2-waves.webp`, Catppuccin bundles two Omarchy-generated mark wallpapers (`omarchy.png` on `#1e1e2e` with `#89b4fa`, and `omarchy-mauve.png` on `#101019` with `#cba6f7`) matching the stock Catppuccin palette. [Omarchy fallback generator](https://github.com/basecamp/omarchy/blob/894b1b34b3ac2a8bd2890de6c3c8c4d635d16e83/bin/omarchy-theme-bg-generate)

To use a wallpaper you have rights to use, copy the image from your Omarchy backgrounds collection to a USB drive or iCloud Drive. For the stock Catppuccin still, the source file in the pinned image collection is `catppuccin/1-totoro.webp`. On iPad, open Files → On My iPad → OPad. Create `Wallpapers/catppuccin` inside OPad, and copy your image into that folder. Return to OPad and select Catppuccin. For another theme, use its lowercase folder name in place of `catppuccin`. The first readable WebP, JPEG, PNG or HEIC file in filename order overrides the bundled image. Remove it to restore the default.

## Optional embedded userspace Tailscale (`libtailscale`)

Default OPad builds link no Go or Tailscale code. When built with `OPAD_TSNET = YES` in `Local.xcconfig`, OPad links an XCFramework built reproducibly from source using `scripts/build-tsnet-xcframework.sh`:

- Upstream repository: [tailscale/libtailscale](https://github.com/tailscale/libtailscale/tree/dacde75057ff350e146505829beff446e6823966)
- Pinned commit: `dacde75057ff350e146505829beff446e6823966`
- Source archive SHA-256: `d1f63819f16818c53c8e6be6e33a976ef977a9a492bc3d6723321beb5c11ad12`
- License: BSD 3-Clause ([included copy](Resources/Licenses/LibTailscale-BSD-3-Clause.txt))

```text
BSD 3-Clause License

Copyright (c) 2023 Tailscale & AUTHORS.
All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice, this
   list of conditions and the following disclaimer.

2. Redistributions in binary form must reproduce the above copyright notice,
   this list of conditions and the following disclaimer in the documentation
   and/or other materials provided with the distribution.

3. Neither the name of the copyright holder nor the names of its
   contributors may be used to endorse or promote products derived from
   this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO THE
IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

## Browser Shields filter lists (downloaded, not shipped)

OPad ships no filter-list text. The built-in shield (`Core/ContentBlockerRules.swift`) and the YouTube rules
(`Core/ShieldScriptlets.swift`) are written for OPad under its MIT licence. On the device, Shields downloads these
community lists from their publishers, converts them with `Core/AdblockListParser.swift` and compiles them locally;
each list stays under its own licence:

| List | Source | Licence |
|---|---|---|
| EasyList, EasyPrivacy, EasyList Cookie List | easylist.to / secure.fanboy.co.nz | GPLv3 / CC BY-SA 3.0 |
| Fanboy's Annoyance List | secure.fanboy.co.nz | CC BY 3.0 |
| uBlock filters (ads, privacy, badware, unbreak) | github.com/uBlockOrigin/uAssets | GPLv3 |
| Peter Lowe's ad and tracking server list | pgl.yoyo.org/adservers | Free for personal use |

The list is defined in `Core/FilterListCatalog.swift`. Update or inspect them from Settings › Browser.

## Screensaver effects

The screensaver effects in `Core/ScreensaverEffects.swift` are a Swift reimplementation in the style of [TerminalTextEffects](https://github.com/ChrisBuilds/terminaltexteffects) (tte), which Omarchy's screensaver runs. No tte code is included. Some default character sets and timings follow tte's effect defaults (rain, matrix, decrypt, wave and beam). tte is published under the MIT license: Copyright (c) 2023 ChrisBuilds. The MIT permission notice and disclaimer are the same as the Omarchy notice at the top of this file.

## Workspace hover preview

OPad's Waybar workspace hover preview (`shared/opad-core/src/workspace_preview.rs`, `App/WorkspacePreviewPopup.swift`) is inspired by [omarchy-spaces](https://github.com/tornikegomareli/omarchy-spaces) by Tornike Gomareli. No code from `omarchy-spaces` is included; the cross-platform layout engine and live-thumbnail popup are implemented from scratch for OPad under its MIT license.

## Android terminal, SSH, and local Linux runtime

The Android build (`android/`) uses the following open-source components under their own licenses:

- **[xterm.js](https://github.com/xtermjs/xterm.js)** and **@xterm/addon-fit** — MIT License (bundled in `android/app/src/main/assets/terminal/` with `XTERM-LICENSE` and `FIT-LICENSE`).
- **[mwiede/jsch](https://github.com/mwiede/jsch)** — BSD-3-Clause License (SSH2 PTY transport).
- **[Apache Commons Compress](https://commons.apache.org/proper/commons-compress/)** — Apache License 2.0 (streaming Arch Linux ARM rootfs extraction).
- **[Termux PRoot](https://github.com/termux/proot)** (`v5.1.107.96`) — GPL-2.0 License, plus Termux `libtalloc` (LGPL-3.0) and `libandroid-shmem` (Apache-2.0), built reproducibly from upstream source via `scripts/fetch-android-proot.sh`.

## TinyEMU (On-Device RISC-V 64 Linux Runtime)
- **Source:** https://bellard.org/tinyemu/ (Fabrice Bellard, `tinyemu-2019-12-21`, headless RISC-V 64 subset only)
- **License:** MIT (`Resources/Licenses/TinyEMU-MIT-LICENSE.txt`)
- **Networking (`slirp/`):** BSD-3-Clause (UC Berkeley / Danny Gasparovski) & MIT glue (Fabrice Bellard)

- **ruzstd** (`shared/opad-core/Cargo.toml`) — MIT License. Pure-Rust streaming Zstandard decompressor used for on-device Linux bundle installation.
