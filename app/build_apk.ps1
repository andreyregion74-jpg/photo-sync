# Builds the release APK into dist\photo-sync.apk.
# Signed with the debug key: fine for installing on your own phone, not for Google Play.
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot
& C:\flutter\bin\flutter.bat build apk --release
New-Item -ItemType Directory -Force dist | Out-Null
Copy-Item build\app\outputs\flutter-apk\app-release.apk dist\photo-sync.apk -Force
Write-Output "Built: $(Resolve-Path dist\photo-sync.apk)"
