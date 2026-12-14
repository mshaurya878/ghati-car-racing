$ErrorActionPreference = "Stop"
$dir = "C:\Users\Asus\.gemini\antigravity\scratch\ghati-drive"
$shots = Join-Path $dir "shots"
New-Item -ItemType Directory -Force -Path $shots | Out-Null

# 1. Start lightweight HttpListener on random free port
$port = 18492
$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://127.0.0.1:$port/")
$listener.Start()

$htmlBytes = [System.IO.File]::ReadAllBytes((Join-Path $dir "car-game.html"))
$srvRunspace = [runspacefactory]::CreateRunspace()
$srvRunspace.Open()
$srvPs = [powershell]::Create()
$srvPs.Runspace = $srvRunspace
$badPaths = [System.Collections.Concurrent.ConcurrentBag[string]]::new()
$null = $srvPs.AddScript({
  param($listener, $htmlBytes, $badPaths)
  while ($listener.IsListening) {
    try {
      $ctx = $listener.GetContext()
      $resp = $ctx.Response
      if ($ctx.Request.Url.AbsolutePath -ne "/car-game.html") {
        $badPaths.Add($ctx.Request.Url.AbsolutePath)
        $resp.StatusCode = 404
        $resp.OutputStream.Close()
        continue
      }
      $resp.ContentType = "text/html; charset=utf-8"
      $resp.ContentLength64 = $htmlBytes.Length
      $resp.OutputStream.Write($htmlBytes, 0, $htmlBytes.Length)
      $resp.OutputStream.Close()
    } catch { break }
  }
}).AddArgument($listener).AddArgument($htmlBytes).AddArgument($badPaths)
$srvAsync = $srvPs.BeginInvoke()

# 2. Launch headless Chrome with CDP
$profile = Join-Path $dir "chrome_test_profile"
if (Test-Path $profile) { Remove-Item -Recurse -Force $profile }
New-Item -ItemType Directory -Force -Path $profile | Out-Null
$cdpPort = 9229
$chrome = Start-Process -FilePath "C:\Program Files\Google\Chrome\Application\chrome.exe" -ArgumentList @(
  "--headless=new",
  "--remote-debugging-port=$cdpPort",
  "--user-data-dir=$profile",
  "--window-size=1280,720",
  "--enable-webgl",
  "--use-gl=angle",
  "--use-angle=swiftshader",
  "--enable-unsafe-swiftshader",
  "--no-first-run",
  "--no-default-browser-check",
  "--disable-background-timer-throttling",
  "about:blank"
) -PassThru

Start-Sleep -Milliseconds 1500

try {
  $targets = Invoke-RestMethod "http://127.0.0.1:$cdpPort/json"
  $page = $targets | Where-Object { $_.type -eq "page" } | Select-Object -First 1
  $wsUrl = $page.webSocketDebuggerUrl

  $ws = New-Object System.Net.WebSockets.ClientWebSocket
  $ct = [System.Threading.CancellationToken]::None
  $ws.ConnectAsync([Uri]$wsUrl, $ct).Wait()

  $script:cmdId = 0
  $script:consoleErrors = New-Object System.Collections.Generic.List[string]
  $script:pageErrors = New-Object System.Collections.Generic.List[string]

  function Recv-Msg {
    $buf = New-Object byte[] 65536
    $ms = New-Object System.IO.MemoryStream
    do {
      $seg = New-Object System.ArraySegment[byte] -ArgumentList @(,$buf)
      $res = $ws.ReceiveAsync($seg, $ct).Result
      $ms.Write($buf, 0, $res.Count)
    } while (-not $res.EndOfMessage)
    return [System.Text.Encoding]::UTF8.GetString($ms.ToArray()) | ConvertFrom-Json
  }

  function Send-Cdp($method, $params = @{}) {
    $script:cmdId++
    $id = $script:cmdId
    $payload = @{ id = $id; method = $method; params = $params } | ConvertTo-Json -Depth 10 -Compress
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($payload)
    $seg = New-Object System.ArraySegment[byte] -ArgumentList @(,$bytes)
    $ws.SendAsync($seg, [System.Net.WebSockets.WebSocketMessageType]::Text, $true, $ct).Wait()
    while ($true) {
      $msg = Recv-Msg
      if ($msg.method -eq "Runtime.consoleAPICalled") {
        if ($msg.params.type -in @("error", "assert")) {
          $txt = ($msg.params.args | ForEach-Object { $_.value }) -join " "
          $script:consoleErrors.Add($txt)
        }
      } elseif ($msg.method -eq "Runtime.exceptionThrown") {
        $script:pageErrors.Add(($msg.params.exceptionDetails.text + " " + $msg.params.exceptionDetails.exception.description))
      } elseif ($msg.method -eq "Log.entryAdded" -and $msg.params.entry.level -eq "error") {
        $script:consoleErrors.Add($msg.params.entry.text)
      }
      if ($msg.id -eq $id) {
        if ($msg.error) { throw "CDP error on $method : $($msg.error.message)" }
        return $msg.result
      }
    }
  }

  function Eval-Js($expr) {
    $r = Send-Cdp "Runtime.evaluate" @{ expression = $expr; returnByValue = $true }
    return $r.result.value
  }

  function Save-Shot($name) {
    $r = Send-Cdp "Page.captureScreenshot" @{ format = "png" }
    [System.IO.File]::WriteAllBytes((Join-Path $shots $name), [Convert]::FromBase64String($r.data))
  }

  function Key-Event($type, $key, $code, $vk) {
    Send-Cdp "Input.dispatchKeyEvent" @{ type = $type; key = $key; code = $code; windowsVirtualKeyCode = $vk; nativeVirtualKeyCode = $vk } | Out-Null
  }

  Send-Cdp "Page.enable" | Out-Null
  Send-Cdp "Runtime.enable" | Out-Null
  Send-Cdp "Log.enable" | Out-Null

  Send-Cdp "Page.navigate" @{ url = "http://127.0.0.1:$port/car-game.html" } | Out-Null
  for ($w = 0; $w -lt 25; $w++) {
    Start-Sleep -Milliseconds 300
    $probe = Eval-Js "window.__GHATI_TEST__()"
    if ($probe.hasFerrari -and $probe.v -gt 2) { break }
  }

  $s1 = Eval-Js "window.__GHATI_TEST__()"
  Write-Output "=== Initial State ==="
  $s1 | Format-List
  Save-Shot "shot_1_initial.png"
  Start-Sleep -Milliseconds 300

  # Test steering with ArrowLeft
  $h0 = (Eval-Js "window.__GHATI_TEST__()").heading
  Key-Event "keyDown" "ArrowLeft" "ArrowLeft" 37
  Start-Sleep -Milliseconds 1100
  $s2 = Eval-Js "window.__GHATI_TEST__()"
  Save-Shot "shot_2_steer.png"
  Key-Event "keyUp" "ArrowLeft" "ArrowLeft" 37
  Write-Output ("Steer check: steer={0:N3}, dHeading={1:N3}" -f $s2.steer, ($s2.heading - $h0))

  # Test boost with ArrowUp
  $n0 = $s2.nitro
  Key-Event "keyDown" "ArrowUp" "ArrowUp" 38
  Start-Sleep -Milliseconds 700
  $s3 = Eval-Js "window.__GHATI_TEST__()"
  Save-Shot "shot_3_boost.png"
  Key-Event "keyUp" "ArrowUp" "ArrowUp" 38
  Write-Output ("Boost check: nitro0={0:N2} -> nitro1={1:N2}" -f $n0, $s3.nitro)

  # Test Low/High graphics toggle button (#gfx) and stay in LOW for faster software-rendered collision drive
  $qBefore = Eval-Js "document.getElementById('gfx').textContent"
  if ($qBefore -eq "HIGH") { Eval-Js "document.getElementById('gfx').click()" | Out-Null }
  Start-Sleep -Milliseconds 400
  $sLow = Eval-Js "window.__GHATI_TEST__()"
  $qAfter = Eval-Js "document.getElementById('gfx').textContent"
  Write-Output "Graphics toggle check: $qBefore -> $qAfter (LOW drawCalls=$($sLow.drawCalls), tris=$($sLow.triangles))"

  # Test Hard mode collision until lives drop (drive straight into oncoming traffic lane +2.6)
  Eval-Js "document.querySelector('#modes button[data-m=hard]').click()" | Out-Null
  Start-Sleep -Milliseconds 300
  $livesStart = (Eval-Js "window.__GHATI_TEST__()").lives
  $minLives = $livesStart
  # Steer into lane +2.6 (ArrowRight) and cruise/weave gently without blocking render loop
  Key-Event "keyDown" "ArrowRight" "ArrowRight" 39
  Start-Sleep -Milliseconds 220
  Key-Event "keyUp" "ArrowRight" "ArrowRight" 39
  for ($step = 0; $step -lt 22; $step++) {
    Start-Sleep -Milliseconds 900
    $st = Eval-Js "window.__GHATI_TEST__()"
    if ($st.lives -lt $minLives) { $minLives = $st.lives }
    if ($st.over -or $minLives -le 0) { break }
    if ($step % 4 -eq 1) { Key-Event "keyDown" "ArrowLeft" "ArrowLeft" 37; Start-Sleep -Milliseconds 120; Key-Event "keyUp" "ArrowLeft" "ArrowLeft" 37 }
    elseif ($step % 4 -eq 3) { Key-Event "keyDown" "ArrowRight" "ArrowRight" 39; Start-Sleep -Milliseconds 120; Key-Event "keyUp" "ArrowRight" "ArrowRight" 39 }
  }
  $sCrash = Eval-Js "window.__GHATI_TEST__()"
  $overHidden = Eval-Js "document.getElementById('over').hidden"
  $overMsg = Eval-Js "document.getElementById('msg').textContent"
  Save-Shot "shot_4_after_traffic.png"
  Write-Output "Crash check: livesStart=$livesStart, minLives=$minLives, livesNow=$($sCrash.lives), over=$($sCrash.over), overMsg='$overMsg'"

  # Test Reset
  Eval-Js "document.getElementById('reset').click()" | Out-Null
  Start-Sleep -Milliseconds 500
  $sReset = Eval-Js "window.__GHATI_TEST__()"
  Write-Output "Reset check: lives=$($sReset.lives), dist=$($sReset.dist), over=$($sReset.over)"

  # Test Portrait 390x844
  Send-Cdp "Emulation.setDeviceMetricsOverride" @{ width = 390; height = 844; deviceScaleFactor = 2; mobile = $true } | Out-Null
  Start-Sleep -Milliseconds 600
  $portrait = Eval-Js "(() => { const g=document.getElementById('game'); const r=g.getBoundingClientRect(); return { w: r.width, h: r.height, transform: getComputedStyle(g).transform, scrollW: document.documentElement.scrollWidth, innerW: window.innerWidth, canvasW: document.getElementById('view').clientWidth, canvasH: document.getElementById('view').clientHeight }; })()"
  Write-Output "=== Portrait 390x844 ==="
  $portrait | Format-List
  Save-Shot "shot_5_portrait_390x844.png"

  Write-Output "=== Console / Page Errors ==="
  Write-Output "Unexpected local paths: $($badPaths -join ', ')"
  Write-Output "Console errors: $($script:consoleErrors.Count)"
  $script:consoleErrors | ForEach-Object { Write-Output "  ERR: $_" }
  Write-Output "Page errors: $($script:pageErrors.Count)"
  $script:pageErrors | ForEach-Object { Write-Output "  PAGEERR: $_" }

  $ws.Dispose()
} finally {
  if ($chrome -and -not $chrome.HasExited) { Stop-Process -Id $chrome.Id -Force -ErrorAction SilentlyContinue }
  $listener.Stop()
  $listener.Close()
  $srvPs.Dispose()
  $srvRunspace.Close()
}
