# Embedded runtime sources

Third-party sources and generated binaries live in ignored `Vendor/`; they are fetched/rebuilt by the checked-in setup scripts. No model weights, Linux image, downloaded package, or compiled library is tracked in this repository.

| Component | Source | Pin / use |
| --- | --- | --- |
| LinuxRunner / iSH | https://github.com/mxhm11cr/LinuxRunner | `e3bcd4e1a65609526f8053fe574709c910034213`; ARM64 interpreter and Linux syscall layer, `jit=false`, `jit_emit=false` |
| Alpine minirootfs | https://dl-cdn.alpinelinux.org/alpine/v3.23/releases/aarch64/alpine-minirootfs-3.23.8-aarch64.tar.gz | SHA-256 `3f1bd6811370264cc363bb991ff15ac67621b239ea6e25ff2eb22af3d0641473` |
| Alpine packages | https://dl-cdn.alpinelinux.org/alpine/v3.23/ | Python 3.12.16, pip 25.1.1, Go 1.25.10, GCC 15.2.0, Lua 5.4, TinyCC 0.9.27_git20250619 plus dev/static support, make and dependencies |
| SwiftScript | https://github.com/Cocoanetics/SwiftScript | Through `BashSwiftScript` and the checked-in Xcode package lock |
| libarchive | Apple's system `libarchive.tbd` | Used by upstream fakefs import; public libarchive headers are a Mac build prerequisite |

LinuxRunner's [license](https://github.com/mxhm11cr/LinuxRunner/blob/e3bcd4e1a65609526f8053fe574709c910034213/LICENSE.md), [iOS exception](https://github.com/mxhm11cr/LinuxRunner/blob/e3bcd4e1a65609526f8053fe574709c910034213/LICENSE.IOS), [source distribution notes](https://github.com/mxhm11cr/LinuxRunner/blob/e3bcd4e1a65609526f8053fe574709c910034213/SOURCE_DISTRIBUTION.txt), and [third-party notices](https://github.com/mxhm11cr/LinuxRunner/blob/e3bcd4e1a65609526f8053fe574709c910034213/THIRD_PARTY_NOTICES.md) remain in the pinned checkout. The new C embedding bridge is GPL-3.0-or-later. A redistributed build must include the corresponding source and license notices for its GPL components and installed Linux packages; published verification used a development build signed onto a paired test device.

The current seed includes a warmed Go standard-library cache. A fresh source build obtains package versions currently served by the pinned Alpine branch; that package feed can receive updates. It is not a byte-identical reproducible root image. The base download hash and interpreter commit are pinned, and packaging validates the complete gzip stream before exposing the finished archive. A build lock prevents simultaneous seed writers.

Linux root state is separate from Documents/Workspace and is excluded from backup. Development roots from earlier failed seed versions are preserved; the current seed imports into `Application Support/LinuxRoot-v2`. Upgrading the app preserves workspace files, chat history and model weights.

The Anagram/iKyle.me development-server experiment additionally installs the pinned Flask/site packages in `Scripts/site-server-requirements.txt` from an offline wheelhouse. They are not part of the bundled seed. See [PYTHON-SERVERS.md](PYTHON-SERVERS.md). The app uses App Xplorer Server from `Vendor/AppXplorer/server` (tested commit `79fd46f41c09cf2dfaa3f56bb5e53bf833ef8bda`) only when launched with `--app-xplorer`, routed through its existing loopback listener.

`Resources/managed-process.py` is bundled application source, installed into the private guest root on first process-tool use. It uses the existing CPython standard library (fork/setsid, subprocess, select, signals and files); no extra runtime dependency is required for managed processes. Process histories/logs live separately under `/var/lib/bonsaipad/processes`.
