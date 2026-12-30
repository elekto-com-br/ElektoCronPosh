<#
.SYNOPSIS
Validates a schedule file, and the files it includes.

.DESCRIPTION
Returns $true if everything in the schedule can be used and $false if something cannot; each problem is
written as a warning, with the line and the job. All the problems are reported at once.

Besides the validation the scheduler does at every call (schema, cron expressions and references), it
reads the holiday files. What depends on the machine, or looks like a mistake without being one, also
comes out as a warning, but does not make the result $false:

- executables and working directories that do not exist on this machine;
- modules the schedule needs that are not installed (ElektoCalendarPosh for calendars, ElektoMailPosh for
  the Mail of OnFailure);
- calendars that stop covering the dates within CalendarWarningDays days;
- cron expressions that never match, such as the 31st of February, and a schedule without jobs;
- jobs whose maxDelay is too short for the waitAfterBoot of the schedule: a run due while the machine starts can be
  missed;
- cron expressions with both the day of month and the day of week: as in cron, a day that matches one of them
  is enough, and not everybody expects that;
- cron expressions with a step that does not come out even, such as every 7 hours: as in cron, the field starts
  over at midnight, 3 hours after the last run of the day. For a true interval, use every.

It is therefore fit for a build pipeline, on a machine without the programs of the jobs. Run it on the
target machine too, after generating the schedule of the environment.

A problem in an included file stops only the jobs of that file, but here it makes the result $false.

.PARAMETER Path
The schedule file.

.PARAMETER CalendarWarningDays
How many days ahead to warn that a calendar is running out. 90, unless told otherwise.

.PARAMETER Included
The file is meant to be included by another, and is validated alone. Executables and calendars that it
does not declare, and what its jobs leave to the Defaults of the main file, come out as warnings; elements
that only the main file can have are problems.

.EXAMPLE
Test-CronSchedule -Path D:\Jobs\schedule.xml

.EXAMPLE
Test-CronSchedule -Path .\jobs.d\backup.xml -Included

.EXAMPLE
if (-not (Test-CronSchedule -Path ./schedule.xml)) { exit 1 }

A step of a build pipeline.
#>
function Test-CronSchedule {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('FullName')]
        [string]$Path,

        [int]$CalendarWarningDays = 90,

        [switch]$Included
    )

    process {
        try {
            $schedule = Import-CronSchedule -Path (Get-CronFullPath $Path) -Included:$Included
        }
        catch {
            $problems = $_.Exception.Data['Problems']
            if (-not $problems) { $problems = @(Get-CronErrorMessage $_) }
            foreach ($problem in $problems) { Write-Warning $problem }
            return $false
        }

        $valid = $true
        foreach ($include in $schedule.Includes) {
            foreach ($problem in $include.Problems) {
                Write-Warning "$($include.Path): $problem"
                $valid = $false
            }
        }

        # One warning for each cause, with the jobs it affects
        $describe = { param($ids) if ($ids.Count -gt 1 -and $ids.Count -eq $schedule.Jobs.Count) { 'all the jobs' } else { $ids -join ', ' } }

        if ($Included) {
            foreach ($group in $schedule.Unresolved | Group-Object { $_.Problem }) {
                Write-Warning "$($group.Name) Used by: $(& $describe @($group.Group | ForEach-Object { $_.Job }))."
            }
            $left = [ordered]@{}
            foreach ($name in $schedule.Jobs.Inherited | Sort-Object -Unique) {
                $who = & $describe @($schedule.Jobs | Where-Object { $_.Inherited -contains $name } | ForEach-Object { $_.Id })
                $left[$who] = @($left[$who]) + $name | Where-Object { $_ }
            }
            foreach ($who in $left.psbase.Keys) { Write-Warning "Left to the Defaults of the main file by ${who}: $($left[$who] -join ', ')." }
        }

        if (-not $schedule.Jobs -and $valid) { Write-Warning 'The schedule has no jobs.' }

        $missing = [ordered]@{}
        foreach ($executable in @($schedule.Executables.psbase.Values) + @($schedule.Jobs | ForEach-Object { $_.Executable })) {
            if (-not $executable) { continue }
            try { [void](Resolve-CronExecutable -Executable $executable) } catch { $missing[(Get-CronErrorMessage $_)] = $true }
        }
        foreach ($message in $missing.Keys) { Write-Warning $message }

        foreach ($group in $schedule.Jobs | Where-Object { -not [IO.Directory]::Exists($_.WorkingDirectory) } | Group-Object WorkingDirectory) {
            Write-Warning "The working directory '$($group.Name)' does not exist. Used by: $(& $describe @($group.Group.Id))."
        }
        $hurried = @($schedule.Jobs | Where-Object { $_.MaxDelay -lt $script:CronUsualInterval } | ForEach-Object { $_.Id })
        if ($hurried) {
            Write-Warning ("A maxDelay under $([int]$script:CronUsualInterval.TotalMinutes) minutes needs a scheduler called more often than that (every " +
                "$([int]$script:CronUsualInterval.TotalMinutes) minutes is the usual); otherwise, runs are missed every day. Jobs: $(& $describe $hurried).")
        }
        if ($schedule.WaitAfterBoot -gt [timespan]::Zero) {
            # A job that repeats within its own maxDelay always has a run to start
            $late = $schedule.WaitAfterBoot + $script:CronUsualInterval
            $lost = @($schedule.Jobs | Where-Object { $_.MaxDelay -lt $late -and (Get-CronLongestGap $_) -gt $_.MaxDelay } | ForEach-Object { $_.Id })
            if ($lost) {
                Write-Warning ("With a waitAfterBoot of $($schedule.WaitAfterBoot), and a call every $([int]$script:CronUsualInterval.TotalMinutes) minutes, a run due " +
                    "while the machine starts can be up to $late late. That is more than the maxDelay of these jobs, and the run is missed: $(& $describe $lost).")
            }
        }
        foreach ($job in $schedule.Jobs | Where-Object CronExpression) {
            foreach ($uneven in Get-CronUnevenStep $job.Cron) { Write-Warning "Job '$($job.Id)': $uneven" }
            if (-not (Test-CronEver $job.CronExpression)) {
                Write-Warning "Job '$($job.Id)': it never runs, because no month in '$($job.Cron)' has those days."
            }
            if ($job.CronExpression.EitherDay) {
                Write-Warning ("Job '$($job.Id)': '$($job.Cron)' gives both the day of month and the day of week. As in cron, it runs on the days " +
                    "that match either of them, and not only on those that match both. The first Monday of the month is MON#1, as in '0 9 * * MON#1'.")
            }
        }

        if ($schedule.OnFailure.Mail) {
            try { Import-CronCompanion -Name ElektoMailPosh -MinimumVersion $script:CronMailVersion -Purpose 'The Mail of OnFailure needs' }
            catch { Write-Warning (Get-CronErrorMessage $_) }
        }

        if ($schedule.Calendars.psbase.Count -gt 0) {
            try {
                Import-CronCompanion -Name ElektoCalendarPosh -MinimumVersion $script:CronCalendarVersion -Purpose 'The calendars of a schedule need'
            }
            catch {
                Write-Warning "$(Get-CronErrorMessage $_) The calendars were not checked, and without it the jobs that depend on them do not run."
                return $valid
            }
        }
        $horizon = (Get-Date).Date.AddDays($CalendarWarningDays)
        foreach ($calendar in $schedule.Calendars.psbase.Values) {
            try {
                $workdays = Get-CronWorkdayCalendar $calendar
            }
            catch {
                Write-Warning (Get-CronErrorMessage $_)
                $valid = $false
                continue
            }
            if ($null -ne $workdays.MaxDate -and $horizon -gt $workdays.MaxDate) {
                $users = @($schedule.Jobs | Where-Object { $_.CalendarNames -contains $calendar.Name } | ForEach-Object { $_.Id })
                $usedBy = if ($users) { " Used by: $($users -join ', ')." } else { ' No job uses it.' }
                Write-Warning ("Calendar '$($calendar.Name)' only goes up to $(Format-CronTime $workdays.MaxDate 'yyyy-MM-dd'); " +
                    "after that, the jobs that depend on it stop running. Add the next holidays to '$($calendar.HolidaysPath)'.$usedBy")
            }
        }

        $valid
    }
}
