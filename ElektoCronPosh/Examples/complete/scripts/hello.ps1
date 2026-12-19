<#
.SYNOPSIS
Demo job: writes the message and what the scheduler passed in the environment.
#>
param(
    [string]$Message = 'Hello from the scheduler!',
    [int]$ExitCode = 0
)

# Without this, what is not ASCII can reach the log garbled on Windows (see Encoding in the README)
[Console]::OutputEncoding = [Text.UTF8Encoding]::new()

Write-Output $Message
Write-Output "Job $env:ELEKTOCRON_JOB_ID, scheduled for $env:ELEKTOCRON_SCHEDULED_TIME, attempt $env:ELEKTOCRON_ATTEMPT."
exit $ExitCode
