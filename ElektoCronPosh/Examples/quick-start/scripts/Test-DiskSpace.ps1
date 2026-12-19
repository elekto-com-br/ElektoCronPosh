<#
.SYNOPSIS
Demo job: pretends to check the free space of the disks.
#>

# Without this, what is not ASCII can reach the log garbled on Windows
[Console]::OutputEncoding = [Text.UTF8Encoding]::new()

Write-Output 'Checking the disks...'
Start-Sleep -Seconds 1
Write-Output 'Plenty of space (not really: nothing was checked).'
