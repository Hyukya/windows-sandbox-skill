---
name: windows-sandbox
description: Control Windows Sandbox (the disposable Windows VM built into Windows 10/11 Pro) from the host — start/stop it, run a host file (exe/msi/ps1/bat/zip/iso/URL) in it in one step, run PowerShell/cmd commands with captured output and exit codes, take screenshots, drive the mouse and keyboard (click, drag, scroll, type Unicode/CJK text, hotkeys), find/focus/close windows, use UI Automation to inspect and click controls, copy files in and out, use the clipboard, and manage processes and background jobs. Use this skill whenever the user wants to do anything inside Windows Sandbox or a throwaway Windows VM — testing an installer or untrusted exe, reproducing a bug on a clean Windows, GUI automation in isolation, "run this in the sandbox", "test on a clean Windows", "샌드박스에서 실행해줘", "윈도우 샌드박스 제어", "サンドボックスで実行して", "在沙盒里运行" — even if they don't say "skill".
---

# Windows Sandbox control

Call `scripts/sbx.ps1` on the host. An agent running inside the sandbox (in the logged-in user session) executes the request and returns the result as JSON.

```
host: sbx.ps1 ──JSON──▶ %USERPROFILE%\WinSandboxBridge\inbox ═(mapped folder)═▶ C:\Bridge\inbox ──▶ agent.ps1 (in sandbox)
host ◀──JSON── outbox ◀════════════════════════════════════════════════════════ (result, screenshots in shots\)
```

- No network is needed. All traffic goes through the mapped folder, and a round trip takes about 0.6 s.
- The agent runs in the interactive `WDAGUtilityAccount` session (elevated), so SendInput, screen capture and UI Automation act on the real desktop.

## How to call it

```bash
SBX="powershell -NoProfile -ExecutionPolicy Bypass -File $HOME/.claude/skills/windows-sandbox/scripts/sbx.ps1"
$SBX <action> -name value -flag ...
```

- Output is always a single JSON object: `{"ok":true,"result":{...}}` on success, `{"ok":false,"error":"..."}` on failure, and the process exits with code 1 on failure.
- **Call it from the Bash tool.** When PowerShell 5.1 invokes a native exe, double quotes inside arguments get mangled. For complex commands or long text, the safest route is to write them to a file and pass `-commandFile` / `-textFile` / `-valueFile`.
- Git Bash rewrites arguments that start with `/` (such as `/user` or `/qn`) into paths like `C:/Program Files/Git/user`. Set `MSYS_NO_PATHCONV=1` when passing such arguments.
- Value syntax: `-x 100`, `-name=value`, or a bare switch (`-double`). Negative numbers (`-clicks -3`) and string values starting with `-` (`-args '-NoProfile -File x.ps1'`) work too.
- To pass arbitrary parameters, use `-paramsJson '{"x":1}'` or `-paramsFile p.json`.

## Basic workflow

1. **Check and start**: run `$SBX check` first to see the install state. Then run `$SBX start` (boot takes about 60–90 s and returns `info` when done). If it is already running you get `alreadyRunning`.
   - Options: `-noNetwork`, `-memory 8192`, `-vgpu`, `-noClipboard`, `-map "D:\proj"` (mapped onto the sandbox desktop), `-map "D:\in=C:\in;ro|D:\out=C:\out"`.
   - Only one sandbox can run at a time. If the user already opened one by hand (no agent inside), `start` attaches to it instead of failing — no restart, the user's open windows and files stay. Settings options (`-memory`, `-noNetwork`, …) cannot change on a running sandbox and come back as a `warnings` entry; `-map` still works. To attach explicitly, run `$SBX attach`. This needs `wsb.exe` (Windows 11 24H2+); without it, close the sandbox or run `$SBX stop -kill`, then `start`.
2. **Observe, act, re-observe loop**: when driving a GUI, take a `screenshot` → view the returned `hostPath` image with the Read tool → run `click`/`type`/`keys` → take another `screenshot` to confirm the result. Input is only guaranteed to have been *sent*, not to have done what you intended, so do not move on without checking.
3. **Shut down**: run `$SBX stop`. It shuts down from inside the sandbox and force-kills it if that fails. **The sandbox is disposable.** Closing it wipes all state inside, so `pull` out anything you want to keep first.

## Running a host file directly (`run`)

When the user asks to run a file that is on the host ("run this exe in the sandbox"), use `run`. It boots the sandbox if needed (and accepts the `start` options), copies the file to the sandbox desktop, and runs it the right way for its type.

```bash
$SBX run -path ./setup.exe                          # launch as a GUI and return right away (pid); then watch with screenshot
$SBX run -path ./setup.msi -silent -wait -timeout 900  # unattended install (/qn), wait and return exitCode
$SBX run -path ./build.ps1 -args '-Config Release' -wait   # capture console output (stdout/stderr) and exit code
$SBX run -path ./bin/app.exe -withFolder -screenshot  # copy the whole folder (sibling DLLs/configs), screenshot after 3 s
$SBX run -path ./tool.zip -entry 'tool\run.cmd' -wait  # unzip and run a file inside (without -entry: open in Explorer)
$SBX run -path https://example.com                    # open in Edge
$SBX run -sandboxPath 'C:\Users\WDAGUtilityAccount\Desktop\proj\app.exe'  # a file already inside (e.g. via -map)
```

| Type | How it runs |
|---|---|
| `.exe .com .scr` | Directly (`-args` passed through) |
| `.msi` / `.msp` | `msiexec /i` / `/p`; `-silent` adds `/qn /norestart` |
| `.ps1` | `powershell -ExecutionPolicy Bypass -File` (in launch mode, `-NoExit` keeps the window open) |
| `.bat .cmd` | `cmd /c` (`-wait`) or `cmd /k` |
| `.js .jse .wsf .vbs .vbe` | `cscript` (`-wait`) or `wscript`. **The sandbox image has no VBScript engine, so `.vbs` may fail** |
| `.reg` | `reg import` (always waits) |
| `.msix .appx` family | `Add-AppxPackage` (always waits; may not launch because of the Store-app limitation) |
| `.zip` | Extract to a folder of the same name → run `-entry` or open in Explorer |
| `.iso` | Mount → run `-entry` or open the drive in Explorer |
| Folder / other files | Open in Explorer (other files open with their default program) |
| `http(s)://` | Edge |

- **Two modes**: the default is `launch` mode. It starts the program and returns at once, so you observe and drive the screen afterwards. With `-wait`, it waits until the program (including child processes) exits and returns `exec.exitCode/stdout/stderr`. Past `-timeout` (default 600 s) the process tree is killed. A GUI app with `-wait` does not return until its window is closed.
- `ok:true` means "it was run". Judge the program's success from `exec.exitCode` (for msi, 3010 = reboot required also counts as success).
- `-as <type>` overrides detection (e.g. `-as open` opens even an exe via its file association). `-dst` changes where the file is copied; `-noStart` fails instead of booting when the sandbox is off; `-bootTimeout` sets the boot wait.
- Running the same file again overwrites it (a folder is deleted and copied fresh). For multi-GB folders, map them with `start -map "D:\proj;ro"` and use `-sandboxPath` instead of copying.
- **VHD/VHDX is not supported.** Mounting a virtual disk inside the sandbox can crash the sandbox VM with `0x80370106`.

## Choosing what to use (most reliable first)

| Goal | First choice | Fallback |
|---|---|---|
| Install / configure / file work | `exec` (captures stdout, stderr, exitCode) | `job_start` (long-running work) |
| Click a button or menu | `ui_invoke -title <window> -name <name>` | find coordinates with `screenshot`, then `click -x -y` (see "When a click has no effect") |
| Fill an input field | `ui_set_value` | `click` → `keys ctrl+a` → `type` |
| Shortcuts | `keys -keys "ctrl+shift+esc"` | `key_down`/`key_up` |
| Launch a GUI app | `launch -path ... -waitWindow`, then `wait_window` | `exec -command "Start-Process ..."` |

Coordinate clicks break easily with resolution, window position and animations. Prefer commands (`exec`) or UI Automation when they can do the job. A UIA element's `center` coordinates can be passed straight to `click`.

## Common commands

```bash
$SBX exec -command 'Get-ComputerInfo | Select OsName,OsVersion' -timeout 60
$SBX exec -shell cmd -command 'ipconfig /all'
$SBX exec -commandFile ./install.ps1 -timeout 900          # long/complex scripts
$SBX job_start -command '& C:\setup.exe /S' ; $SBX job_status -id <jobId>
$SBX push -src ./app.msi -dst 'C:\Users\WDAGUtilityAccount\Desktop\app.msi'
$SBX pull -src 'C:\logs' -dst ./sandbox-logs
$SBX launch -path 'msedge.exe' -args 'https://example.com' -waitWindow
$SBX wait_window -title '*Setup*' -timeout 60
$SBX window -title '*Setup*' -op focus        # focus|minimize|maximize|restore|close|move
$SBX screenshot                                # full screen -> result.hostPath
$SBX screenshot -title '*Setup*' -scale 0.5    # window region only, downscaled
$SBX host_screenshot                           # capture the sandbox window from the HOST (see below)
$SBX click -x 640 -y 400 [-button right] [-double] [-modifiers ctrl]
$SBX drag -x1 100 -y1 100 -x2 400 -y2 300
$SBX scroll -x 640 -y 400 -clicks -5           # negative = down
$SBX type -text 'Hello 안녕하세요 こんにちは'      # direct Unicode input (IME-independent)
$SBX keys -keys 'ctrl+a ctrl+c'                 # space = sequential, + = simultaneous
$SBX ui_tree -title '*Setup*' -depth 3
$SBX ui_invoke -title '*Setup*' -name 'Next*'
$SBX clipboard_get ; $SBX clipboard_set -text '...'
$SBX ps -name 'set*' ; $SBX kill -name setup
```

The full list of actions and parameters is in `references/actions.md`. Read it when using an action for the first time or when unsure about a parameter.

## Network control (`network`)

Block or unblock the sandbox's network at runtime, without restarting it: everything, the internet only, or just chosen addresses. For example, install with the network on and then cut it to see how an app behaves offline, or keep browsing while one server (an update or licence host) is unreachable.

```bash
$SBX network -state off            # everything off: disables the guest's network adapter
$SBX network -state internet-off   # internet off, host and local network still reachable
$SBX network -state on             # everything back on (waits for DHCP, -timeout 30)
$SBX network -block 'example.com,203.0.113.7,198.51.100.0/24'   # block only these; the rest keeps working
$SBX network -block 'https://update.example.com/x' -resolve     # also block the IPs the name resolves to
$SBX network -unblock example.com  # remove one entry;  -unblock all  removes every entry
$SBX network                       # status: state on|off|internet-off|none, blocked, adapters, ipv4, internet
```

- **`off`** cuts all IP traffic, including to and from the host (host→sandbox TCP and sandbox→host DNS both stop).
- **`internet-off`** blocks every public address with a firewall rule. Private ranges stay reachable, so the host (and the host's LAN) still works in both directions, and names still resolve — apps see "cannot connect", not "name not found".
- **`-block`** takes IPs, CIDRs, ranges (`a-b`), host names or URLs (reduced to the host name), comma-separated. It combines with `-state` in one call, and blocks stay until `-unblock` (`-state on` does not clear them).
  - IPs/CIDRs/ranges become outbound firewall block rules; connections that are already open are cut.
  - Host names go into the hosts file (`0.0.0.0`), so the name fails to resolve; this also works in Edge. Only the exact name is blocked — list `example.com` and `www.example.com` separately; wildcards are rejected. Connections that are already open survive, and an app with its own DNS (DoH) or a hard-coded IP gets past it.
  - `-resolve` additionally firewalls the IPs the name resolves to right now. That closes those gaps and cuts open connections, but on shared CDN IPs it can also block other sites, and it misses IPs the name moves to later.
- The agent bridge is a mapped folder, not the network, so every action (exec, screenshot, push/pull, …) keeps working in every state. Mapped folders, the sandbox window, clipboard sharing and loopback (`127.0.0.1`) keep working too.
- `internet` is a real TCP probe (default `1.1.1.1:443`; change it with `-probe host:port`, skip it with `-check false`). It reads `false` if you blocked the probe address itself.
- Changes need an elevated agent (the default) and are idempotent. Everything is undone when the sandbox closes.
- A sandbox started with `start -noNetwork` has no adapter at all (`state: none`), and `on` fails. Networking cannot be added at runtime, so `stop` and `start` again without `-noNetwork`. To start with no network and turn it on later, use a normal `start` followed by `network -state off`.
## When a click has no effect

Input can be refused or **silently dropped** inside the guest. Do not write your own SendInput / `PostMessage` / `BM_CLICK` scripts through `exec`: the skill already has each of those paths, picks between them, and reports which one worked.

| Cause | What happens | Covered by |
|---|---|---|
| Target window is more elevated than the agent (UIPI: after `uac -mode prompt/desktop/allow` the agent runs at **medium**, an elevated installer at **high**) | SendInput is dropped without an error; `PostMessage` and UIA get access denied | `click`/`type`/`keys` route through the SYSTEM helper automatically (`method`/`via: secure`); `host_click` |
| `BlockInput`, a clipped cursor, apps that ignore injected input (anti-bot, some games, kiosk shells) | SendInput "succeeds" but nothing happens | `click -verify`, `-method message` / `uia`, `host_click` |
| A modal dialog disables the window, or the control is disabled | The click is swallowed | `hit_test` says so; answer the dialog first |
| UAC / lock / Ctrl+Alt+Del screen | Agent input never reaches the secure desktop | `secure-*` (see below) |

`click` (and `drag`/`scroll`) take `-method auto|input|secure|uia|message`. `auto` (default) tries SendInput first, then the SYSTEM helper, then UI Automation on the element at the point, then window messages (`BM_CLICK` for buttons, else `WM_*BUTTON*` posted straight to the window, no cursor needed), skipping the ones that cannot work (a UIPI-blocked target goes to the helper first). A step that fails moves on to the next one; the result shows `method` and `attempts`.

A dropped click usually looks like a success, so escalate like this:

```bash
$SBX hit_test -x 640 -y 400        # what is there: window/class/process, integrity vs agent, enabled, UIA element, hints
$SBX click -x 640 -y 400 -verify   # compare the target window's pixels before/after; if nothing changed, try the next method
$SBX click -x 640 -y 400 -method message   # or -method uia / -method secure, to force one path
$SBX host_click -x 640 -y 400      # from the HOST: device input through the sandbox window (no agent needed)
```

- `-verify` treats "no visible change in the target window" as failure. Use it only when the click must change something on screen (pressing a button, opening a menu), never for clicks that may legitimately change nothing: it would go on to click again with the next method.
- `host_click` posts mouse messages to the sandbox client's input window on the host. The guest receives them as real device input, so they get past UIPI, BlockInput and apps that reject injected input, and they work with no agent. The host cursor and focus are left alone. `-method input` uses the real host mouse instead, with the sandbox window brought to the front (cursor and focus are restored afterwards); use it only when `post` has no effect. `host_drag`/`host_move` exist too; wheel scrolling cannot go through the host (use `scroll -method message`). The sandbox window must not be minimized (`-restore`).
- `type`/`keys` go to the foreground window, so when that window is more elevated than the agent they are routed through the SYSTEM helper automatically (`via: secure`); `-direct` turns that off.

## Secure desktop: UAC, lock screen, Ctrl+Alt+Del

SendInput and screen capture only reach the desktop the calling thread is on, so the agent alone cannot touch the UAC prompt, the lock screen or the Ctrl+Alt+Del screen (they live on the isolated `Winlogon` secure desktop). A SYSTEM helper (scheduled task `SbxSecure`) covers that: it is armed automatically at an **elevated** sandbox start and, via an AtStartup trigger, survives the reboot into UAC-enabled mode. It runs in the interactive session and drives whatever desktop is currently active.

By default the sandbox boots with `EnableLUA=0`, so everything auto-elevates and **no UAC prompt ever appears** — ordinary installs just work. Switch modes only when you actually want prompts:

```bash
$SBX uac -mode prompt      # real UAC on the secure desktop (reboots); the helper clicks it
$SBX uac -mode desktop     # UAC on the normal desktop (reboots); the agent clicks it directly
$SBX uac -mode allow       # elevate without prompting, UAC subsystem on (reboots)
$SBX uac -mode off         # back to the sandbox default: fully elevated, no prompts (reboots)
```

`uac` needs an elevated agent, so run it on a fresh boot before raising UAC. Changing `EnableLUA` reboots the sandbox (~60 s); the helper re-arms itself. If the agent does not come back within ~2 min (auto-logon occasionally stalls), run `$SBX stop -kill` then `$SBX start`.

Clicking a real UAC prompt — use the **host-direct** `secure-*` actions, because a pending prompt blocks the agent (its `launch`/`exec` is waiting for the prompt to be answered):

```bash
$SBX uac -mode prompt                       # once, reboots into prompt mode
$SBX run -path ./installer.exe               # (or launch) triggers the UAC prompt
$SBX secure-shot                             # full-screen capture of the secure desktop -> hostPath
# read the image, find the Yes button, then:
$SBX secure-click -x 658 -y 557              # click 예/Yes on the secure desktop
$SBX secure-desktop                          # 'Default' again once elevation completes
```

Ctrl+Alt+Del works the same way: `$SBX secure-sas` opens the security-options screen, then `secure-shot` / `secure-click`. The lock screen is reachable too (`secure-type` the password, `secure-keys enter`). `$SBX secure_status` reports whether the helper is armed. When the agent is **not** blocked (e.g. a prompt raised by a background `job_start`), the normal `screenshot`/`click`/`type`/`keys` auto-route to the helper while the input desktop is a secure one — add `-direct` to force the ordinary path or `-secure` to force the helper.

## Coordinates and screenshots

- Coordinates are physical pixels on the sandbox screen with origin (0,0). Get the screen size from `screen` or from `info.screen` in the `start` result. By default it follows the host window size (e.g. 1536×832).
- If you downscaled with `screenshot -scale s` or captured only a region with `-title`/`-x -y -width -height`, image pixel (px,py) maps to screen coordinate `(region.x + px/s, region.y + py/s)`. Use the `region` and `scale` values in the result.
- Screenshots mark the current cursor position with a red crosshair (turn it off with `-cursor false`).
- **In-guest vs host capture.** `screenshot` captures inside the guest. Some apps block that (`SetWindowDisplayAffinity`, DRM, anti-capture/security software) and show up black, and it needs a live agent. `host_screenshot` captures the sandbox window from the host with PrintWindow instead: it shows what the user actually sees, works while the window is covered by other windows, while the agent is hung, and during boot/logon. For the UAC / lock / Ctrl+Alt+Del screens use `secure-shot` (above) as the primary tool. By default it crops to the guest screen (`-area window` keeps the title bar), and its `region`/`scale` follow the same mapping as `screenshot`, so its coordinates go straight to `click`. Use it when `screenshot` is black or fails, or to cross-check what the guest reports. It does not draw the cursor marker. Note that a capture-blocked window does not make `screenshot` fail: it shows up black (or not at all). `screenshot` detects windows that block capture with `SetWindowDisplayAffinity` and lists them in `blockedWindows` with a `warning`; when you see that, look at a host capture instead — `screenshot -cross` takes one automatically in that case (`hostScreenshot` in the result), and `run -screenshot` always does. `run -screenshot` also falls back to a host capture when the in-guest capture errors out (`agentError`). Protection that does not use display affinity (DRM video, some anti-capture software) is not detected, so an unexpectedly black area still calls for a `host_screenshot`.
- **Host capture limits.** `host_screenshot` can only return what the sandbox window has drawn on the host. It comes back black (`blank: true`) for the secure desktop (UAC / lock / Ctrl+Alt+Del: use `secure-shot`), and also while the host desktop is not being displayed (host locked, or a Remote Desktop session into the host that is minimized or disconnected), because the sandbox client then stops painting even though the guest is fine. In that state `-method screen` fails too. Fall back to the in-guest `screenshot`, or ask the user to bring the host desktop up.
- If the sandbox window is minimized, rendering and input may stall. If the screen is black or input has no effect, ask the user to restore the sandbox window.

## Limitations to know

- **No Store apps.** Inside the sandbox, Store apps such as Notepad, Calculator, Paint and Terminal exit right after launch. Use built-in apps such as Edge, cmd, PowerShell, Explorer and Registry Editor, or software you install yourself.
- After `uac -mode prompt|desktop|allow` the agent runs at medium integrity, so Windows drops its own input to elevated windows (UIPI). Mouse and keyboard actions detect this and go through the SYSTEM helper instead; if the helper is not running, use `host_click`.
- The agent runs on the `Default` desktop, so by itself it cannot reach the UAC prompt, the lock screen or the Ctrl+Alt+Del screen. The SYSTEM secure-desktop helper handles those — see "Secure desktop" above. With the default `EnableLUA=0` the agent is already elevated and ordinary installs show no UAC prompt at all.
- Some apps, such as WinForms apps, expose UIA ControlType as `Pane` and leave AutomationId empty. If `-type`/`-id` finds nothing, search by `-name` alone, and check the real structure with `ui_tree` first.
- `exec` is processed sequentially. Other requests wait while it runs, so run anything that takes more than a few minutes with `job_start` and observe the screen in the meantime.
- The bridge folder is `%USERPROFILE%\WinSandboxBridge` and can be changed with the `SBX_BRIDGE` environment variable. **Do not put it under AppData.** In MSIX-packaged apps such as Claude Desktop, AppData writes are redirected to the package folder, and the sandbox fails with `0x80070003 The system cannot find the path specified`.

## Troubleshooting

- If `check` returns `installed:false` or `rebootPending:true`: tell the user to enable Windows Sandbox in "Turn Windows features on or off" and then use **Start → Power → Restart**. "Shut down" followed by powering back on does not count as a reboot because of Fast Startup. VT-x/AMD-V must also be enabled in BIOS. The user has to change these settings themselves.
- If the agent doesn't respond, check `$SBX status` (heartbeat age) and `$SBX logs`. If the agent dies, the launcher restarts it after 1 s.
- After changing the agent code, run `$SBX update-agent` to apply it without rebooting.
- A test form for verifying behavior is in `assets/testform.ps1`. `push` it in and start it with `launch`; click, key, wheel and drag events are logged to `C:\Bridge\files\events.txt`. `assets/blockedform.ps1 [-Mode monitor|exclude]` opens a window that blocks screen capture, for checking `blockedWindows` and the host cross-capture.
