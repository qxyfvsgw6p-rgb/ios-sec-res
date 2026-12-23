# IOSATest — iPadOS 27.2 device-test harness (research)

Minimal UIKit test app used for **benign** on-device reachability/behavior checks of
`IOSurfaceAccelerator` (private framework `IOSurfaceAccelerator.framework`,
IOKit provider `AppleM2ScalerCSCDriver`, user client `IOSurfaceAcceleratorClient`) on an
iPad Pro 11-inch (M4, `iPad16,3`, `t8132`) running iPadOS **27.2 (24B115)**.

> Status: baseline Stage-1 only. It performs normal, benign calls only:
> direct IOKit open + selector 5 (`GetID`), private-framework symbol probe (+ Create/GetID if
> exported), and public `IOSurface.framework` creation of two 64x64 BGRA surfaces.
> No out-of-bounds parameters, no stress/fuzz, no kernel writes.

## What it does

On launch it runs a small test sequence on a background queue, shows the log in a `UITextView`,
writes it to `Documents/stage1_app_result.txt`, and emits `NSLog` lines prefixed `[IOSATest]`
to the unified log.

## Build (unsigned, arm64)

`.github/workflows/build.yml` runs on `macos-15-intel` (GitHub's arm64 macOS runners were
capacity-constrained in late 2026) and produces an **unsigned** IPA artifact
`IOSATest-unsigned-ipa` (compiled with `xcrun --sdk iphoneos clang`, no code signing).
The app is intentionally unsigned in CI; the IPA is then signed on the host with the device
owner's Apple ID (iLoader) and installed on the device.

## WQ File Browser

`filebrowser/` contains a separate, custom file-browser app that packages the worse_query
sandbox escape. It supports browsing container categories, creating/editing files, copy/paste,
export/share, rename and delete. See [filebrowser/README.md](filebrowser/README.md) for
requirements (notably: install with iLoader or AltStore Classic so the App Group entitlement is
preserved) and build details (`macos-15-intel` runner).

## Install (on device)

1. Download the `IOSATest-unsigned-ipa` artifact from the latest Actions run.
2. In iLoader (already configured with the developer's Apple ID), select the IPA and install it.
3. Launch **IOSATest** on the iPad. It runs the baseline probe and leaves the result in
   `Documents/stage1_app_result.txt` (also visible on screen and in the unified log).

## Result retrieval

- `pymobiledevice3 apps pull --documents com.iosaresearch.iosatest /Documents/stage1_app_result.txt <local>`
- or `ipsw idev syslog` filtered on `IOSATest`.

## Notes

- Bundle id: `com.iosaresearch.iosatest` (adjust `app/Info.plist` if needed).
- The app links only UIKit / Foundation / CoreFoundation. IOKit, IOSurface and
  IOSurfaceAccelerator are loaded at runtime via `dlopen`/`dlsym` to keep the build simple
  and to probe which symbols are actually exported on 27.2 (24B115).
- This repository is a device-test workspace; findings live in the private research notes of
  the project, not here.
