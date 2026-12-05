# Smoke test: acts as a phone against a running photosync.exe.
# Usage: powershell -File scripts\smoke.ps1 [-PairPort 47834]
param([int]$PairPort = 47834)
$ErrorActionPreference = 'Stop'
$tmp = Join-Path $env:TEMP ("ps-smoke-" + [guid]::NewGuid())
New-Item -ItemType Directory $tmp | Out-Null
function Post-Json($url, $obj, $token) {
    $f = Join-Path $tmp 'body.json'
    [IO.File]::WriteAllText($f, ($obj | ConvertTo-Json -Compress), (New-Object Text.UTF8Encoding $false))
    $h = @('-H', 'Content-Type: application/json')
    if ($token) { $h += @('-H', "Authorization: Bearer $token") }
    $out = & curl.exe -sk -X POST @h --data-binary "@$f" $url
    return $out | ConvertFrom-Json
}
function Put-Chunk($url, $file, $offset, $token) {
    $out = & curl.exe -sk -X PUT -H "Authorization: Bearer $token" -H "Upload-Offset: $offset" -H 'Content-Type: application/octet-stream' --data-binary "@$file" $url
    return $out | ConvertFrom-Json
}

$p = Invoke-RestMethod "http://127.0.0.1:$PairPort/payload.json"
$base = "https://127.0.0.1:$($p.p)"
Write-Output "PC: $($p.pc)  addrs: $($p.a -join ', ')  code: $($p.c)"
$pair = Post-Json "$base/v1/pair" @{ code = $p.c; phone = 'Smoke test' }
if (-not $pair.token) { throw "pairing failed" }
Write-Output "paired, token received"

$bytes = New-Object byte[] 200000
(New-Object Random 42).NextBytes($bytes)
$full = Join-Path $tmp 'IMG_SMOKE.jpg'
[IO.File]::WriteAllBytes($full, $bytes)
[IO.File]::WriteAllBytes((Join-Path $tmp 'c1'), $bytes[0..99999])
[IO.File]::WriteAllBytes((Join-Path $tmp 'c2'), $bytes[100000..199999])
$sha = (Get-FileHash $full -Algorithm SHA256).Hash.ToLower()
$taken = [DateTimeOffset]::new(2022, 6, 1, 12, 0, 0, [TimeSpan]::Zero).ToUnixTimeMilliseconds()
$meta = @{ key = "IMG_SMOKE.jpg|200000|$taken"; name = 'IMG_SMOKE.jpg'; sha256 = $sha; size = 200000; taken = $taken }

$chk = Post-Json "$base/v1/check" @{ keys = @($meta.key) } $pair.token
Write-Output "check before: missing=$($chk.missing -join ',')"
$b = Post-Json "$base/v1/uploads" $meta $pair.token
Write-Output "begin: id=$($b.id.Substring(0,8))… offset=$($b.offset)"
$r1 = Put-Chunk "$base/v1/uploads/$($b.id)" (Join-Path $tmp 'c1') 0 $pair.token
Write-Output "chunk1: offset=$($r1.offset)"
$r2 = Put-Chunk "$base/v1/uploads/$($b.id)" (Join-Path $tmp 'c2') 100000 $pair.token
Write-Output "chunk2: done=$($r2.done) path=$($r2.path)"
$again = Post-Json "$base/v1/uploads" $meta $pair.token
Write-Output "second begin: exists=$($again.exists)"
$chk2 = Post-Json "$base/v1/check" @{ keys = @($meta.key) } $pair.token
Write-Output "check after: missing=$($chk2.missing -join ',')"
$noauth = & curl.exe -sk -o NUL -w '%{http_code}' "$base/v1/info"
Write-Output "info without token: $noauth"
Remove-Item -Recurse -Force $tmp
