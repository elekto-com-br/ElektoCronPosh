<#
.SYNOPSIS
Demo job: pretends to back up a database.
#>
param([string]$Name = 'database')

# Without this, what is not ASCII can reach the log garbled on Windows
[Console]::OutputEncoding = [Text.UTF8Encoding]::new()

Write-Output "Backing up '$Name'."
foreach ($percent in 25, 50, 75, 100) {
    Start-Sleep -Seconds 1
    Write-Output "$percent%"
}
Write-Output 'Done (not really: nothing was backed up).'
