$dir = "C:\Users\Asus\.gemini\antigravity\scratch\ghati-drive"
$a = Join-Path $dir "assets"
$html = [System.IO.File]::ReadAllText((Join-Path $dir "src.html"), [System.Text.Encoding]::UTF8)

function To-DataUri($file, $mime) {
  $bytes = [System.IO.File]::ReadAllBytes((Join-Path $a $file))
  $b64 = [Convert]::ToBase64String($bytes)
  return "data:$mime;base64,$b64"
}

$map = @{
  "{{ASSET_FERRARI}}"       = To-DataUri "ferrari.glb" "model/gltf-binary"
  "{{ASSET_SEDAN}}"         = To-DataUri "sedan.glb" "model/gltf-binary"
  "{{ASSET_SUV}}"           = To-DataUri "suv.glb" "model/gltf-binary"
  "{{ASSET_TAXI}}"          = To-DataUri "taxi.glb" "model/gltf-binary"
  "{{ASSET_KENNEY_MAP}}"    = To-DataUri "colormap.png" "image/png"
  "{{ASSET_HDR}}"           = To-DataUri "syferfontein_18d_clear_puresky_1k.hdr" "application/octet-stream"
  "{{ASSET_ASPHALT_DIFF}}"  = To-DataUri "asphalt_diff_512.jpg" "image/jpeg"
  "{{ASSET_ASPHALT_NOR}}"   = To-DataUri "asphalt_nor_512.jpg" "image/jpeg"
  "{{ASSET_ASPHALT_ROUGH}}" = To-DataUri "asphalt_rough_512.jpg" "image/jpeg"
  "{{ASSET_GRAVEL_DIFF}}"   = To-DataUri "gravel_diff_512.jpg" "image/jpeg"
  "{{ASSET_GRAVEL_NOR}}"    = To-DataUri "gravel_nor_512.jpg" "image/jpeg"
}

$totalEmbed = 0
foreach ($k in $map.Keys) {
  $html = $html.Replace($k, $map[$k])
  $totalEmbed += $map[$k].Length
}

$out = Join-Path $dir "car-game.html"
[System.IO.File]::WriteAllText($out, $html, [System.Text.Encoding]::UTF8)
$fi = Get-Item $out
Write-Output ("Built car-game.html: {0:N2} MB (embedded data URIs: {1:N2} MB)" -f ($fi.Length / 1MB), ($totalEmbed / 1MB))
