# 抓取头像.ps1 —— 自动给 index.html 里 LOYAL 名单中 avatar 为空的人填上 Steam 头像地址
# 用法（在 PowerShell 里运行）：
#   .\抓取头像.ps1              # 只补 avatar 为空的条目，已填的跳过
#   .\抓取头像.ps1 -Refresh     # 所有有条目重新抓一遍，覆盖原 avatar
# 说明：按条目里的 steamid64 查询（没填就尝试从 steam 主页链接里取），
#       需要能访问 steamcommunity.com；抓不到的人保持首字圆徽，不会出错。
param(
  [string]$Path = (Join-Path $PSScriptRoot "index.html"),
  [switch]$Refresh
)
$ErrorActionPreference = 'Stop'
if (-not (Test-Path -LiteralPath $Path)) { Write-Host "找不到文件：$Path"; exit 1 }

$bytes = [IO.File]::ReadAllBytes($Path)
$hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
$html = [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8)

$blockMatch = [regex]::Match($html, '(?s)(const\s+LOYAL\s*=\s*\[)(.*?)(\r?\n\s*\];)')
if (-not $blockMatch.Success) { Write-Host 'index.html 里没找到 const LOYAL = [ ... ]; 名单'; exit 1 }
$block = $blockMatch.Groups[2].Value
$blockStart = $blockMatch.Groups[2].Index

$cache = @{}
function Get-SteamAvatar([string]$sid) {
  if ($cache.ContainsKey($sid)) { return $cache[$sid] }
  $url = "https://steamcommunity.com/profiles/$sid/?xml=1"
  $res = $null
  for ($try = 1; $try -le 2 -and -not $res; $try++) {
    try {
      $r = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 15 -Headers @{ 'User-Agent' = 'Mozilla/5.0' }
      if ($r.Content -match '<avatarFull>\s*(?:<!\[CDATA\[)?(.*?)(?:\]\]>)?\s*</avatarFull>') { $res = $Matches[1].Trim() }
    } catch { Start-Sleep -Milliseconds 500 }
  }
  $cache[$sid] = $res
  return $res
}

$objs = [regex]::Matches($block, '\{[^{}]*\}')
$edits = @()   # 每项：@(起始偏移, 长度, 新文本)
$ok = 0; $skip = 0; $fail = @()
foreach ($o in $objs) {
  $t = $o.Value
  $avM = [regex]::Match($t, 'avatar\s*:\s*"([^"]*)"')
  if ($avM.Success -and $avM.Groups[1].Value.Trim() -ne '' -and -not $Refresh) { $skip++; continue }
  $sid = ''
  $sidM = [regex]::Match($t, 'steamid64\s*:\s*"(\d{17})"')
  if ($sidM.Success) { $sid = $sidM.Groups[1].Value }
  if (-not $sid) {
    $urlM = [regex]::Match($t, 'profiles/(\d{17})')
    if ($urlM.Success) { $sid = $urlM.Groups[1].Value }
  }
  $nameM = [regex]::Match($t, 'name\s*:\s*"([^"]*)"')
  $name = if ($nameM.Success) { $nameM.Groups[1].Value } else { '(未命名)' }
  if (-not $sid) { $fail += "$name（没填 steamid64 或主页链接）"; continue }
  $av = Get-SteamAvatar $sid
  if (-not $av) { $fail += "$name（$sid 查询失败）"; continue }
  if ($avM.Success) {
    $newT = $t.Substring(0, $avM.Groups[1].Index) + $av + $t.Substring($avM.Groups[1].Index + $avM.Groups[1].Length)
  } else {
    $newT = [regex]::Replace($t, '\s*\}', ', avatar: "' + $av + '" }')
  }
  $edits += @{ Start = $o.Index; Len = $o.Length; New = $newT }
  $ok++
  Write-Host "已抓到：$name -> $av"
}

if ($edits.Count -gt 0) {
  $sb = $block
  foreach ($e in ($edits | Sort-Object { $_.Start } -Descending)) {
    $sb = $sb.Substring(0, $e.Start) + $e.New + $sb.Substring($e.Start + $e.Len)
  }
  $newHtml = $html.Substring(0, $blockStart) + $sb + $html.Substring($blockStart + $block.Length)
  $enc = New-Object Text.UTF8Encoding($hasBom)
  [IO.File]::WriteAllText($Path, $newHtml, $enc)
}
Write-Host ("完成：填入 {0} 条，跳过（已有头像）{1} 条，失败 {2} 条" -f $ok, $skip, $fail.Count)
if ($fail.Count) { Write-Host ("失败名单：" + ($fail -join '、')) }