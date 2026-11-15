# sbx.ps1 액션 레퍼런스

[English](../references/actions.md) | **한국어** | [日本語](actions.ja.md) | [简体中文](actions.zh-CN.md)

모든 응답: `{"ok":bool, "action":..., "result":{...}, "error":"...", "ms":처리시간}`.
파라미터는 `-name value`, `-name=value`, `-flag`, `-paramsJson '{...}'`, `-paramsFile f.json`로 넘긴다.
`-textFile/-commandFile/-valueFile <호스트파일>`은 파일 내용을 `text/command/value`로 넣는다.
호스트 전용 옵션: `-wait <초>`(응답 대기 시간, 기본 max(60, timeout+30)), `-force`(하트비트 검사 생략).

## 호스트 액션

| 액션 | 파라미터 | 설명 |
|---|---|---|
| `check` | | 설치/하이퍼바이저/재부팅 대기/브리지 경로 진단, `hints` |
| `start` | `-noNetwork` `-memory MB(4096)` `-vgpu` `-noClipboard` `-map "host[=sandbox][;ro]\|..."` `-timeout 240` | .wsb 생성 후 실행, 에이전트 하트비트까지 대기, `info` 반환. 사용자가 직접 연 샌드박스가 이미 실행 중이면 대신 그 샌드박스에 붙음(`attach` 참고, 설정 옵션은 경고와 함께 무시) |
| `attach` | `-id` `-map "host[=sandbox][;ro]\|..."` `-timeout 240` | 에이전트 없이 이미 실행 중인 샌드박스(시작 메뉴로 연 것 등)에 재시작 없이 에이전트를 붙임. `wsb.exe`(Windows 11 24H2+)로 브리지를 `C:\Bridge`에 공유하고 로그인 세션에서 런처 실행. `attached` + `info` 또는 `alreadyRunning` 반환 |
| `stop` | `-kill` | 게스트 shutdown → 남은 프로세스 강제 종료 |
| `status` | | 하트비트(`ageSeconds`), 샌드박스 프로세스 |
| `logs` | `-lines 40` | agent.log / launcher.log 꼬리 |
| `update-agent` | | `scripts/agent/*`를 브리지로 복사하고 에이전트 재시작 |
| `run` | `-path 호스트파일\|폴더\|URL` 또는 `-sandboxPath`, `-args`, `-wait`, `-timeout 600`, `-silent`(msi), `-withFolder`, `-entry`(zip/iso 안의 파일), `-dst 샌드박스폴더(바탕화면)`, `-as 형식`, `-waitWindow`, `-screenshot`, `-settle 3`, `-noStart`, `-bootTimeout 240` + `start` 옵션 | 필요하면 부팅 → 복사 → 형식별 실행. 결과: `kind, mode(wait\|launch), sandboxPath, command, exec{exitCode,stdout,stderr}` 또는 `launch{pid}`, `extractedTo/mountedAt`, `screenshot`, `boot`. 형식 표는 SKILL.md 참고 |
| `host_screenshot` | `-area display\|window`(display = 게스트 화면만), `-method auto\|print\|screen`, `-x -y -width -height`(잘라내기, 샌드박스 좌표), `-scale 1.0`, `-name`(`.jpg`면 JPEG), `-dst 호스트경로`, `-restore`, `-activate`, `-settle 2.5`(복원 직후에는 이전 프레임이 남아 있으므로 대기) | 샌드박스 창을 **호스트에서** 캡처. 에이전트가 필요 없어서 게스트가 화면 캡처를 막거나, 에이전트가 멈췄거나, 부팅 중일 때도 동작(UAC/잠금 화면은 `secure-shot` 사용). `print`(PrintWindow)는 창이 가려져 있어도 되고, `screen`은 호스트 화면을 복사하므로 창이 맨 위에 있어야 함. `auto` = print, 빈 이미지면 screen. 최소화 상태면 `-restore` 없이는 실패. 결과: `hostPath, method, area, blank, region, scale, window, hostRect, warnings`(display는 `screenshot`과 같은 좌표 변환). 보안 데스크톱이거나 호스트 화면이 표시되지 않는 동안(잠금/최소화된 원격 데스크톱)에는 검은 화면(`blank: true`) |
| `host_click` | `-x* -y*`(샌드박스 좌표), `-button`, `-double`, `-count`, `-method post\|input`, `-restore` | **호스트에서** 클릭. `post`(기본)는 샌드박스 클라이언트의 RDP 입력 창에 마우스 메시지를 보내고, 게스트는 이를 장치 입력으로 받음. UIPI, BlockInput, 주입 입력을 무시하는 앱을 통과하고 에이전트가 필요 없으며 호스트 커서와 포커스를 건드리지 않음. `input`은 샌드박스 창을 앞으로 가져와 실제 호스트 마우스를 쓰고, 커서와 이전 활성 창을 되돌림. 창이 최소화돼 있으면 안 됨(`-restore`). 결과는 확인되지 않으므로 스크린샷으로 확인 |
| `host_drag` | `-x1* -y1* -x2* -y2*`, `-button`, `-steps 20`, `-duration 300` | 호스트에서 드래그(post) |
| `host_move` | `-x* -y*` | 호스트에서 게스트 커서 이동(post) |
| `push` | `-src 호스트경로 -dst 샌드박스경로` | 파일/폴더를 샌드박스로 복사 |
| `pull` | `-src 샌드박스경로 -dst 호스트경로` | 파일/폴더를 호스트로 복사 |
| `call` | `call <action> -paramsJson ...` | 임의 에이전트 액션 호출 |
| `secure-shot` | `-name` | **현재 입력 데스크톱**(UAC/잠금/Ctrl+Alt+Del 포함) 전체 화면 캡처. `file, hostPath, desktop` |
| `secure-click` | `-x* -y*`, `-button`, `-count` | 현재 입력 데스크톱에 클릭 |
| `secure-type` | `-text*` | 현재 입력 데스크톱에 유니코드 입력 |
| `secure-keys` | `-keys*`, `-repeat`, `-delay` | 현재 입력 데스크톱에 키 입력(`ctrl+alt+del` 형식) |
| `secure-move` | `-x* -y*` | 현재 입력 데스크톱에서 커서 이동 |
| `secure-desktop` | | 현재 입력 데스크톱 이름(`Default`, `Winlogon` 등) |
| `secure-sas` | `-asUser` | 보안 주의 시퀀스 전송(Ctrl+Alt+Del 화면 열기) |

`secure-*` 호스트 액션은 에이전트를 거치지 않고 SYSTEM 도우미와 **직접** 통신한다. UAC 창이 떠 있을 때는 에이전트가 블로킹되므로(그 `launch`/`exec`가 응답을 기다림) 이 직접 경로를 쓴다.

## 에이전트 액션 (샌드박스 내부)

### 명령/프로세스
| 액션 | 파라미터 | 결과 |
|---|---|---|
| `ping` | | `pong, agent, pid` |
| `info` | | OS, 사용자, elevated, 메모리, IPv4, 화면 |
| `exec` | `command`*, `shell powershell\|cmd`, `timeout 120`, `cwd`, `maxChars 200000` | `exitCode, stdout, stderr, timedOut, durationMs, truncated` (UTF-8). 타임아웃 시 프로세스 트리 종료 |
| `job_start` | `command`*, `shell`, `cwd` | `jobId, pid, stdoutFile` — 백그라운드 실행 |
| `job_status` | `id`(없으면 전체 목록), `maxChars 20000` | `running, exitCode, ended, stdout, stderr`(꼬리). 끝난 작업은 최근 100개만 기억하며, 그보다 오래된 작업의 출력은 `jobs\<id>.out.txt`에 남음 |
| `job_stop` | `id`* | 프로세스 트리 종료 |
| `launch` | `path`*, `args`, `cwd`, `admin`, `waitWindow`, `timeout 20` | `pid, name` — GUI 앱 실행(분리) |
| `ps` | `name '*'`(와일드카드), `max 200` | `pid, name, title, memMB, cpu` (메모리 내림차순). 스킬 자체 프로세스와 핵심 OS 프로세스에는 `role agent\|launcher\|secure\|system` 표시 |
| `kill` | `pid` 또는 `name`, `unprotect` | `killed, skipped, notFound`. 프로세스 트리째 종료. 스킬 자체 프로세스(에이전트·런처·secure helper, 모두 `powershell.exe`)와 죽으면 샌드박스 세션이 끝나는 핵심 OS 프로세스(`CExecSvc`, `csrss`, `wininit`, `winlogon`, `services`, `lsass`, `smss`)는 기본적으로 종료하지 않고 `role`·`reason`과 함께 `skipped`로 돌려줌. 이들의 상위 프로세스를 종료해도 이들은 남김. `unprotect`를 주면 보호를 해제하지만 에이전트 자신은 항상 건너뜀(`restart_agent` / `stop_agent` 사용) |
| `sleep` | `ms 1000` | |

### 화면/마우스
| 액션 | 파라미터 | 결과 |
|---|---|---|
| `screen` | | 가상 화면, 모니터 목록, dpi, 커서 |
| `screenshot` | `name`, `scale 1.0`, `x y width height`(영역) 또는 `title/hwnd/process`(창), `cursor true`, `.jpg` 이름이면 JPEG, `-cross`(호스트 측) | `file, hostPath, region, scale, cursor`. 영역 안에 `SetWindowDisplayAffinity`로 캡처를 막는 창이 있으면(이미지에서 검정 또는 누락) `blockedWindows[{hwnd,title,process,pid,affinity,rect}]`와 `warning`. `-cross`를 주면 호스트 캡처를 `hostScreenshot`(실패 시 `hostScreenshotError`)으로 첨부. 샌드박스 창이 최소화돼 있으면 `-restore` 추가. display affinity를 쓰지 않는 보호(DRM 영상 등)는 감지하지 못함 |
| `cursor` | | `x, y` |
| `move` | `x* y*`, `steps`, `duration ms` | 부드러운 이동은 steps>1 |
| `click` | `x y`(생략 시 현재 위치), `button left\|right\|middle\|x1\|x2`, `double`, `count`, `modifiers "ctrl+shift"`, `method auto\|input\|secure\|uia\|message`, `verify` | `method`(성공한 방법), `target`(그 지점의 창: `class, process, integrity, uipiBlocked, enabled, root`), 대체 경로를 탔으면 `attempts`. `auto` = SendInput → SYSTEM 헬퍼 → 그 지점 요소의 UIA 패턴 → 창 메시지(`BM_CLICK` / `WM_*BUTTON*`) 순서이며 안 되는 방법은 건너뜀. 에이전트보다 권한이 높은 대상은 헬퍼부터 시도. 수정키가 있으면 `input`/`message`만, 왼쪽 단일 클릭이 아니면 `uia` 제외. `verify`는 대상 창의 픽셀을 전후로 비교해 변화가 없으면 다음 방법으로 넘어감 |
| `mouse_down` / `mouse_up` | `x y`, `button` | 수동 드래그/길게 누르기 |
| `drag` | `x1* y1* x2* y2*`, `button`, `steps 20`, `duration 300`, `method auto\|input\|message`, `verify` | `message`는 누름/이동/뗌을 시작 지점의 창에 직접 보냄 |
| `scroll` | `x y`, `clicks -3`(음수=아래/왼쪽), `horizontal`, `method auto\|input\|message`, `verify` | `message`는 그 지점의 창에 `WM_MOUSEWHEEL`을 보냄 |
| `hit_test` | `x y`(생략 시 커서) | 그 지점을 클릭하면 무엇에 닿는지: `target{hwnd,class,text,enabled,root,process,integrity,agentIntegrity,uipiBlocked,foreground}`, `input{cursor,cursorClipped,clipRect,inputDesktop,secureHelper}`, `uia` 요소, `uiaActionable`, `hints`. 클릭이 먹히지 않을 때 실행 |

### 키보드
| 액션 | 파라미터 | 설명 |
|---|---|---|
| `type` | `text`*, `delay ms 0` | KEYEVENTF_UNICODE로 직접 입력 — 한글/이모지 OK, IME 상태 무관. `\n`=Enter, `\t`=Tab. 전면 창이 에이전트보다 권한이 높으면 SYSTEM 헬퍼를 거쳐 입력(`-direct`로 끔, `keys`도 같음) |
| `keys` | `keys`*, `repeat 1`, `delay 50` | `"ctrl+shift+esc"` 동시, 공백 구분은 순차: `"ctrl+a ctrl+c tab enter"` |
| `key_down` / `key_up` | `keys`* | 누른 채 유지/해제 (예: shift 누르고 클릭) |

키 이름: `ctrl alt shift win enter tab esc space backspace delete insert home end pageup pagedown up down left right f1..f24 capslock numlock printscreen pause apps hangul hanja num0..num9 multiply add subtract decimal divide plus minus comma period volumeup volumedown volumemute mediaplay medianext mediaprev browserback browserforward browserrefresh`, 영숫자 한 글자, 구두점 한 글자(`/`, `;` 등), `0x41` 같은 가상키 코드. `+` 키 자체는 `plus`.

### 창
| 액션 | 파라미터 | 결과 |
|---|---|---|
| `windows` | `title`(부분일치/와일드카드), `process`, `class`, `all`(숨김 포함) | `hwnd, title, class, pid, process, x, y, width, height, minimized, maximized, foreground` |
| `foreground` | | 현재 포그라운드 창 |
| `window` | `op focus\|minimize\|maximize\|restore\|close\|move`*, 대상 `hwnd\|title\|process`, move면 `x y width height` | `ok, window` |
| `wait_window` | `title/process/class`, `timeout 30`, `gone`(사라질 때까지) | `found, window, waitedMs` |

### UI Automation
대상 창: `hwnd|title|process` (생략 시 포그라운드 창). 요소 검색: `name`, `id`(AutomationId), `type`(Button, Edit, MenuItem, ... — 모두 `-like` 와일드카드), `index 0`.

| 액션 | 파라미터 | 결과 |
|---|---|---|
| `ui_tree` | `depth 3`, `max 400` | 트리: `name, type, id, class, enabled, rect, center, value` |
| `ui_find` | `name/id/type`, `max 50` | 일치 요소 목록 |
| `ui_invoke` | `name/id/type`*, `index` | Invoke → Toggle → SelectionItem → ExpandCollapse 패턴 순 시도, 없으면 중앙 클릭. `method` 반환 |
| `ui_set_value` | `name/id/type`*, `value`* | ValuePattern.SetValue, 없으면 포커스 → Ctrl+A → 타이핑 |

### 파일/클립보드
| 액션 | 파라미터 | 설명 |
|---|---|---|
| `ls` | `path`, `max 500` | 이름, dir, size, modified |
| `read_text` | `path`*, `maxChars` | 텍스트 읽기 |
| `write_text` | `path`*, `text`, `append` | UTF-8(BOM 없음) 쓰기, 상위 폴더 자동 생성 |
| `copy` | `src*`, `dst*` — `bridge:files/x`는 `C:\Bridge\files\x` | 샌드박스 내부 복사(재귀) |
| `delete` | `path`* | 재귀 삭제 |
| `clipboard_get` / `clipboard_set` | `text` | 샌드박스 클립보드 |

### 네트워크
| 액션 | 파라미터 | 설명 |
|---|---|---|
| `network` | `state on\|off\|internet-off\|status`(기본 `status`), `block "a,b"`, `unblock "a,b"\|all`, `resolve`, `timeout 30`, `check true`, `probe 1.1.1.1:443` | 실행 중에 게스트 네트워크를 제어(재시작 없음). `off`는 어댑터를 꺼서 호스트↔샌드박스를 포함한 모든 IP 통신을 끊음. `internet-off`는 방화벽 규칙으로 모든 공인 주소를 차단하며, 호스트·로컬 네트워크·DNS는 계속 동작. `on`은 둘 다 되돌리고 IPv4 주소를 받을 때까지 최대 `timeout`초 대기. `block`은 IP, CIDR, 범위, 호스트 이름, URL을 받음: 주소는 아웃바운드 방화벽 차단 규칙이 되고(열려 있던 연결도 끊김), 호스트 이름은 hosts 파일에 `0.0.0.0`으로 들어감(정확히 그 이름만, 와일드카드 불가, 열려 있던 연결은 유지). `resolve`를 주면 그 이름이 지금 가리키는 IP도 방화벽으로 차단. 차단은 `unblock`할 때까지 유지(`on`으로는 안 지워짐). 브리지는 매핑 폴더라서 어떤 상태에서도 에이전트, 매핑 폴더, push/pull, 클립보드 공유는 동작. `state`(`on`/`off`/`internet-off`/`none`), `changed`, `adapters[]`, `ipv4`, `blocked{domains[{name,resolvedIps}],addresses[]}`, `added`, `removed`, `ready`, `internet`(`probe`로 실제 TCP 연결 확인, `-check false`로 생략) 반환. 변경에는 관리자 에이전트 필요. `-noNetwork`로 시작한 샌드박스는 어댑터가 없어서(`none`) `on`이 실패 |

### 보안 데스크톱 (UAC / 잠금 화면 / Ctrl+Alt+Del)
SYSTEM 도우미(예약 작업 `SbxSecure`, **관리자 상태**의 샌드박스 시작 시 자동 상주, AtStartup 트리거로 재부팅에도 유지)가 대화형 세션에서 돌며, 현재 활성 데스크톱이 무엇이든 캡처/클릭/입력한다 — 에이전트 자신은 닿지 못하는 보안 데스크톱까지. 위의 호스트 직접 `secure-*` 액션으로 구동하거나(프롬프트가 에이전트를 막을 때 권장), 에이전트 자동 라우팅에 맡긴다(입력 데스크톱이 `Default`가 아니면 `screenshot`/`click`/`type`/`keys`가 도우미로 자동 전달; `-secure`로 강제, `-direct`로 직접 경로 유지).

| 액션 | 파라미터 | 설명 |
|---|---|---|
| `uac` | `mode off\|prompt\|desktop\|allow`(기본 `prompt`), `reboot true` | UAC 정책 설정 후 `EnableLUA`가 바뀌면 재부팅(도우미는 AtStartup으로 재상주). `off`=샌드박스 기본(완전 상승, 프롬프트 없음), `prompt`=보안 데스크톱의 실제 UAC, `desktop`=일반 데스크톱의 UAC(에이전트가 직접 클릭), `allow`=프롬프트 없이 상승. **관리자 에이전트 필요**(새 부팅), UAC를 올리기 전에 실행. `rebootRequired/rebooting` 반환 |
| `secure_status` | | `armed, task, inputDesktop, elevated, helper{pid,desktop,...}`. 보안 데스크톱이 떠 있는데 helper가 없으면 `inputDesktop`은 `Unknown` |
| `secure_arm` | | 도우미 재등록/재시작(멱등, 등록엔 관리자 권한 필요) |
| `secure_sas` | `asUser` | SYSTEM에서 보안 주의 시퀀스 전송(Ctrl+Alt+Del 화면) |

실제 UAC 창을 누르는 전형적 흐름: `uac -mode prompt`(재부팅) → 상승하는 설치 프로그램/앱 실행 → `secure-shot`으로 창 확인 → **예/Yes**에 `secure-click -x -y`. 기본 샌드박스는 `EnableLUA=0`이라 설치가 조용히 자동 상승하므로, `prompt`/`desktop` 모드로 바꾸지 않으면 창이 뜨지 않는다.

### 에이전트 수명
| 액션 | 설명 |
|---|---|
| `restart_agent` | 종료 코드 0 → 런처가 재시작 (코드 재로드) |
| `stop_agent` | 종료 코드 99 → 런처도 종료 (샌드박스는 유지) |
| `shutdown` | 응답 후 게스트 OS 종료 → 샌드박스 창 닫힘 (`stop`이 사용) |

## 브리지 폴더 구조 (호스트 `%USERPROFILE%\WinSandboxBridge` = 샌드박스 `C:\Bridge`)
`agent\`(코드) `inbox\` `outbox\` `shots\`(스크린샷) `files\`(전송 스테이징, 자유 사용) `jobs\`(작업 출력) `logs\` `secure\`(보안 도우미: `inbox\` `outbox\` `shots\` `secure.status.json` 하트비트) `status.json`(2초마다 하트비트) `sandbox.wsb`(마지막 실행 설정).
