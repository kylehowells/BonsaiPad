# Verification snapshot

Last physical-device verification: **26 November 2026**, on an M1 iPad Pro with 16 GB RAM running iPadOS 18.6. This is a record of observed development builds, not a claim that every later toolchain/device combination has been tested.

## Verified on the iPad

| Area | Observed behavior |
| --- | --- |
| Local inference | AtomicChat Ternary Bonsai 2.5 27B, all 65 requested layers offloaded to Metal; lossless PQ2 packing and optional compatible MTP head |
| Agent loop | Real model/tool/result turns; persistent workspace; explicit user Stop; no fixed round limit |
| Files | Expandable folders, canonical paths with spaces, rename/delete/info, recursive folder size, image/document previews and SVG Image/Code modes |
| Scripts | CPython standard library including SQLite/subprocesses, Lua, Go, GCC/TinyCC, make and interpreted SwiftScript |
| Browser | Local HTTP assets/fetch, live JavaScript tools, console/errors, WebKit snapshots returned to the vision model |
| Chat | Image attachments, full-screen image viewing, persistent timestamps and bottom-following through streaming/layout changes |
| Servers | Anagram and the iKyle.me Flask blog inside the embedded Linux environment; blog index/search/feeds and admin editing/attachments |
| Process management | Start/status/logs/stop/list, retained exit codes, rotating logs, cancellation isolation and restart after explicit stop |

The blog's managed start call returned in **0.832 seconds**; its separate HTTP-readiness check took 13.148 seconds. A foreground command timeout did not stop the server. Explicit process stop reported exit -15 and closed its HTTP listener; a new start restored the admin panel. Temporary admin-test drafts were removed without publishing. Setup and these control checks used the actual agent tool parser/executor without model generation; separate coding demos used the real local model.

## Matched generation benchmark

Same 471-token coding prompt, 256 greedy output tokens, 16K context, batch 128, microbatch 64, four CPU threads, Flash Attention, FP16 cache and all layers requested on Metal. Three runs per configuration; steady is the mean of runs two and three.

| Configuration | Run 1 | Run 2 | Run 3 | Steady tok/s |
| --- | ---: | ---: | ---: | ---: |
| Original runtime, PTQ1 | 5.54 | 4.53 | 4.51 | 4.52 |
| New runtime, PTQ1 | 5.56 | 4.68 | 4.59 | 4.63 |
| New runtime, PQ2 | 6.18 | 5.60 | 5.63 | 5.61 |
| PQ2 with experimental coefficient kernel | 6.40 | 5.57 | 5.54 | 5.55 |
| PQ2 plus MTP | 6.74 | 6.19 | 6.01 | **6.10** |

The selected configuration improved steady decode by **35%** over the original baseline. All 15 runs produced the same 256-token output; every MTP run proposed 124 drafts and accepted 120. Thermal state was nominal. The experimental coefficient kernel did not improve sustained M1 performance and remains disabled.

On an M1 Max, the shared native adapter measured steady PQ2 at 16.30 tok/s and PQ2+MTP at 17.97 tok/s, with identical token IDs. These short-context comparisons are distinct from full agent runs: real page generation took minutes, and earlier long-context baseline turns were around 3.55–4.35 tok/s. Prompt processing, tool execution and image encoding add latency.

## Model and cache checks

- The independent converter checked all 26,869,760,000 converted values against both C reference decoders; all 851 native output tensors matched the independent conversion.
- The optional MTP file preserves the uncensored target and adds 15 compatible base-model prediction-head tensors. It is locally assembled; see the model manifest and README for pinned hashes and sources.
- Exact evaluated prompt prefixes are reused. A physical follow-up reused 428/449 tokens and needed about 0.9 seconds of prefill in the MTP check. Changed prefixes reset the cache.
- Physical vision checks identified a supplied image and inspected a live Preview snapshot. Image-bearing histories currently rebuild context and use ordinary target decoding.

## Demo scope

The continuous scroll-fixed tic-tac-toe recording is 16m32.2s. The request supplied detailed implementation guidance and browser-test move sequences. The model created/revised the page, tested it through live DOM clicks, inspected logs, took a snapshot and completed its visual assessment. No follow-up request or external edit of the game was used during that take.

The 30-second social edit and the README's selected 15-second GIF accelerate generation/waiting and retain normal-speed gameplay within the selected windows. Their counters refer to the original recording. See [media provenance](docs/media/README.md); this is a demo, not a capability benchmark or real-time performance claim.

## Automated checks

The 39-test simulator suite passed on the development toolchain. Three focused managed-process tests passed again after a log-format correction. Coverage includes tool parsing, path/symlink validation, real HTTP/WebKit, script execution and timeout recovery, process-group shutdown/descendants, nonzero exits, bounded rotating logs, stale-session handling, attachments/snapshots, file operations and chat scrolling. Simulator results do not establish physical-device inference speed.

## Limits and reproduction

- This is interpreted ARM64 Linux userspace with syscall compatibility, not a booted kernel or hardware VM. Arbitrary Linux packages are not guaranteed to work.
- Interactive PTYs, automatic process restart and persistent iPadOS background execution are not implemented. App exit ends guest processes; old active records become interrupted.
- Context is 16K with a distinct 4K per-reply output budget. An 8 GB iPad configuration has not been verified.
- Heavy admin pages and vision processing need longer deadlines than lightweight readiness probes.
- Raw development recordings, logs, datasets and generated test artifacts are intentionally outside Git. Model weights and runtime binaries are obtained separately.

Build instructions, pinned dependencies, tool launch flags and benchmark reproduction are in [README.md](README.md), [RUNTIMES.md](RUNTIMES.md) and [PYTHON-SERVERS.md](PYTHON-SERVERS.md).
