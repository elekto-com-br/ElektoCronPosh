<#
.SYNOPSIS
Demo job: pretends to delete old files.
#>
param([int]$Days = 30)

# Without this, what is not ASCII can reach the log garbled on Windows
[Console]::OutputEncoding = [Text.UTF8Encoding]::new()

Write-Output "Looking for files older than $Days days..."
Start-Sleep -Seconds 2
Write-Output 'Done (not really: nothing was deleted).'
