<#
.SYNOPSIS
Lists when the jobs will run in a period, with the calendars already applied.

.DESCRIPTION
This is the way to check a schedule before putting it in production: the cron expression and the
calendar condition of each job are evaluated for every day of the period, without starting anything.

A job whose calendar does not cover the period raises a warning, and the dates it does not cover are
left out. So are the jobs of an included file that is missing or invalid.

The times are those of the schedule. The job starts at the first call of the scheduler after them.

.PARAMETER Path
The schedule file.

.PARAMETER Id
Filters by the id of the job; wildcards are accepted.

.PARAMETER Start
Start of the period. Now, when omitted.

.PARAMETER End
End of the period, inclusive. When omitted, Start plus Days days.

.PARAMETER Days
Length of the period, in days, when End is omitted. Seven, unless told otherwise.

.PARAMETER IncludeDisabled
Includes the jobs that are off, in the schedule file or with Disable-CronJob.

.EXAMPLE
Get-CronOccurrence -Path D:\Jobs\schedule.xml -Days 3

.EXAMPLE
Get-CronOccurrence -Path .\schedule.xml -Id next-morning -Start 2026-12-21 -End 2026-12-29

On which days the job runs around Christmas.
#>
function Get-CronOccurrence {
    [CmdletBinding()]
    [OutputType('ElektoCron.Occurrence')]
    param(
        [Parameter(Mandatory, Position = 0)]
        [string]$Path,

        [Parameter(Position = 1)]
        [SupportsWildcards()]
        [string[]]$Id = '*',

        [datetime]$Start = (Get-Date),

        [datetime]$End,

        [ValidateRange(1, 3660)]
        [int]$Days = 7,

        [switch]$IncludeDisabled
    )

    $schedule = Import-CronSchedule -Path (Get-CronFullPath $Path)
    Write-CronIncludeWarning $schedule
    try { Merge-CronDisabled $schedule }
    catch { Write-Warning "The jobs turned off with Disable-CronJob, if any, are in the list as if they were on: $(Get-CronErrorMessage $_)" }
    $from = Get-CronMinute $Start
    if (-not $PSBoundParameters.ContainsKey('End')) { $End = $from.AddDays($Days) }

    $jobs = @($schedule.Jobs | Where-Object {
            $job = $_
            ($IncludeDisabled -or $job.Enabled) -and ($Id | Where-Object { $job.Id -like $_ })
        })

    $warned = @{}
    $occurrences = [System.Collections.Generic.List[object]]::new()
    for ($day = $from.Date; $day -le $End.Date; $day = $day.AddDays(1)) {
        foreach ($job in $jobs) {
            try {
                if (-not (Test-CronJobDay -Job $job -Date $day)) { continue }
            }
            catch {
                if (-not $warned[$job.Id]) {
                    Write-Warning "Job '$($job.Id)': $($_.Exception.Message)"
                    $warned[$job.Id] = $true
                }
                continue
            }

            foreach ($hour in $job.CronExpression.HourList) {
                foreach ($minute in $job.CronExpression.MinuteList) {
                    $time = $day.AddHours($hour).AddMinutes($minute)
                    if ($time -lt $from -or $time -gt $End) { continue }
                    $occurrences.Add([pscustomobject]@{
                            PSTypeName = 'ElektoCron.Occurrence'
                            Time       = $time
                            DayOfWeek  = $time.DayOfWeek
                            Id         = $job.Id
                            Condition  = $job.Condition
                            Command    = $job.Command
                        })
                }
            }
        }
    }

    $occurrences | Sort-Object Time, Id
}
