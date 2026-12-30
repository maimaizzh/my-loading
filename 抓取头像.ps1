# 抓取头像.ps1 —— 自动给 index.html 里 LOYAL 名单中的条目补 Steam 头像地址（和开发团队一样）
# 用法（在 PowerShell 里运行）：
#   .\抓取头像.ps1              # 只补 avatar 为空的条目，已填的跳过
#   .\抓取头像.ps1 -Refresh     # 所有条目重新抓一遍（可把旧的错误域名/本地路径换成 avatars.steamstatic.com 地址）
# 做法：按 steamid64（或 Steam 主页链接里的数字）查询 Steam 头像，把地址统一成 avatars.steamstatic.com 后写回 avatar 字段。
#       头像仍由玩家浏览器直接从 Steam 加载，不往 img 目录下载任何文件。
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
function Get-SteamAvatarUrl([string]$sid) {
  if ($cache.ContainsKey($sid)) { return $cache[$sid] }
  $url = "https://steamcommunity.com/profiles/$sid/?xml=1"
  $res = $null
  for ($try = 1; $try -le 2 -and -not $res; $try++) {
    try {
      $r = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 15 -Headers @{ 'User-Agent' = 'Mozilla/5.0' }
      if ($r.Content -match '<avatarFull>\s*(?:<!\[CDATA\[)?(.*?)(?:\]\]>)?\s*</avatarFull>') {
        # 统一成 avatars.steamstatic.com（和开发团队麦麦头像同一个域名），避免国内节点域名在别人机器上打不开
        $res = ($Matches[1].Trim() -replace '^https?://[^/]+/', 'https://avatars.steamstatic.com/')
      }
    } catch { Start-Sleep -Milliseconds 500 }
  }
  $cache[$sid] = $res
  return $res
}

$objs = [regex]::Matches($block, '\{[^{}]*\}')
$edits = @()   # 每项：@{ Start; Len; New }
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

  $av = Get-SteamAvatarUrl $sid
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
Write-Host ("完成：处理 {0} 条，跳过（已有头像）{1} 条，失败 {2} 条" -f $ok, $skip, $fail.Count)
if ($fail.Count) { Write-Host ("失败名单：" + ($fail -join '、')) }