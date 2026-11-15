# sbx.ps1 アクションリファレンス

[English](../references/actions.md) | [한국어](actions.ko.md) | **日本語** | [简体中文](actions.zh-CN.md)

すべての応答: `{"ok":bool, "action":..., "result":{...}, "error":"...", "ms":処理時間}`。
パラメーターは `-name value`、`-name=value`、`-flag`、`-paramsJson '{...}'`、`-paramsFile f.json` で渡します。
`-textFile/-commandFile/-valueFile <ホストのファイル>` はファイルの内容を `text/command/value` に入れます。
ホスト専用オプション: `-wait <秒>`(応答の待ち時間、既定値は max(60, timeout+30))、`-force`(ハートビート確認を省略)。

## ホストアクション

| アクション | パラメーター | 説明 |
|---|---|---|
| `check` | | インストール / ハイパーバイザー / 再起動待ち / ブリッジパスを診断し、`hints` を返す |
| `start` | `-noNetwork` `-memory MB(4096)` `-vgpu` `-noClipboard` `-map "host[=sandbox][;ro]\|..."` `-timeout 240` | .wsb を作成して起動し、エージェントのハートビートまで待って `info` を返す。手動で開いたサンドボックスが既に動いていれば、代わりにそれにアタッチする(`attach` 参照。設定オプションは警告付きで無視) |
| `attach` | `-id` `-map "host[=sandbox][;ro]\|..."` `-timeout 240` | エージェントなしで既に動いているサンドボックス(スタートメニューから開いたものなど)に、再起動せずにエージェントを追加。`wsb.exe`(Windows 11 24H2+)でブリッジを `C:\Bridge` に共有し、サインイン中のセッションでランチャーを起動。`attached` + `info` または `alreadyRunning` を返す |
| `stop` | `-kill` | ゲストをシャットダウン → 残ったプロセスを強制終了 |
| `status` | | ハートビート(`ageSeconds`)、サンドボックスのプロセス |
| `logs` | `-lines 40` | agent.log / launcher.log の末尾 |
| `update-agent` | | `scripts/agent/*` をブリッジにコピーしてエージェントを再起動 |
| `run` | `-path ホストのファイル\|フォルダー\|URL` または `-sandboxPath`、`-args`、`-wait`、`-timeout 600`、`-silent`(msi)、`-withFolder`、`-entry`(zip/iso 内のファイル)、`-dst サンドボックスのフォルダー(デスクトップ)`、`-as 種類`、`-waitWindow`、`-screenshot`、`-settle 3`、`-noStart`、`-bootTimeout 240` + `start` のオプション | 必要なら起動 → コピー → 種類に応じて実行。結果: `kind, mode(wait\|launch), sandboxPath, command, exec{exitCode,stdout,stderr}` または `launch{pid}`、`extractedTo/mountedAt`、`screenshot`、`boot`。種類の表は SKILL.md を参照 |
| `host_screenshot` | `-area display\|window`(display = ゲスト画面のみ)、`-method auto\|print\|screen`、`-x -y -width -height`(切り抜き、サンドボックス座標)、`-scale 1.0`、`-name`(`.jpg` なら JPEG)、`-dst ホストのパス`、`-restore`、`-activate`、`-settle 2.5`(復元直後は古いフレームが残るため待機) | サンドボックスのウィンドウを**ホストから**キャプチャ。エージェント不要なので、ゲストが画面キャプチャを禁止している場合、エージェントが固まった場合、起動中でも動作(UAC/ロック画面は `secure-shot` を使用)。`print`(PrintWindow)はウィンドウが隠れていても可、`screen` はホスト画面のコピーなのでウィンドウが最前面にある必要あり。`auto` = print、空画像なら screen。最小化中は `-restore` がないと失敗。結果: `hostPath, method, area, blank, region, scale, window, hostRect, warnings`(display は `screenshot` と同じ座標変換)。セキュアデスクトップ中、およびホスト画面が表示されていない間(ロック/最小化されたリモートデスクトップ)は黒画面(`blank: true`) |
| `host_click` | `-x* -y*`(サンドボックス座標)、`-button`、`-double`、`-count`、`-method post\|input`、`-restore` | **ホストから**クリック。`post`(既定)はサンドボックスクライアントの RDP 入力ウィンドウにマウスメッセージを送り、ゲストはそれをデバイス入力として受け取る。UIPI、BlockInput、注入入力を無視するアプリを通過し、エージェント不要で、ホストのカーソルとフォーカスに触れない。`input` はサンドボックスウィンドウを前面に出して実際のホストマウスを使い、カーソルと元のアクティブウィンドウを戻す。ウィンドウが最小化されていないこと(`-restore`)。結果は確認されないのでスクリーンショットで確認 |
| `host_drag` | `-x1* -y1* -x2* -y2*`、`-button`、`-steps 20`、`-duration 300` | ホストからドラッグ(post) |
| `host_move` | `-x* -y*` | ホストからゲストのカーソルを移動(post) |
| `push` | `-src ホストのパス -dst サンドボックスのパス` | ファイル/フォルダーをサンドボックスへコピー |
| `pull` | `-src サンドボックスのパス -dst ホストのパス` | ファイル/フォルダーをホストへコピー |
| `call` | `call <action> -paramsJson ...` | 任意のエージェントアクションを呼び出す |
| `secure-shot` | `-name` | **現在の入力デスクトップ**（UAC/ロック/Ctrl+Alt+Del を含む）の全画面キャプチャ。`file, hostPath, desktop` |
| `secure-click` | `-x* -y*`、`-button`、`-count` | 現在の入力デスクトップでクリック |
| `secure-type` | `-text*` | 現在の入力デスクトップに Unicode 入力 |
| `secure-keys` | `-keys*`、`-repeat`、`-delay` | 現在の入力デスクトップにキー入力（`ctrl+alt+del` 形式） |
| `secure-move` | `-x* -y*` | 現在の入力デスクトップでカーソル移動 |
| `secure-desktop` | | 現在の入力デスクトップ名（`Default`, `Winlogon` など） |
| `secure-sas` | `-asUser` | セキュア アテンション シーケンスを送信（Ctrl+Alt+Del 画面を開く） |

`secure-*` ホストアクションはエージェントを介さず SYSTEM ヘルパーと**直接**通信する。UAC プロンプトが出ているときはエージェントがブロックされる（その `launch`/`exec` が応答待ちになる）ため、この直接経路を使う。

## エージェントアクション(サンドボックス内)

### コマンド / プロセス
| アクション | パラメーター | 結果 |
|---|---|---|
| `ping` | | `pong, agent, pid` |
| `info` | | OS、ユーザー、elevated、メモリ、IPv4、画面 |
| `exec` | `command`*、`shell powershell\|cmd`、`timeout 120`、`cwd`、`maxChars 200000` | `exitCode, stdout, stderr, timedOut, durationMs, truncated`(UTF-8)。タイムアウト時はプロセスツリーを終了 |
| `job_start` | `command`*、`shell`、`cwd` | `jobId, pid, stdoutFile` — バックグラウンドで実行 |
| `job_status` | `id`(省略時は一覧)、`maxChars 20000` | `running, exitCode, ended, stdout, stderr`(末尾)。終了したジョブは直近 100 件のみ保持し、それより古いジョブの出力は `jobs\<id>.out.txt` に残る |
| `job_stop` | `id`* | プロセスツリーを終了 |
| `launch` | `path`*、`args`、`cwd`、`admin`、`waitWindow`、`timeout 20` | `pid, name` — GUI アプリを起動(切り離し) |
| `ps` | `name '*'`(ワイルドカード)、`max 200` | `pid, name, title, memMB, cpu`(メモリの降順)。スキル自身のプロセスと重要な OS プロセスには `role agent\|launcher\|secure\|system` を付与 |
| `kill` | `pid` または `name`、`unprotect` | `killed, skipped, notFound`。プロセスツリーごと終了。スキル自身のプロセス(エージェント・ランチャー・secure helper。すべて `powershell.exe`)と、終了するとサンドボックスのセッションが終わる重要な OS プロセス(`CExecSvc`、`csrss`、`wininit`、`winlogon`、`services`、`lsass`、`smss`)は既定では終了せず、`role`・`reason` 付きで `skipped` に返す。これらの親プロセスを終了してもこれらは残す。`unprotect` で保護を外せるが、エージェント自身は常にスキップ(`restart_agent` / `stop_agent` を使う) |
| `sleep` | `ms 1000` | |

### 画面 / マウス
| アクション | パラメーター | 結果 |
|---|---|---|
| `screen` | | 仮想画面、モニター一覧、dpi、カーソル |
| `screenshot` | `name`、`scale 1.0`、`x y width height`(領域)または `title/hwnd/process`(ウィンドウ)、`cursor true`、名前が `.jpg` なら JPEG、`-cross`(ホスト側) | `file, hostPath, region, scale, cursor`。領域内に `SetWindowDisplayAffinity` でキャプチャを拒否するウィンドウがあると(画像では黒または欠落) `blockedWindows[{hwnd,title,process,pid,affinity,rect}]` と `warning`。`-cross` を付けるとホストキャプチャを `hostScreenshot`(失敗時は `hostScreenshotError`)として添付。サンドボックスのウィンドウが最小化されていれば `-restore` を追加。display affinity を使わない保護(DRM 動画など)は検出できない |
| `cursor` | | `x, y` |
| `move` | `x* y*`、`steps`、`duration ms` | steps>1 で滑らかに移動 |
| `click` | `x y`(省略時は現在位置)、`button left\|right\|middle\|x1\|x2`、`double`、`count`、`modifiers "ctrl+shift"`、`method auto\|input\|secure\|uia\|message`、`verify` | `method`(成功した方法)、`target`(その位置のウィンドウ: `class, process, integrity, uipiBlocked, enabled, root`)、フォールバックした場合は `attempts`。`auto` = SendInput → SYSTEM ヘルパー → その位置の要素の UIA パターン → ウィンドウメッセージ(`BM_CLICK` / `WM_*BUTTON*`)の順で、使えない方法は飛ばす。エージェントより権限の高い対象はヘルパーから。修飾キー付きは `input`/`message` のみ、左シングルクリック以外は `uia` を除外。`verify` は対象ウィンドウのピクセルを前後で比較し、変化がなければ次の方法へ |
| `mouse_down` / `mouse_up` | `x y`、`button` | 手動ドラッグ / 長押し |
| `drag` | `x1* y1* x2* y2*`、`button`、`steps 20`、`duration 300`、`method auto\|input\|message`、`verify` | `message` は押下/移動/解放を開始位置のウィンドウに直接送る |
| `scroll` | `x y`、`clicks -3`(負の値 = 下/左)、`horizontal`、`method auto\|input\|message`、`verify` | `message` はその位置のウィンドウに `WM_MOUSEWHEEL` を送る |
| `hit_test` | `x y`(省略時はカーソル) | その位置をクリックすると何に当たるか: `target{hwnd,class,text,enabled,root,process,integrity,agentIntegrity,uipiBlocked,foreground}`、`input{cursor,cursorClipped,clipRect,inputDesktop,secureHelper}`、`uia` 要素、`uiaActionable`、`hints`。クリックが効かないときに実行 |

### キーボード
| アクション | パラメーター | 説明 |
|---|---|---|
| `type` | `text`*、`delay ms 0` | KEYEVENTF_UNICODE で直接入力 — 日本語/韓国語/絵文字も可、IME の状態に依存しない。`\n`=Enter、`\t`=Tab。前面ウィンドウがエージェントより権限が高い場合は SYSTEM ヘルパー経由で入力(`-direct` で無効、`keys` も同様) |
| `keys` | `keys`*、`repeat 1`、`delay 50` | `"ctrl+shift+esc"` は同時押し、スペース区切りは順次: `"ctrl+a ctrl+c tab enter"` |
| `key_down` / `key_up` | `keys`* | 押したまま保持 / 解放(例: shift を押したままクリック) |

キー名: `ctrl alt shift win enter tab esc space backspace delete insert home end pageup pagedown up down left right f1..f24 capslock numlock printscreen pause apps hangul hanja num0..num9 multiply add subtract decimal divide plus minus comma period volumeup volumedown volumemute mediaplay medianext mediaprev browserback browserforward browserrefresh`、英数字 1 文字、記号 1 文字(`/`、`;` など)、`0x41` のような仮想キーコード。`+` キー自体は `plus`。

### ウィンドウ
| アクション | パラメーター | 結果 |
|---|---|---|
| `windows` | `title`(部分一致/ワイルドカード)、`process`、`class`、`all`(非表示を含む) | `hwnd, title, class, pid, process, x, y, width, height, minimized, maximized, foreground` |
| `foreground` | | 現在のフォアグラウンドウィンドウ |
| `window` | `op focus\|minimize\|maximize\|restore\|close\|move`*、対象 `hwnd\|title\|process`、move の場合は `x y width height` | `ok, window` |
| `wait_window` | `title/process/class`、`timeout 30`、`gone`(消えるまで待つ) | `found, window, waitedMs` |

### UI Automation
対象ウィンドウ: `hwnd|title|process`(省略時はフォアグラウンドウィンドウ)。要素の検索: `name`、`id`(AutomationId)、`type`(Button、Edit、MenuItem など — すべて `-like` ワイルドカード)、`index 0`。

| アクション | パラメーター | 結果 |
|---|---|---|
| `ui_tree` | `depth 3`、`max 400` | ツリー: `name, type, id, class, enabled, rect, center, value` |
| `ui_find` | `name/id/type`、`max 50` | 一致した要素の一覧 |
| `ui_invoke` | `name/id/type`*、`index` | Invoke → Toggle → SelectionItem → ExpandCollapse パターンの順に試し、なければ中央をクリック。`method` を返す |
| `ui_set_value` | `name/id/type`*、`value`* | ValuePattern.SetValue、なければフォーカス → Ctrl+A → 入力 |

### ファイル / クリップボード
| アクション | パラメーター | 説明 |
|---|---|---|
| `ls` | `path`、`max 500` | 名前、dir、サイズ、更新日時 |
| `read_text` | `path`*、`maxChars` | テキストを読む |
| `write_text` | `path`*、`text`、`append` | UTF-8(BOM なし)で書き込み、親フォルダーを自動作成 |
| `copy` | `src*`、`dst*` — `bridge:files/x` は `C:\Bridge\files\x` | サンドボックス内でコピー(再帰) |
| `delete` | `path`* | 再帰的に削除 |
| `clipboard_get` / `clipboard_set` | `text` | サンドボックスのクリップボード |

### ネットワーク
| アクション | パラメーター | 説明 |
|---|---|---|
| `network` | `state on\|off\|internet-off\|status`(既定 `status`)、`block "a,b"`、`unblock "a,b"\|all`、`resolve`、`timeout 30`、`check true`、`probe 1.1.1.1:443` | 実行中にゲストのネットワークを制御する(再起動不要)。`off` はアダプターを無効化し、ホスト↔サンドボックスを含むすべての IP 通信を遮断する。`internet-off` はファイアウォール規則ですべてのパブリック アドレスを遮断し、ホスト・ローカル ネットワーク・DNS は動作し続ける。`on` は両方を元に戻し、IPv4 アドレスを得るまで最大 `timeout` 秒待つ。`block` は IP、CIDR、範囲、ホスト名、URL を受け取る: アドレスは送信方向のファイアウォール遮断規則になり(確立済みの接続も切れる)、ホスト名は hosts ファイルに `0.0.0.0` として入る(その名前のみ、ワイルドカード不可、確立済みの接続は残る)。`resolve` を付けると、その名前が現在解決される IP もファイアウォールで遮断する。遮断は `unblock` するまで残る(`on` では消えない)。ブリッジはマップされたフォルダーなので、どの状態でもエージェント・マップされたフォルダー・push/pull・クリップボード共有は動作する。`state`(`on`/`off`/`internet-off`/`none`)、`changed`、`adapters[]`、`ipv4`、`blocked{domains[{name,resolvedIps}],addresses[]}`、`added`、`removed`、`ready`、`internet`(`probe` への実際の TCP 接続確認、`-check false` で省略)を返す。変更には昇格したエージェントが必要。`-noNetwork` で起動したサンドボックスにはアダプターがなく(`none`)、`on` は失敗する |

### エージェントのライフサイクル
| アクション | 説明 |
|---|---|
| `restart_agent` | 終了コード 0 → ランチャーが再起動(コードを再読み込み) |
| `stop_agent` | 終了コード 99 → ランチャーも終了(サンドボックスは維持) |
| `shutdown` | 応答後にゲスト OS をシャットダウン → サンドボックスのウィンドウが閉じる(`stop` が使用) |

### セキュア デスクトップ (UAC / ロック画面 / Ctrl+Alt+Del)
SYSTEM ヘルパー(スケジュール タスク `SbxSecure`、**昇格した**サンドボックス起動時に自動常駐、AtStartup トリガーで再起動後も維持)が対話型セッションで動き、現在アクティブなデスクトップを問わずキャプチャ/クリック/入力する — エージェント自身が届かないセキュア デスクトップも含む。上記のホスト直接 `secure-*` アクションで操作するか(プロンプトがエージェントを塞ぐときに推奨)、エージェントの自動ルーティングに任せる(入力デスクトップが `Default` でないとき `screenshot`/`click`/`type`/`keys` がヘルパーへ自動転送。`-secure` で強制、`-direct` で直接経路)。

| アクション | パラメータ | 説明 |
|---|---|---|
| `uac` | `mode off\|prompt\|desktop\|allow`(既定 `prompt`)、`reboot true` | UAC ポリシーを設定し、`EnableLUA` が変われば再起動(ヘルパーは AtStartup で再常駐)。`off`=サンドボックス既定(完全昇格・プロンプトなし)、`prompt`=セキュア デスクトップの実 UAC、`desktop`=通常デスクトップの UAC(エージェントが直接クリック)、`allow`=プロンプトなしで昇格。**昇格したエージェントが必要**(新規起動)、UAC を上げる前に実行。`rebootRequired/rebooting` を返す |
| `secure_status` | | `armed, task, inputDesktop, elevated, helper{pid,desktop,...}`。セキュアデスクトップ表示中に helper が動いていなければ `inputDesktop` は `Unknown` |
| `secure_arm` | | ヘルパーを再登録/再起動(冪等、登録には昇格が必要) |
| `secure_sas` | `asUser` | SYSTEM からセキュア アテンション シーケンス送信(Ctrl+Alt+Del 画面) |

実際の UAC プロンプトをクリックする流れ: `uac -mode prompt`(再起動) → 昇格するインストーラー/アプリを実行 → `secure-shot` でプロンプト確認 → **はい/Yes** に `secure-click -x -y`。既定のサンドボックスは `EnableLUA=0` なのでインストールは静かに自動昇格し、`prompt`/`desktop` モードに切り替えない限りプロンプトは出ない。

## ブリッジフォルダーの構成(ホスト `%USERPROFILE%\WinSandboxBridge` = サンドボックス `C:\Bridge`)
`agent\`(コード) `inbox\` `outbox\` `shots\`(スクリーンショット) `files\`(転送用ステージング、自由に使用可) `jobs\`(ジョブ出力) `logs\` `status.json`(2 秒ごとのハートビート) `sandbox.wsb`(最後の起動設定)。
