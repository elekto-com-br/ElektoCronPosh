<#
.SYNOPSIS
Demo of OnFailure: writes to a file what the scheduler says about the failure.

.DESCRIPTION
Replace it with whatever reaches you: a chat webhook, a ticket, an event in a monitoring tool.
#>
$line = '{0:yyyy-MM-dd HH:mm:ss} [{1}] {2} {3}' -f (Get-Date), $env:ELEKTOCRON_REASON, $env:ELEKTOCRON_JOB_ID, $env:ELEKTOCRON_MESSAGE
Add-Content -Path (Join-Path $PSScriptRoot '..' 'logs' 'failures.txt') -Value $line
