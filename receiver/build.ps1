# Builds dist\photosync.exe (no console window, no cgo).
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot
$env:CGO_ENABLED = '0'
go build -trimpath -ldflags "-H windowsgui -s -w" -o dist\photosync.exe .\cmd\photosync
Write-Output "Built: $(Resolve-Path dist\photosync.exe)"
