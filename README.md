# hirsel-ios

Native iOS bindings, SwiftUI retained-node host, and build/run CLI for the [Hirsel](https://hirsel.ai) programming language.

Write iOS applications directly in Hirsel — compiled ahead-of-time to native `arm64` Mach-O static libraries with zero GC, deterministic ownership, and explicit capability grants (`Foreign[ios.Ios]`, `Dir`, `Clock`, `Tasks`).

## Architecture

```
+-------------------------------------------------------------------+
|  Hirsel App  (dedicated pthread running hirsel_app_main)          |
|    main(app: Foreign[ios.Ios], docs: Dir, clock: Clock, tasks)    |
|      |-- ios.render(session, tree)    -> non-blocking hios_commit |
|      |-- ios.haptic(session, style)   -> non-blocking hios_commit |
|      |-- ios.next_event(session, ms)  -> waits hios_next_event    |
+-------------------------------------------------------------------+
                 |  libhirsel_ios_bridge.a (pure C11, FFI-3)  |
                 v  ring buffers + wake callback              v
+-------------------------------------------------------------------+
|  SwiftUI Host (Thread 0 / CFRunLoop)                              |
|    HirselApp.swift -> HirselProtocol.swift -> HirselRenderer.swift|
|    Decodes compact binary UI trees into native SwiftUI views      |
|    Pushes taps, text edits, toggles, tabs, and lifecycle events   |
+-------------------------------------------------------------------+
```

### Why this design fits Hirsel's runtime & FFI rules

- **No C-to-Hirsel callbacks (FFI-1 / R5)**: Hirsel drives the loop by pulling events via a `waits` FFI call (`hios_next_event`) and pushing binary UI/haptic commands via a non-`waits` FFI call (`hios_commit`).
- **FFI-3 compliant C11 bridge**: `bridge/hirsel_ios_bridge.c` compiles into static archives for `aarch64-apple-darwin`, `aarch64-apple-ios-sim`, and `aarch64-apple-ios` with zero ObjC/Swift dependencies, zero static constructors, and SHA-256 pins in `package/hirsel.toml`.
- **Two dedicated threads**: UIKit/SwiftUI owns Thread 0 (`CFRunLoop`), while Hirsel's runtime runs on a dedicated pthread via `hirsel build --staticlib` (`hirsel_app_main`).
- **Crash-safe sandbox storage**: `HirselApp.swift` binds `XDG_DATA_HOME` to the iOS app container's `Documents/` directory and `XDG_CACHE_HOME` to `Caches/`, so Hirsel's `Dir` capability (`--dir xdg-data:<app>`) persists data natively with `O_RESOLVE_BENEATH` and `F_FULLFSYNC`.

## Repository Layout

- [`bridge/`](bridge/) — Pure C11 command/event broker (`hirsel_ios_bridge.h`, `hirsel_ios_bridge.c`, `build.sh`).
- [`package/`](package/) — Hirsel `ios@1` library package (`ui`, `protocol`, `native`, `ios`, and unit tests).
- [`host/`](host/) — Native SwiftUI & MetalKit host (`HirselApp.swift`, `HirselProtocol.swift`, `HirselRenderer.swift`, `HirselMetalView.swift`).
- [`cli/`](cli/) — Local toolchain bootstrapper (`setup-toolchain.py`) and bundler CLI (`hirsel-ios`).
- [`examples/counter-notes/`](examples/counter-notes/) — Two-tab **Counter & Notes** iOS app written in Hirsel with sandbox `Dir` persistence and unit tests.
- [`examples/metal-studio/`](examples/metal-studio/) — Real-time 60 FPS **Metal Studio** GPU graphics app (SDF raymarching, indexed 3D mesh with depth buffer, and fluid plasma shaders) driven by Hirsel.

## Quick Start

```bash
# 1. Run Hirsel unit tests for the ios package and example apps
./.toolchain/hirsel test ./package --grant Foreign=ios@1/ios/Ios
./cli/hirsel-ios test ./examples/counter-notes
./cli/hirsel-ios test ./examples/metal-studio

# 2. Build & run Counter & Notes in the iOS Simulator
./cli/hirsel-ios run ./examples/counter-notes

# 3. Build & run Metal Studio (60 FPS Metal GPU) in the iOS Simulator
./cli/hirsel-ios run ./examples/metal-studio
```

### Rebuilding the C Bridge

If you modify `bridge/hirsel_ios_bridge.c`, rebuild the target archives and update their SHA-256 pins in `package/hirsel.toml`:

```bash
./bridge/build.sh
```
