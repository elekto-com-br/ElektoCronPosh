<#
.SYNOPSIS
Creates, in a directory, a schedule to start from: four demo jobs and their scripts.

.DESCRIPTION
Writes schedule.xml and a folder with the scripts of its jobs. They only take a few seconds and write
something to the log, so they are safe to run anywhere, and need no other module. Once you have seen them
work, replace them with yours.

The directory is created if it does not exist. If one of the files is already there, or cannot be written,
nothing is left there.

Nothing runs by itself yet: something has to call Invoke-CronScheduler, such as the task that
Register-CronSchedulerTask creates on Windows, or cron. To watch the jobs on the console, use
Invoke-CronScheduler with Continuous and Verbose.

Returns the schedule file.

.PARAMETER Path
The directory.

.EXAMPLE
New-CronSchedule D:\Jobs

.EXAMPLE
Invoke-CronScheduler (New-CronSchedule ~/jobs) -Continuous -Verbose

Creates the schedule and runs it on the console, until Ctrl+C.
#>
function New-CronSchedule {
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([IO.FileInfo])]
    param(
        [Parameter(Mandatory, Position = 0)]
        [string]$Path
    )

    $directory = Get-CronFullPath $Path
    $source = [IO.Path]::Combine($script:ModuleRoot, 'Examples', 'quick-start')
    $names = foreach ($file in [IO.Directory]::GetFiles($source, '*', [IO.SearchOption]::AllDirectories)) { [IO.Path]::GetRelativePath($source, $file) }

    $there = @($names | Where-Object { [IO.Path]::Exists([IO.Path]::Combine($directory, $_)) })
    if ($there) { throw "Nothing was written, because '$directory' already has $($there -join ', '). Choose another directory." }
    if (-not $PSCmdlet.ShouldProcess($directory, 'Create a schedule with demo jobs')) { return }

    $written = [Collections.Generic.List[string]]::new()
    try {
        foreach ($name in $names) {
            $target = [IO.Path]::Combine($directory, $name)
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
            # The content alone: a copy would bring along the attributes of the installed file
            $content = [IO.File]::ReadAllBytes([IO.Path]::Combine($source, $name))
            $written.Add($target)
            [IO.File]::WriteAllBytes($target, $content)
        }
    }
    catch {
        # None of them was there before
        foreach ($target in $written) { try { [IO.File]::Delete($target) } catch { Write-Verbose "'$target' was left behind." } }
        throw "The schedule could not be created in '$directory': $(Get-CronErrorMessage $_)"
    }
    Get-Item -LiteralPath ([IO.Path]::Combine($directory, 'schedule.xml'))
}
