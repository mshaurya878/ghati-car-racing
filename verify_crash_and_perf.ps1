$ErrorActionPreference = "Stop"
$dir = "C:\Users\Asus\.gemini\antigravity\scratch\ghati-drive"
$shots = Join-Path $dir "shots"

$port = 18493
$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://127.0.0.1:$port/")
$listener.Start()

$htmlBytes = [System.IO.File]::ReadAllBytes((Join-Path $dir "car-game.html"))
$srvRunspace = [runspacefactory]::CreateRunspace()
$srvRunspace.Open()
$srvPs = [powershell]::Create()
$srvPs.Runspace = $srvRunspace
$null = $srvPs.AddScript({
  param($listener, $htmlBytes)
  while ($listener.IsListening) {
    try {
      $ctx = $listener.GetContext()
      $resp = $ctx.Response
      if ($ctx.Request.Url.AbsolutePath -ne "/car-game.html") { $resp.StatusCode = 404; $resp.OutputStream.Close(); continue }
      $resp.ContentType = "text/html; charset=utf-8"
      $resp.ContentLength64 = $htmlBytes.Length
      $resp.OutputStream.Write($htmlBytes, 0, $htmlBytes.Length)
      $resp.OutputStream.Close()
    } catch { break }
  }
}).AddArgument($listener).AddArgument($htmlBytes)
$srvAsync = $srvPs.BeginInvoke()

$profile = Join-Path $dir "chrome_test_profile2"
if (Test-Path $profile) { Remove-Item -Recurse -Force $profile }
New-Item -ItemType Directory -Force -Path $profile | Out-Null
$cdpPort = 9230
$chrome = Start-Process -FilePath "C:\Program Files\Google\Chrome\Application\chrome.exe" -ArgumentList @(
  "--headless=new","--remote-debugging-port=$cdpPort","--user-data-dir=$profile",
  "--window-size=960,540","--enable-webgl","--use-gl=angle","--use-angle=swiftshader",
  "--enable-unsafe-swiftshader","--no-first-run","--no-default-browser-check",
  "--disable-background-timer-throttling","about:blank"
) -PassThru
Start-Sleep -Milliseconds 1400

try {
  $targets = Invoke-RestMethod "http://127.0.0.1:$cdpPort/json"
  $page = $targets | Where-Object { $_.type -eq "page" } | Select-Object -First 1
  $ws = New-Object System.Net.WebSockets.ClientWebSocket
  $ct = [System.Threading.CancellationToken]::None
  $ws.ConnectAsync([Uri]$page.webSocketDebuggerUrl, $ct).Wait()
  $script:cmdId = 0

  function Recv-Msg {
    $buf = New-Object byte[] 65536
    $ms = New-Object System.IO.MemoryStream
    do { $seg = New-Object System.ArraySegment[byte] -ArgumentList @(,$buf); $res = $ws.ReceiveAsync($seg, $ct).Result; $ms.Write($buf, 0, $res.Count) } while (-not $res.EndOfMessage)
    return [System.Text.Encoding]::UTF8.GetString($ms.ToArray()) | ConvertFrom-Json
  }
  function Send-Cdp($method, $params = @{}) {
    $script:cmdId++; $id = $script:cmdId
    $payload = @{ id = $id; method = $method; params = $params } | ConvertTo-Json -Depth 10 -Compress
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($payload)
    $ws.SendAsync((New-Object System.ArraySegment[byte] -ArgumentList @(,$bytes)), [System.Net.WebSockets.WebSocketMessageType]::Text, $true, $ct).Wait()
    while ($true) { $msg = Recv-Msg; if ($msg.id -eq $id) { return $msg.result } }
  }
  function Eval-Js($expr) { return (Send-Cdp "Runtime.evaluate" @{ expression = $expr; returnByValue = $true }).result.value }
  function Key-Event($type, $key, $code, $vk) { Send-Cdp "Input.dispatchKeyEvent" @{ type = $type; key = $key; code = $code; windowsVirtualKeyCode = $vk; nativeVirtualKeyCode = $vk } | Out-Null }
  function Save-Shot($name) { $r = Send-Cdp "Page.captureScreenshot" @{ format = "png" }; [System.IO.File]::WriteAllBytes((Join-Path $shots $name), [Convert]::FromBase64String($r.data)) }

  Send-Cdp "Page.enable" | Out-Null
  Send-Cdp "Page.navigate" @{ url = "http://127.0.0.1:$port/car-game.html" } | Out-Null

  # 1. Wait up to 10s in HIGH mode on SwiftShader to verify Performance Guard auto-drop to LOW
  for ($p = 0; $p -lt 20; $p++) {
    Start-Sleep -Milliseconds 500
    $pg = Eval-Js "({ q: window.__GHATI_TEST__().quality, toast: document.getElementById('toast').textContent, hidden: document.getElementById('toast').hidden })"
    if ($pg.q -eq 'low') { break }
  }
  Write-Output "Perf Guard check (after $($p*0.5)s): quality=$($pg.q), toast='$($pg.toast)', toastHidden=$($pg.hidden)"

  # 2. Switch to Hard mode and steer toward nearest traffic car ahead until 3 collisions -> Game Over
  Eval-Js "document.querySelector('#modes button[data-m=hard]').click()" | Out-Null
  Start-Sleep -Milliseconds 250
  $minLives = 3
  $toastSeen = ""
  for ($step = 0; $step -lt 140; $step++) {
    $st = Eval-Js "window.__GHATI_TEST__()"
    if ($st.lives -lt $minLives) {
      $toastSeen = Eval-Js "document.getElementById('toast').textContent"
      Write-Output "Collision observed at step $step! dist=$($st.dist)m, lives=$($st.lives), over=$($st.over), toast='$toastSeen'"
      $minLives = $st.lives
    }
    if ($st.over) { break }
    # Note: +off is along side(i) = (-1,0,0) = RIGHT side of road; ArrowLeft (+heading) moves toward +X (-off)!
    # So to increase off (move toward +off), we need negative relHeading (ArrowRight); to decrease off, positive relHeading (ArrowLeft).
    $errOff = $st.targetOff - $st.off
    $wantAngle = [Math]::Max(-0.32, [Math]::Min(0.32, -$errOff * 0.08))
    $dAng = $wantAngle - $st.relHeading
    if ($dAng -gt 0.04) {
      Key-Event "keyDown" "ArrowLeft" "ArrowLeft" 37
      Start-Sleep -Milliseconds 100
      Key-Event "keyUp" "ArrowLeft" "ArrowLeft" 37
    } elseif ($dAng -lt -0.04) {
      Key-Event "keyDown" "ArrowRight" "ArrowRight" 39
      Start-Sleep -Milliseconds 100
      Key-Event "keyUp" "ArrowRight" "ArrowRight" 39
    }
    Start-Sleep -Milliseconds 250
  }
  $final = Eval-Js "({ lives: window.__GHATI_TEST__().lives, dist: window.__GHATI_TEST__().dist, over: window.__GHATI_TEST__().over, msg: document.getElementById('msg').textContent, overHidden: document.getElementById('over').hidden })"
  Write-Output "Final Crash Check: minLives=$minLives, lives=$($final.lives), dist=$($final.dist)m, over=$($final.over), msg='$($final.msg)', overHidden=$($final.overHidden)"
  Save-Shot "shot_crash_check.png"

  if ($final.over) {
    Eval-Js "document.getElementById('again').click()" | Out-Null
    Start-Sleep -Milliseconds 300
    $restarted = Eval-Js "window.__GHATI_TEST__()"
    Write-Output "Restart button check: lives=$($restarted.lives), over=$($restarted.over), dist=$($restarted.dist)"
  }
  $ws.Dispose()
} finally {
  if ($chrome -and -not $chrome.HasExited) { Stop-Process -Id $chrome.Id -Force -ErrorAction SilentlyContinue }
  $listener.Stop(); $listener.Close(); $srvPs.Dispose(); $srvRunspace.Close()
}
