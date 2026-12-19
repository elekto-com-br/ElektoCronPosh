<#
.SYNOPSIS
Demo job: pretends to download a file that is not there yet at the first attempt.
#>

# Without this, what is not ASCII can reach the log garbled on Windows
[Console]::OutputEncoding = [Text.UTF8Encoding]::new()

# The scheduler tells the job for what time it was due, and which attempt this is
Write-Output "Downloading the file of $env:ELEKTOCRON_SCHEDULED_TIME..."
Start-Sleep -Seconds 2

if ($env:ELEKTOCRON_ATTEMPT -eq 1) {
    Write-Output 'It is not there yet.'
    exit 1    # any code other than 0 is a failure
}
Write-Output 'Done (not really: nothing was downloaded).'
