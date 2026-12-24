# Local Python websites on the iPad

Verified on the physical M1 iPad Pro, iPadOS 18.6, on 26 November 2026. Both services run in BonsaiPad's embedded ARM64 Linux userspace. Their Python processes, databases and HTTP sockets are on the iPad. The Mac was used to copy sources/packages and drive setup through App Xplorer; the local language model was not used. Stopping the separate Mac test server did not affect either site.

## Installed examples

| Site | Guest project | Preview address |
| --- | --- | --- |
| Anagram | `/workspace/ServerExamples/Anagram` | `http://127.0.0.1:5001/` |
| iKyle.me | `/workspace/ServerExamples/Blog` | `http://127.0.0.1:5002/blog/` |

These are copies of Kyle's `iKyle.me/servers/anagram` and `iKyle.me/servers/ikyle`. The original checkout was not changed. Files are visible in iPad Files under BonsaiPad → Workspace → ServerExamples. Python packages persist separately in the app's Linux root. They are not included in a fresh app installation/seed image.

Anagram uses its real 9,580,544-byte dictionary database. Browser checks verified searching `listen` (enlist, inlets, listen, silent, tinsel), subwords, top results, CSS/JS and both download routes. The blog built a fresh SQLite cache **on the iPad**: 49 posts, with 10 FTS matches for `python`. Homepage, About, an article, blog index, search, RSS, JSON Feed and local styles returned HTTP 200 from the actual Preview WebKit instance. This is a development copy, not a production deployment or exhaustive test of every route. Existing production caches/game state, videos and private deployment files were not copied. External embeds still require a network connection; omitted media is unavailable offline.

## Admin editor

The iPad blog launch enables the site's development admin interface. Open `http://127.0.0.1:5002/blog/admin/`, or use **Admin Panel** beside the feeds on the blog index. `debug=False` hides this link and causes all `@debug_only` admin routes to return 404; that was the original local launch configuration. The corrected command below uses `debug=True` with the interactive debugger and reloader explicitly disabled.

Verified through the physical Preview: create a temporary draft, save title/Markdown, reload saved values, render Markdown with Python syntax highlighting in Both mode, upload/list/download/rename/delete an attachment. Guest filesystem checks confirmed the saved `info.json` and `post.md`. The temporary test draft was removed afterward; nothing was published. This operates on the iPad workspace copy only.

## Dependencies

The existing Linux seed already provided CPython 3.12.16, pip and SQLite 3.53.4 with FTS4. Flask and the website libraries were missing. `Scripts/site-server-requirements.txt` records the versions used. The original website requirements pin obsolete MarkupSafe 2.0.1 and include uWSGI. For these local tests we installed current compatible libraries from the separate requirements file, without changing the website's Python code. Flask's own server replaces uWSGI.

Stage a wheelhouse on the Mac using Python/pip. Download Linux ARM64/musl CPython 3.12 wheels for the requirements other than htmlmin, for example with `pip download --only-binary=:all: --platform musllinux_1_2_aarch64 --python-version 312 --implementation cp --abi cp312`. Build htmlmin 0.1.12's platform-independent wheel with `pip wheel --no-deps htmlmin==0.1.12`. Transfer those wheels into `Workspace/ServerExamples/Wheels`. MarkupSafe's wheel must be `cp312-cp312-musllinux_1_2_aarch64`, not a Mac or glibc binary.

Inside Terminal, install from that directory without contacting a package index:

```sh
linux -c 'python3 -m pip install --break-system-packages --no-index --find-links=/workspace/ServerExamples/Wheels Flask Werkzeug Jinja2 MarkupSafe blinker click itsdangerous Pygments mistletoe htmlmin feedwerk'
```

Here `--break-system-packages` opts into modifying the app's private, disposable Alpine environment, which is marked externally managed. The wheelhouse used for verification contains exactly the pinned versions. All packages and setup artifacts remain ignored under `Evidence/LocalServers` on the Mac; no website content, database or wheel is added to the app repository.

## Managed launch from the agent

Use the `process` tool for long-lived work. In the blog folder, write `serve-local.py`:

```python
from index import app
app.run(host="127.0.0.1", port=5002, threaded=False,
        debug=True, use_debugger=False, use_reloader=False)
```

Then call:

```xml
<tool_call>
<function=process>
<parameter=action>start</parameter>
<parameter=command>python3 serve-local.py</parameter>
<parameter=directory>/workspace/ServerExamples/Blog</parameter>
</function>
</tool_call>
```

The response includes an `id`. Call the same tool with `action=status`, `logs` or `stop` and that `id`; `action=list` discovers ids. Logs accepts an optional `lines` (1–200). Stop is asynchronous: status may briefly say stopping before stopped. The manager handles detachment, process groups, unbuffered Python and bounded stdout/stderr capture. Give it a foreground command, without `&`, `nohup`, `setsid` or daemonization.

Check readiness separately: starting/running does not guarantee Flask has finished importing or binding the port. A short Python HTTP request can probe `/blog/`; retry or inspect process logs before opening Preview. Never leave a foreground request waiting indefinitely. A failed startup will retain its exit code and log output (for example a port already in use).

Managed services survive a completed tool call and chat Stop, including cancellation/timeouts of unrelated foreground commands. Explicit process stop terminates the managed group, with a two-second grace period before force-killing remaining processes. App exit still ends all guests; stale active records are reported as interrupted after restart. The newest 32 records/logs are retained in the private guest root under `/var/lib/bonsaipad/processes`, with eight concurrent jobs and two rotating 512 KiB logs per job. This is not automatic restart or iPadOS background execution.

## Manual Terminal launch and stop

Run in the app's Terminal. Keep the application in the foreground:

```sh
linux -c 'cd /workspace/ServerExamples/Anagram; nohup python3 -u -c '\''from index import app; app.run(host="127.0.0.1", port=5001, threaded=False, debug=False, use_reloader=False)'\'' >server.log 2>&1 </dev/null & echo $! >server.pid'

linux -c 'cd /workspace/ServerExamples/Blog; nohup python3 -u -c '\''from index import app; app.run(host="127.0.0.1", port=5002, threaded=False, debug=True, use_debugger=False, use_reloader=False)'\'' >server.log 2>&1 </dev/null & echo $! >server.pid'
```

On a fresh blog copy, build the post cache once before browsing the index:

```sh
linux -c 'cd /workspace/ServerExamples/Blog; python3 -u -c '\''from index import app; import blog_api; ctx=app.app_context(); ctx.push(); blog_api.update_db_cache(); blog_api.close_db(); ctx.pop()'\'''
```

AnagramFinder retains a SQLite connection globally. Running Flask with `threaded=False` avoids moving that connection between request threads. Disable the debugger/reloader as well. The blog specifically needs `debug=True`: its `debug_only` decorator gates every admin route, and its index template hides the Admin Panel link otherwise. `use_debugger=False` and `use_reloader=False` keep Werkzeug’s interactive debugger and process reloader off while enabling the site’s local editor. Anagram does not need debug mode. Background processes must have stdin, stdout and stderr redirected so the command runner can finish. Anagram search writes a search-history file; this is the local copy, not production data.

Enter either URL in **Preview** and press Open. Root-relative `/api/...`, styles, images and scripts then resolve against the Python server's origin. Workspace paths continue to use the native static server on port 8787. **Browser Logs** captures Preview console/errors; Python request logs are in each project's `server.log`:

```sh
linux -c 'tail -n 40 /workspace/ServerExamples/Blog/server.log'
linux -c 'cd /workspace/ServerExamples/Blog; kill "$(cat server.pid)"'
```

Stop the other service the same way in its project directory. If a PID file is stale, inspect `ps` before killing anything. Services stop when BonsaiPad exits; source files, installed packages and cache survive app upgrades. These manual launches are not tracked by the process tool. Use the managed launch above for supervised servers. There is no automatic restart or interactive PTY. iPadOS may suspend the app in the background. These are loopback development servers, not publicly hosted services.

## Direct setup through App Xplorer

The app uses the local package at `Vendor/AppXplorer/server` (tested checkout `79fd46f41c09cf2dfaa3f56bb5e53bf833ef8bda`). Build that checkout alongside the existing KHComponents dependency. Launch BonsaiPad with `--app-xplorer` to enable its router through the app's **loopback-only** listener. Normal launches have no debugging API. The transport deliberately does not start App Xplorer's default all-interface listener.

Each enabled launch generates a random capability URL and writes `Documents/Diagnostics/app-xplorer.json`. Treat that connection file as development credentials. Copy it using `devicectl device copy from --domain-type appDataContainer --domain-identifier me.ikyle.BonsaiPad --source Documents/Diagnostics/app-xplorer.json --destination <local-file> --device <device-id>`. After every restart, copy the new file. A normal launch deletes the stale file.

Forward the paired device's loopback port over USB:

```sh
uvx --from pymobiledevice3 pymobiledevice3 usbmux forward 19878 8787 --serial <hardware-udid> --host 127.0.0.1
```

Port 19878 avoids the existing simulator-test port 18787. In another shell:

```sh
python3 Scripts/workshop-debug.py --connection <local-file> linux/run 'command=python3 -V'
python3 Scripts/workshop-debug.py --connection <local-file> preview/open 'url=http://127.0.0.1:5001/'
python3 Scripts/workshop-debug.py --connection <local-file> preview/evaluate 'script=return {title:document.title,url:location.href};'
python3 Scripts/workshop-debug.py --connection <local-file> screenshot --output /tmp/ipad.png
```

The development-only `/agent/tool` endpoint accepts a `call` parameter containing native tool XML, passes it through the actual agent parser/executor, and returns an asynchronous job. This tests tools without generating model text or changing chat history. For example, use `agent/tool` with the process call above.

The helper polls asynchronous jobs and percent-encodes shell/JavaScript parameters. `/linux/run` defaults to 120 seconds, accepts up to 900; a client timeout reports the job id so it can still be polled. Use paired `devicectl` file transfer for large archives, then extract them in Linux; the bridge is for commands and inspection. No model inference is involved. No Linux kernel/syscall changes were required for either service.

This establishes compatibility with these Flask apps, not arbitrary Linux software. LinuxRunner interprets Linux userspace rather than booting a full kernel. Native extensions need the correct architecture/libc and supported system calls. Docker, systemd, uWSGI and a general production server stack were not tested.
