# BonsaiPad

**An offline coding agent and web-development workspace for iPad.**

Chat with a local 27B model, let it write and run code, and try the results in a live browser—all on the iPad. The app, shown as **Bonsai Workshop** in the recording, combines a chat pane with tabs for files, Preview, browser logs, a terminal and model controls. Once the model and runtime assets are installed, inference and the bundled coding tools work offline.

## Demo

![BonsaiPad generating a tic-tac-toe game, playing it through live JavaScript tools, inspecting browser logs and taking a screenshot on an M1 iPad Pro](docs/media/bonsaipad-demo.gif)

*15-second excerpt from the physical iPad demo: code generation, game testing, then screenshot inspection. Generation is accelerated; the game interactions retain normal speed. The original elapsed-time counter is preserved and jumps between the selected moments.*

The local agent writes the game, opens Preview, injects JavaScript to play and test it, checks browser logs, and captures a screenshot for its vision model. The [demo media notes](docs/media/README.md) describe the recording and GIF export.

Read the accompanying article: [Offline Coding Agent on iPad](https://ikyle.me/blog/2026/offline-coding-agent-on-ipad).

## What it can do

- **Create and edit a workspace:** browse folders, edit source, view images/SVGs/documents, and share files through the iPad Files app.
- **Run real scripts and compilers:** CPython with SQLite and subprocesses, Lua, Go, GCC/TinyCC and make inside interpreted Alpine ARM64 userspace, alongside SwiftBash, JavaScriptCore and SwiftScript.
- **Build and debug websites:** localhost HTTP Preview, live DOM/JavaScript tools, browser console/error logs, and screenshots fed back to the local vision model.
- **Keep development servers running:** managed background processes with start/status/logs/stop/list actions. Flask sites, including the iKyle.me blog, have been tested on-device.

This is a development prototype tested on Kyle's **1 TB M1 iPad Pro with 16 GB RAM, running iPadOS 18.6**. Operation on an 8 GB iPad has not been established. The app uses the AtomicChat Ternary Bonsai 2.5 27B Uncensored checkpoint through PrismML's Metal-enabled llama.cpp fork, with lossless PQ2 packing and an optional compatible MTP prediction head. The matched short-context benchmark reaches about **6.1 tokens/second**; see [measured performance](#speed-experiments) for workload and limitations.

[Build and run](#build-and-run) · [Local Python servers](PYTHON-SERVERS.md) · [Runtime sources and licenses](RUNTIMES.md) · [Device verification](STATUS.md)

## Build and run

Clone the repository on a Mac with Xcode and an Apple development signing setup:

```sh
git clone https://github.com/kylehowells/BonsaiPad.git
cd BonsaiPad
```

**Build dependency:** the UI uses [KHComponents](https://github.com/kylehowells/KHComponents), which is currently a private repository. Building this app requires authorized access to that package. This source release is not yet a self-contained public build.

If you have access, clone KHComponents into `Vendor/KHComponents` (or provide a local link there). Setup fetches the public [App Xplorer Server](https://github.com/kylehowells/App-Xplorer/tree/master/server) and the remaining dependencies under ignored `Vendor/`. Model weights are downloaded separately and are excluded from Git.

1. Run `Scripts/setup.sh` (Xcode 26.6 / Swift 6.3.3, XcodeGen, CMake, Ninja, Meson, and libarchive development headers). This builds the speculative driver and Linux interpreter as static iOS/simulator XCFrameworks. Linux setup downloads an Alpine image and packages on the Mac; allow several minutes for its first Go cache preparation.
2. Open `BonsaiPad.xcodeproj`. Select your own development team in Signing & Capabilities; no team is preconfigured.
3. Run the Release scheme on the iPad. The intended build requests Increased Memory Limit and Extended Virtual Addressing.
4. In **Model**, choose **Download models**. The app downloads both pinned GGUF files directly from Hugging Face, verifies their SHA-256 checksums, and stores them in Application Support (excluded from backup). Progress and resumable background downloads are supported.
5. Choose **Load model**, then ask the chat to make a page or game. First load prepares and checks a faster lossless packing on-device; allow 7.6 GB of additional free storage. The original file is retained for fallback. No remote inference API is used.

For a paired physical iPad, set your own signing/device identifiers before using the deployment helper:

```sh
export BONSAI_DEVICE_ID='<identifier from xcrun devicectl list devices>'
export BONSAI_DEVICE_UDID='<paired device UDID used by Xcode>'
export BONSAI_DEVELOPMENT_TEAM='<your development team ID>'
Scripts/deploy.sh --download-model --run-demo --shell-test
```

The helper builds, installs, starts downloads, tests the shell, and submits the tic-tac-toe demo request. A normal launch has no automatic demo or downloads. Local device identifiers and signing configuration belong in your shell or ignored `.env` files; the script reads the environment and does not source `.env` automatically.

For faster setup from this Mac, run `python3 Scripts/serve-models.py`, then choose **Download from Mac…** in the app's Model tab. Use `http://your-mac.local:8766/` (or the Mac's LAN address). Allow Local Network access when iPadOS asks. The mirror exposes only the two public GGUF files, supports HTTP range requests, and uses the same pinned hashes as Hugging Face. Stop it with Control-C when setup is complete. The launch equivalent is `--model-mirror http://your-mac.local:8766/ --run-demo`.

The Mac copies of the weights are in `Models/`; `Scripts/download-models.sh` reproduces the original checkpoint and projector. They are excluded from Git and are not bundled in the app. The mirror also serves the locally assembled MTP build when present; choose **Download MTP build** in its address dialog, then enable **MTP speculative decoding** and reload.

Build products, downloaded dependencies/weights, and generated `Evidence/` / `Experiments/` verification outputs are excluded from Git. Existing local evidence is retained on disk; the repository checkpoint contains the application source, project configuration, scripts, and documentation.

## Workspace

- Chat sits on the left; KHComponents `KHSmoothTabsViewController` supplies the browser-style right-hand tabs. Message headers show the type on the left and local creation time, including seconds, on the right. Times persist through streaming and history reloads; older messages without a recorded time show “—”. Chat follows the latest output across streaming, tool/image results and keyboard/size changes. Scroll up to read older messages; **Latest ↓** returns to the bottom and resumes following. New requests resume following automatically.
- **Files** shows the contents of `Documents/Workspace` as an indented folder tree. Tap a folder's row to expand/collapse it; tap a file to edit text, view images, or preview documents and media with native Quick Look. Images expand from their thumbnail into the full-screen KHComponents viewer. SVGs default to a rendered image with an **Image / Code** switch; code edits can be previewed without saving, and remain in the editor when switching back. Unsupported files show type/size details and can be shared to another app. Press and hold a file or folder for native **Info**, **Rename**, and **Delete** actions. Info displays metadata in the content pane, including recursive folder size (nested and hidden files, without following symbolic links); Rename preserves an open draft and expanded folders, and Delete asks for confirmation. Existing names are never overwritten, and link operations affect the link itself. Folder navigation preserves the current editor text, and expansion state survives Refresh. The workspace is also available through iPad Files / Finder file sharing.
- **Preview** accepts workspace paths or loopback HTTP URLs (for example `http://127.0.0.1:5001/` for an in-app Python server). It uses WKWebView and an in-process HTTP server bound to `127.0.0.1:8787`. Relative CSS, images, scripts, and browser fetch requests resolve as ordinary HTTP resources. HTML and JavaScript execute inside WebKit.
- **Browser Logs** sits beside Preview and shows its console messages, JavaScript exceptions, unhandled rejections, navigation/resource failures, and local HTTP requests. It updates live and excludes model/runtime output.
- **App Console** retains application diagnostics and llama.cpp generation logs.
- **Terminal** and the agent share SwiftBash, JavaScriptCore `node`, interpreted `swift` / `swift-script`, and Linux commands. `python3`, `lua`, `go`, `gcc`, `tcc`, `make`, and `pip3` execute in the no-JIT ARM64 Linux interpreter. Use `linux -c 'commands'` for an ordinary Linux shell with subprocesses, pipes, and Linux binaries.
- **Model** manages downloads, loading, and optional medium-effort reasoning. Reasoning is off initially to reduce latency during the demo.

The SwiftBash mount table and ShellKit sandbox share one path mapping. Its `/workspace` and `/tmp` are writable; other host paths and SwiftBash network requests are denied. Linux has a separate writable Alpine root in Application Support, with only `Documents/Workspace` explicitly bound at `/workspace`. Its `/tmp` is separate from SwiftBash's `/tmp`. Linux sockets can use the network when code or a package manager explicitly requests it. The included toolchain, model, generated sites, and standard-library Python scripts work offline. The app's preview server and editor validate canonical workspace paths. Terminal and agent work are serialized for one local session.

## Local Python websites

The physical iPad now runs both Anagram and the iKyle.me Flask blog inside its Linux environment, with offline-installed dependencies and local SQLite databases. See [PYTHON-SERVERS.md](PYTHON-SERVERS.md) for setup, launch commands, Preview addresses, verification and the opt-in App Xplorer debugging bridge.

## Script runtimes

Examples for Terminal or the agent's `bash` tool:

```sh
python3 'Runtime Examples/build page.py'
swift -e 'print([1, 2, 3].reduce(0, +))'
lua -e 'print(6 * 7)'
go run 'Runtime Examples/hello.go'
linux -c 'gcc "Runtime Examples/hello.c" -o /workspace/hello && /workspace/hello'
linux -c 'apk add --no-network /workspace/packages/example.apk'
```

Python is full Alpine CPython with its standard library (JSON, CSV, SQLite, pathlib, subprocess, etc.). Additional Python packages can be installed into the guest; wheels must match Linux ARM64 / musl, and some extensions need a working compiler plus compatible system calls. `swift` is Cocoanetics SwiftScript's language subset, not Apple's compiler or SwiftUI. `node` remains the lightweight JavaScriptCore adapter; there is no bundled Node/npm installation.

LinuxRunner executes Linux ARM64 instructions and implements Linux system calls in-process. It is **Linux userspace, not a booted Linux kernel or hardware VM**. Compatible Alpine packages can be installed with `linux -c 'apk add …'` while online, or from local `.apk` files offline. This does not imply every package, service, compiler, or syscall will work. Guest execution is slower than native code. Foreground commands have a 120-second limit, bounded captured output, and process-group cancellation. The agent’s `process` tool starts managed background jobs with status, rotating logs, and explicit stop. Chat Stop cancels foreground work while managed services remain available. Interactive PTYs and automatic server restart are not implemented. Servers require the app to remain active; see the local-server setup above. Stop cancels the running command. A guest PID 1 failure requires restarting the app rather than terminating the app process.

The ~140 MB compressed seed image is bundled for offline first use and imports to roughly 460 MB on disk; it is excluded from Git along with compiled libraries. Its Go cache is prepared on the Mac. `Scripts/build-linux.sh` reproduces the pinned interpreter and builds a seed with Python, pip, Lua, Go, GCC, make, and TinyCC including its development/static runtime files. The interpreter source is [LinuxRunner](https://github.com/mxhm11cr/LinuxRunner), pinned at `e3bcd4e1a65609526f8053fe574709c910034213`. LinuxRunner/iSH's GPL and iOS distribution exception apply; upstream license/source links are recorded in `RUNTIMES.md`.

The local `unkernel` example is a real Linux kernel in WebAssembly, but it requires JSPI. The physical iPad on iPadOS 18.6 reports both `WebAssembly.Suspending` and `WebAssembly.promising` unavailable, so it cannot boot that project unchanged. WasmerShell's current iOS package requires iOS 27. The local SwiftPython example is an old macOS Python bridge, and micropython-wasm is a limited MicroPython WASI binary plus a desktop Wasmtime host; neither supplies a ready full CPython environment on this iPad.

## Runtime and agent

- llama.cpp: `PrismML-Eng/llama.cpp`, tag `prism-b12178-03ec600`, commit `03ec60072cdd32a03ae931969af62e57bfb0c8dc`; matching official iOS XCFramework. Generated runtime files under `Vendor/` can be recreated with the setup scripts.
- SwiftBash: `94d85a9b9de6d756869ea1efdf498ac791e6c8f1`; transitive package versions are recorded by Xcode's `Package.resolved`.
- SwiftScript is integrated through SwiftBash's `BashSwiftScript` product and shares ShellKit's IO/path/sandbox context. LinuxRunner is linked with JIT and native code emission disabled.
- KHComponents is supplied separately at `Vendor/KHComponents`; see the access requirement above.
- Model manifest and checksums are in `App/ModelStore.swift` and `Models/SHA256SUMS`.
- Inference starts with one sequence, 16K total context (separate from the 4K per-reply output budget), 128-token prompt batches, 64-token microbatches, FP16 cache, and all layers requested on Metal. Generation is streamed and cancellable. Exact evaluated prefixes are reused across turns; an edited or changed prefix clears the cache. The runtime records prompt size, reused tokens, prefill duration, generation rate, and app memory availability.
- MTP uses one draft token with minimum confidence 0.6, a shared target model, and one recurrent-state rollback snapshot. Every proposed token is checked with the target sampler. Rejected drafts are removed from both contexts. The driver preserves prefix reuse and enforces the output budget. This uses the fork's common speculative implementation, not DSpark or a remote drafter.
- The loop renders the model's ChatML / Qwen tool format, executes `bash`, `process`, `preview`, `preview_js`, `preview_snapshot`, or `browser_logs`, feeds tool responses back, and continues until the model finishes or the user presses Stop. Send becomes an enabled Stop button while the agent is busy, including during tool execution; there is no fixed round cap. Output budget is 4K per step. Context overflow is reported explicitly; New chat resets history.

## Managed background processes

The `process` tool accepts `action=start|status|logs|stop|list`. Start takes a foreground Linux `command` and an optional existing workspace `directory`, then promptly returns a stable id. Other actions use that id; logs also accepts `lines` (1–200, default 60). Use list to recover ids after a stopped chat. No `&`, `nohup`, PID files or output redirection are needed. The supervisor redirects stdin, captures stdout/stderr, and sets `PYTHONUNBUFFERED=1`.

Start/status do not assert HTTP readiness. Check the local URL separately with a bounded request, inspect logs if necessary, then call Preview. Managed jobs survive tool completion, unrelated foreground timeout/cancellation and chat Stop. Explicit stop sends SIGTERM to the process group and escalates after two seconds, including descendants. Completed jobs retain exit codes and recent logs. Eight jobs may be active; the newest 32 histories are retained, each with at most two 512 KiB log files. Returned logs are bounded as well.

App termination ends guest execution. A new app session reports old active records as interrupted and never signals stale PIDs. This is process management inside the embedded interpreter, not iPadOS background execution. See [PYTHON-SERVERS.md](PYTHON-SERVERS.md) for the blog example.

## Live Preview JavaScript

The agent's `preview_js` tool executes an async JavaScript function body in the current Preview page's main frame and page world. It shares the site's real `window`, DOM, globals and app state; it does not run in the JavaScriptCore `node` adapter. Open a page with `preview` first. Use `return` to send back a JSON-compatible value and `await` for promises, fetches or animation/test delays:

```javascript
document.querySelector('#increment').click();
const data = await (await fetch('./data.json')).json();
return {
  count: document.querySelector('#count').textContent,
  answer: data.answer,
  color: getComputedStyle(document.body).backgroundColor
};
```

A single immediately invoked function expression, such as `(async()=>{ return await fetch("./data.json").then(r=>r.json()); })()`, is also accepted: its promise is awaited and its result returned. An isolated JavaScriptCore context validates that form without executing it; actual code still runs once in WebKit, and ordinary multi-statement bodies keep their existing behavior.

Tool calls use `<function=preview_js>` with `<parameter=script>`. Results are JSON containing `ok`, the page URL/title, and either `result`/`resultType` or an `error` with message and stack. Console output and results also appear in **Browser Logs**. Exceptions, rejected promises and syntax errors return to the model so it can repair the page and try again. Native WebKit injection works without requiring the page to allow `unsafe-eval` in its Content Security Policy.

The default deadline is 10 seconds, including waiting for an in-progress page load. Navigation, web-process exit and agent cancellation release pending tool calls. A timeout stops waiting; it cannot forcibly interrupt JavaScript that has already started. Reopen Preview to reset a stuck page. Scripts are limited to 64 KB; results over 16K characters return valid JSON with `truncated: true` and a preview. Return focused text/objects rather than an entire DOM node. Use properties on `window` for state that should persist across tool invocations; declarations inside one tool body are local to that invocation.

## Images and Preview snapshots

Bonsai 2.5 is multimodal. **＋ Image** in the chat composer accepts up to four images from Photos or Files. Attachments show removable thumbnails before sending, remain visible in the transcript, and zoom from the tapped thumbnail into the full-screen KHComponents image viewer, with pinch zoom and swipe dismissal. Image-only messages work. Imported images are oriented correctly, resized to a maximum 1280-pixel edge, and saved as local JPEGs in `Documents/Attachments`; chat JSON stores descriptors rather than embedded image bytes. Existing text-only conversations remain readable.

The agent's parameterless **`preview_snapshot`** tool selects Preview and captures the live WKWebView viewport. Its tool result includes an actual image attachment, which is sent through the vision encoder on the next model turn. The agent can combine snapshots with `preview_js` to inspect appearance, interact, scroll and capture again. Snapshots show the visible viewport rather than the entire document. Browser Logs records captures and failures. A 10-second deadline, cancellation, navigation and web-process exit release pending captures.

The matching 629 MB Q8 projector is downloaded and verified separately. The native runtime loads it lazily into Metal on the first image request and retains it until model reload/unload. Vision uses the pinned fork's `mtmd` encoder and multimodal positions, with a maximum 512 image tokens per attachment. Image-bearing histories currently rebuild their context and use ordinary target decoding; text-only chats retain prefix caching and optional MTP. Start a new chat to clear accumulated images when nearing the 16K context limit. No external vision API is used.

Physical M1 iPad checks correctly identified an attached green circle, and the agent used `preview` → `preview_snapshot` to inspect a page without reading its HTML. Evidence is retained locally under ignored `Evidence/Vision/`.

`Documents/Diagnostics` contains `conversation.json`, `status.json`, `memory.txt`, `download-status.txt`, `console.log`, `runtime.log`, and optional device test reports. These are useful for collecting evidence via `devicectl device copy from --domain-type appDataContainer --domain-identifier me.ikyle.BonsaiPad`. Development launch flags include `--verify-models --load-model`, `--cache-test`, `--files-test`, and `--capture-ui`. Browser interaction testing uses `--browser-test` plus a staged `Documents/Diagnostics/browser-test.js`; the reusable game check is in `Scripts/browser-game-test.js`.

## Speed experiments

The matched iPad test uses a fixed 471-token coding prompt, 256 greedy output tokens, 16K context, and three runs per configuration. Mean generation rate of runs 2–3: original runtime/PTQ1 **4.52 tok/s**, new runtime/PTQ1 **4.63**, new runtime/PQ2 **5.61**, and PQ2 plus MTP **6.10**. That is a **35%** sustained gain over the installed baseline. Every run produced the same output. The earlier real-game conversation's 3.55–4.35 tok/s numbers use another context/workload and are not the matched baseline.

`Experiments/speed-2026-11-25` contains raw reports, verification records, and a machine-readable summary. `Scripts/benchmark-native.cpp` uses the same MTP adapter as the app. `Scripts/benchmark-server.py` is a secondary standalone server harness; the archived `seeded-coding-*.json` reports used an empty sampler list and seeded sampling, so they must not be described as greedy. The script now requests the temperature sampler explicitly. The discarded `prototype-mtp-budget-overrun.*` run exposed a 257-token boundary error; the fixed native report and every device report generate exactly 256. Synthetic `llama-bench` results are screening data rather than end-to-end app performance. The opt-in coefficient/SSM kernels and workgroup variants did not improve sustained M1 performance and are left off.

`App/BonsaiPacking.hpp` streams the on-device PTQ1 → PQ2 conversion. `Scripts/repack-bonsai.py` independently checks all 26,869,760,000 converted values against the C reference decoders; all other tensors are copied unchanged. Its output and the native converter have byte-identical tensor data. Native-file SHA-256 is pinned in `ModelStore`.

The Python model utilities use the fork's `gguf-py` plus `Scripts/model-tools-requirements.txt`; install those requirements in a virtual environment. A local virtual environment and native benchmark builds are development artifacts and are excluded from Git.

The experimental MTP file is **locally assembled**, not a published AtomicChat model: `Scripts/append-mtp-head.py` copies the 15 compatible `blk.64.*` prediction-head tensors from the base model's `Ternary-Bonsai-2.5-27B-PTQ1_0-mtp.gguf` into the Python-repacked uncensored PQ2 model. It verifies that all 851 target tensors remain byte-identical and that the Hadamard metadata agrees. Both source revisions are pinned in the model manifest and experiment records. The assembled file is 7,492,338,944 bytes, SHA-256 `959c83c8437be459a69fb1b39d48c35312f134efc2d063b361a68857178a5fd0`. The app checks that hash when downloading from the Mac. Obtain the source weight files separately under `Models/` before conversion; they are excluded from Git.

For a device comparison, use `--load-model --benchmark` (256 tokens × 3, no cache reuse), add `--original-model` for compact packing or `--no-mtp` for PQ2 without speculation, and `--mtp` to force the assembled MTP build. `--enable-mtp` / `--disable-mtp` persist the preference also exposed in the Model tab. `--mtp-mirror http://your-mac.local:8766/ --load-model --mtp` installs the optional build. `--cache-test --agent-smoke` checks cache reuse and a real tool loop without replacing the user's conversation.

## Verification

For a visible, repeatable recording, launch with `--record-demo`. It starts a separate empty demo transcript, opens the Model tab, and requests landscape. After the recorder is running, copy a small file into `Documents/Diagnostics/demo-start`. The app then loads the real model and submits the visible Python + website prompt through the normal chat Send action. The original conversation is preserved. Generated demo files live in `Documents/Workspace/Demo/`.

While `--record-demo` is active, stage a follow-up request in `Documents/Diagnostics/demo-message.txt`, then create `demo-message-start`. The app submits it through the normal chat Send action after the initial request finishes. A `demo-stop` marker cancels current generation before a corrective follow-up. Launch clears stale markers; ordinary launches do not enable this recording-only input bridge.

Recording launches also write `Documents/Diagnostics/demo-events.jsonl`: model-load events, each user/assistant/tool message start and completion, first streamed text, tool execution boundaries, and completion/cancellation. Every event carries device monotonic and UTC timestamps; full completed message text is retained without logging each token. Normal launches do not create this timeline.

For an editing timeline, build `Scripts/record-ipad-host-clock.swift`, launch the app with `--record-demo`, and run `Scripts/record-demo-timeline.py` with `--output-dir`, `--device`, `--capture-device`, and `--recorder`. It starts the explicitly selected USB capture, samples file round trips to map device uptime onto the Mac recording clock, triggers model loading, and records through Preview → JavaScript tests → browser logs → snapshot → final reply. It saves `BonsaiPad-TicTacToe-Demo.timestamps.json` alongside the uncut capture, with source-relative event/message markers and clock uncertainty. Keep at least two seconds of normal-speed handles around those markers; app events are not optical measurements and USB transport latency is not calibrated. The clock request/response bridge is available only in recording mode.

`Scripts/render-demo-timeline.py <take-directory>` exports a full-speed MP4 plus an 8× viewing edit with an elapsed-source-time overlay. It accelerates only the middle of long assistant code generation or prefill, retaining message-boundary handles, live browser interaction and final response at normal speed. The JSON gains the segment speed map and edited-video message timestamps. This export requires an FFmpeg build with `drawtext` (`ffmpeg-full` on this Mac); it refuses to overwrite prior takes.

`Scripts/record-ipad.swift` is a Mac AVFoundation helper for recording an explicitly selected USB iPad screen without microphone input. Compile with `swiftc Scripts/record-ipad.swift -o /tmp/record-ipad`. Pass `--device <capture UID> --output <new.mov> --ready-file <path> --stop-file <path>`; wait for the ready file before triggering the app, then create the stop file to finalize the movie. Captures and verification files belong under ignored `Evidence/DemoVideo/`.

For new recordings, prefer `Scripts/record-ipad-host-clock.swift` with the same flags and an `.mp4` output. It timestamps decoded USB frames with the Mac's monotonic clock, preserving elapsed recording time despite irregular iPad source timestamps. A final `ffmpeg -i source.mp4 -vf fps=30 -c:v libx264 -crf 18 -movflags +faststart output.mp4` export produces a conventional 30 fps playback file without changing the timeline. `--demo-image "folder/image.png"` attaches a workspace image through the normal composer for a vision check. `Documents/Diagnostics/demo-prompt.txt` can override the demo request, e.g. the Linux C directory/compile/argument demonstration.

The 39-test target covers native tool calls and heredocs, reasoning/tool separation, traversal/symlink rejection, folder navigation, shell writes, JavaScript, HTTP assets and live browser logs. Managed-process integration tests cover real HTTP/WebKit, detached lifecycle, cancellation isolation, descendant cleanup, forced stop, exit codes, rotating logs and stale-session handling. Its runtime integration test executes SwiftScript, Python including subprocesses/SQLite/JSON, Lua, Go and both C compilers; verifies JSON stdout redirection and exit status; and checks timeout recovery. Image and file tests cover source-thumbnail expansion/dismissal during streaming, PNG/PDF/text/binary switching without file corruption, stale image load rejection, legacy conversation decoding, image/tool prompt ordering, literal media-marker escaping, orientation/downsampling, attachment path validation, and real live-page snapshot pixels after JavaScript changes. Live WebKit tests exercise `preview_js` through the actual agent tool executor: CSP without unsafe-eval, DOM clicks, page globals, async fetch, exceptions/rejections/syntax/serialization errors, bounded output, timeout/cancellation/navigation and subsequent recovery. `--preview-js-test` performs a similar live-page check on the physical iPad and writes `Documents/Diagnostics/preview-js-test.json`. `--runtimes-test` writes the language fixtures/report. `--load-model --agent-python-smoke` exercises actual local model generation → Python file creation/execution → Preview → browser_logs while preserving the user's conversation. Real model inference must be measured on the physical iPad; simulator behavior is not evidence of device performance.

`--chat-scroll-test` replays saved demo conversation data through the chat renderer without inference or tool execution, then checks paused reading, Latest, viewport changes and attachment/inset geometry. It writes `Documents/Diagnostics/chat-scroll-test.json` and labeled screenshots, without changing either saved conversation.

See `STATUS.md` for the latest observed build/deployment/inference results and remaining limitations.

## References

- [AtomicChat checkpoint](https://huggingface.co/AtomicChat/Ternary-Bonsai-2.5-27B-Uncensored-GGUF)
- [PrismML base and vision projector](https://huggingface.co/prism-ml/Ternary-Bonsai-2.5-27B-GGUF)
- [Pinned runtime release](https://github.com/PrismML-Eng/llama.cpp/releases/tag/prism-b12178-03ec600)
- [PrismML MTP / DSpark documentation](https://github.com/PrismML-Eng/Bonsai-demo/blob/main/SPECULATIVE.md)
- [SwiftBash](https://github.com/Cocoanetics/SwiftBash)
- [SwiftScript](https://github.com/Cocoanetics/SwiftScript)
- [LinuxRunner](https://github.com/mxhm11cr/LinuxRunner)
- [unkernel](https://github.com/pithings/unkernel)

## Licensing and attribution

See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) and [RUNTIMES.md](RUNTIMES.md) for component sources and existing license declarations. `Models/LICENSE` is the upstream model license, not a blanket app license. A repository-wide license for the remaining original app source has not been specified.
