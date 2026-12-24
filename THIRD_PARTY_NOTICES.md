# Licensing and third-party notices

This repository publishes application source and a selected demo GIF. Downloaded model weights, Linux images, third-party checkouts, compiled libraries and full recordings are not included.

## Original application source

`App/BonsaiLinux.c` declares **GPL-3.0-or-later** in its SPDX header. The [GPL version 3 text](LICENSES/GPL-3.0.txt) is included for that component. A repository-wide license for the remaining original application source has not been specified; the upstream model license below is not a blanket license for the app.

The demo GIF is derived from the project's physical-device recording; [media notes](docs/media/README.md) identify the source and selected windows.

## LinuxRunner / iSH

The build pins [LinuxRunner](https://github.com/mxhm11cr/LinuxRunner) at `e3bcd4e1a65609526f8053fe574709c910034213`. Its [license declaration](https://github.com/mxhm11cr/LinuxRunner/blob/e3bcd4e1a65609526f8053fe574709c910034213/LICENSE.md), [source-distribution notes](https://github.com/mxhm11cr/LinuxRunner/blob/e3bcd4e1a65609526f8053fe574709c910034213/SOURCE_DISTRIBUTION.txt) and [third-party notices](https://github.com/mxhm11cr/LinuxRunner/blob/e3bcd4e1a65609526f8053fe574709c910034213/THIRD_PARTY_NOTICES.md) remain authoritative for those sources. The upstream [iOS additional terms](LICENSES/iSH-iOS-exception.txt) are reproduced unchanged.

The Alpine packages installed into a locally built guest image retain their own package licenses. No guest image or precompiled application is distributed in this repository.

## Model documentation and metadata

Files under `Models/` are upstream documentation, license text, a chat template, metadata and pinned checksums associated with [AtomicChat's checkpoint](https://huggingface.co/AtomicChat/Ternary-Bonsai-2.5-27B-Uncensored-GGUF) and the [PrismML base/projector repository](https://huggingface.co/prism-ml/Ternary-Bonsai-2.5-27B-GGUF). `Models/LICENSE` reproduces the upstream Apache 2.0 license. These model materials retain their upstream notices; the weights themselves are downloaded separately.

## Other build dependencies

The pinned llama.cpp fork, SwiftBash/SwiftScript, App Xplorer and their transitive packages retain their own upstream licenses. See [RUNTIMES.md](RUNTIMES.md), the setup scripts and `Package.resolved` for source/version references. KHComponents is a separate, currently private dependency and is not redistributed here; building requires authorized access to that package.
