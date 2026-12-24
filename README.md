<div align="center">
  <img src="knifekwhite.png" alt="Swiss Knife icon" width="180">
  <br>
  <h1>Swiss Knife</h1>
  <p>The ultimate multi-exploit iOS customization and tweaking toolbox.</p>
  <p><b>Supported iOS Versions: iOS 15.0 – 27.3</b></p>
  <p>Fully localized across 84 languages and locales with seamless runtime support.</p>
</div>

<p align="center">
  <a href="https://github.com/werpon2k16/swiss-knife/stargazers">
    <img src="https://img.shields.io/github/stars/werpon2k16/swiss-knife?style=social" alt="GitHub stars">
  </a>
  <a href="https://github.com/werpon2k16/swiss-knife/issues">
    <img src="https://img.shields.io/github/issues/werpon2k16/swiss-knife" alt="GitHub issues">
  </a>
  <a href="https://github.com/werpon2k16/swiss-knife/releases">
    <img src="https://img.shields.io/github/v/release/werpon2k16/swiss-knife" alt="Release">
  </a>
</p>

<p align="center">
  <a href="#overview">overview</a> •
  <a href="#supported-engines--ios-versions">exploits</a> •
  <a href="#detailed-architecture--how-it-works">architecture</a> •
  <a href="#authors--credits">credits</a> •
  <a href="#license">license</a>
</p>

---

## Overview
Swiss Knife is a feature-rich, modular iOS customization toolbox designed to empower users with advanced system tweaking capabilities without requiring a full persistent jailbreak. By integrating a wide array of historical and modern kernel exploits, sandbox escapes, and container/backup injection primitives, Swiss Knife provides a unified interface for system font overwrites, icon theme customization, passcode button styling, wallpaper package deployment (`.tendies`), and full-disk diagnostics.

---

## App recovery

Cold launches first open an app recovery/startup screen. The normal interface starts
only after explicit user action and a verified startup-journal write. External package
opens save a separate copy and do not automatically apply it. See
[app recovery behavior, tests, and limitations](docs/APP_RECOVERY.md).
The protection layer also validates archive extraction, journals wallpaper editor draft
saves, preserves verified local backups, and provides conflict-aware draft restore and
export. See [coverage and limitations](docs/OPERATION_SAFETY.md). Reviewed beta builds
require explicit selection and approval of the current commit; forks are not combined
automatically. This is not system-wide safe mode, automatic system tweak rollback, or
boot-loop protection.

**Keep this outside the app:** [iPhone recovery guide / Памятка по восстановлению iPhone (EN/RU)](docs/IPHONE_RECOVERY.md).
Save a copy on a separate device before you need it. It links to Apple's official
recovery instructions and does not automate system recovery.

## Supported Engines & iOS Versions
All exploit engines and features in Swiss Knife are unified under a dynamic capability resolver supporting **iOS 15.0 – 27.3**:

| Exploit / Engine | Supported iOS Versions | Description |
| - | - | - |
| **hotd0g** | iOS 15.0 – 27.3 | AppleEvent / Shortcuts daemon based file writer. |
| **WorseQuery** | iOS 26.0 – 27.3 | Inode and file descriptor container resolution. |
| **Escape** | iOS 26.0 – 27.2 | Sandbox escape and container access primitive. |
| **Airlift** | iOS 18.0 – 27.0.1 | Network tunneling and high-speed file transfer engine. |
| **BookRestore** | iOS 17.4 – 18.7.4 / 26.0 – 26.2 | Database and book container injection. |
| **PosterRestore** | iOS 16.0 – 26.1 | PosterBoard wallpaper database injector. |
| **DarkSword** | iOS 17.0 – 18.7.1 / 26.0 – 26.0.1 | Kernel vulnerability and sandbox utility. |
| **SparseRestore** | iOS 17.0 – 18.1 | Mobilebackup2 sparse backup file injection. |
| **KFD** | iOS 16.1.2 – 16.6 | Kernel memory read/write primitive. |
| **MacDirtyCow** | iOS 15.0 – 16.1.2 | File overwrite via kernel race condition. |

---

## Detailed Architecture & How It Works

Swiss Knife is structured into several robust architectural layers:

### 1. Frontend & Localization Engine (`Core/Localization/`, `App/`)
- **SwiftUI & UIKit Integration**: Clean, fluid native UI with custom responsive card layouts, haptics, and live previews.
- **Universal 84-Locale Runtime Localization**: Uses custom bundle swizzling and `L(...)` key resolution across all 84 `.lproj` directories, ensuring zero raw strings or `(Empty string)` artifacts appear in any language. Language changes update the UI instantly without app restarts.

### 2. Passcode Editor & Theme Engine (`Features/Passcode/`)
- **Interactive Button Studio**: Fully renders individual passcode buttons (`1`-`9`, `0`, delete, cancel) with custom zoom, rotation, stretching (`stretchX`/`stretchY`), and offset controls (`verticalBlockSpacing`, `horizontalBlockSpacing`).
- **Read-only Display Safety**: Shows a local schematic comparison of current and proposed dimensions, and allows inspection/export of an unverified local display backup. Custom system resolution writes, restoration and display restarts are disabled until independent recovery is validated.
- **TelephonyUI Integration**: Automatically scans and extracts button assets from system TelephonyUI directories (`/System/Library/PrivateFrameworks/TelephonyUI.framework`), assembling custom `.passthm` archives or deploying directly.

### 3. Wallpaper & Media Engine (`Features/Wallpapers/`)
- **`.tendies` Package Installer**: Unpacks and deploys layered wallpaper packages, handling PosterBoard app hashes, collection resets, and depth layers.
- **Multi-Engine Fallback**: Automatically cascades through WorseQuery, Escape, and Jailbreak/Root engines to guarantee successful wallpaper application across supported iOS versions.

### 4. Exploit & Bridge Subsystems (`Exploits/`)
- **Low-Level C, ObjC & Rust FFI**: Interfaces directly with system daemons and sandbox boundaries using pre-compiled binaries and bridge wrappers (`AirliftFFI`, `libkfd`, `hotd0g`, `WorseQuery`, `Escape`, `SparseRestore`, `BookRestore`).

---

## Authors & Credits

### Project Author & Maintainer
- [werpon2k16](https://github.com/werpon2k16) (Werpon) — creator and maintainer of Swiss Knife; Telegram channel [@iosfreedom](https://t.me/iosfreedom).

### Base Project
- [rooootdev](https://github.com/rooootdev) and the [LARA](https://github.com/rooootdev/lara) contributors — the upstream base from which Swiss Knife was derived and extended.

### Exploits & Low-Level Research
- [opa334](https://github.com/opa334) (Lars Fröder) — kernel exploit PoC, ChOma and XPF patching frameworks, Fugu15/Dopamine primitives.
- [Ian Beer](https://github.com/ianbeer) / Google Project Zero — original MacDirtyCow (CVE-2022-46689) `vm_unaligned_copy_switch_race` PoC.
- [felix-pb](https://github.com/felix-pb) (Félix Poulin-Bélanger) — original `libkfd` kernel read/write implementation (Copyright © 2023).
- [forcequitOS](https://github.com/forcequitOS) (Taj / forcequit) — `worse_query` and `pathleak` sandbox escape for iOS 26–27 (Copyright © 2026, GPL-3.0).
- [lostfnm](https://github.com/lostfnm) (Simon Münch) — `hotd0g` exploit and low-level shim (Copyright © 2026, GPL-3.0-or-later).
- [leminlimez](https://github.com/leminlimez) — Pocket-Poster / PosterRestore, Nugget-Mobile backup layout, Cowabunga / Cardinal (MacDirtyCowSwift), Cowabunga-explore-repo icon themes (GPL-3.0 / AGPL-3.0).
- [JJTech0130](https://github.com/JJTech0130) (James Gill) — SparseRestore original restore transport (Copyright © 2024, MIT).
- [khanhduytran0](https://github.com/khanhduytran0) (Duy Tran) — SparseBox, SparseRestore modifications and path-traversal analysis (AGPL-3.0).
- [jkcoxson](https://github.com/jkcoxson) (Jackson Coxson) — idevice mobilebackup2 FFI signatures, pairing-file protocol and provider layout (Copyright © 2026, MIT).
- [alfiecg24](https://github.com/alfiecg24) (Alfie CG) — `libgrabkernel2` kernelcache extraction utilities.
- [jailbreakdotparty](https://github.com/jailbreakdotparty) — Erosion sandbox-escape integration and the PartyUI SwiftUI component library.
- htrowii — `grant_full_disk_access` and `funVnodeOverwrite2` primitives (`thanks_opa334dev_htrowii.h`).
- AppInstaller iOS — help with kernel offsets (credited by LARA).
- [0xJohnny](https://github.com/0xJohnny) — OTA Update Disabler implementation (credited by LARA).
- [roothide](https://github.com/roothide) — RootHideManagerApp architecture and process management utilities.
- Airlift contributors — Rust FFI integration and the AirLift transport engine (`AirliftFFI`).

### Libraries & Open Source
- [weichsel](https://github.com/weichsel) (Thomas Zoechling) — ZIPFoundation Swift ZIP archive library (MIT).
- [nikstar](https://github.com/nikstar) (Nikita Starshinov) — VariableBlur (MIT).
- [jtrivedi](https://github.com/jtrivedi) (Janum Trivedi) — VariableBlurView.
- [apple-oss-distributions/xnu](https://github.com/apple-oss-distributions/xnu) — XNU kernel headers and reference definitions.
- [blacktop](https://github.com/blacktop) — `ipsw` tool recommended for extracting the kernelcache.

### Catalogues, Content & Community Sources
- [SerStars](https://github.com/SerStars) — Nugget-Wallpapers wallpaper catalogue.
- [CAPlayground](https://github.com/CAPlayground) — community animated wallpaper catalogue.
- [neonmodder123](https://github.com/neonmodder123) — `theme-repo` passcode themes catalogue.
- [leminlimez](https://github.com/leminlimez) — Cowabunga-explore-repo icon themes catalogue.

### Resolution Feature References & Credits
- [Jond-ie/ResSet27](https://github.com/Jond-ie/ResSet27) — historical inspiration for the display feature (system writes are disabled in this revision).
- [sourcelocation/ResSet16](https://github.com/sourcelocation/ResSet16) — historical display feature reference (no restart or system write is available in this revision).

### Special Thanks
- [mapix3](https://github.com/mapix3) — huge thanks for helping implement the depth effect for wallpapers on iOS 27.
- The iOS Jailbreaking & Customization Community — countless testers, translators and security researchers who contributed bug reports, localizations and validation.

---

## License
Swiss Knife is released under the **GNU Affero General Public License v3.0** — see [`LICENSE`](LICENSE).

Third-party components retain their respective licenses (MIT, GPL-3.0, AGPL-3.0). Full attribution and license details are available in [`NOTICE.md`](NOTICE.md) and [`Swiss Knife/Resources/THIRD_PARTY_NOTICES.txt`](Swiss%20Knife/Resources/THIRD_PARTY_NOTICES.txt).
