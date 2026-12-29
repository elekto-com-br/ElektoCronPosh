# Business-day calendars, worked out by the ElektoCalendarPosh module.
#
# The module is loaded, and the holiday files are read, when a job that depends on a calendar comes due,
# and not before: a schedule without calendars does not need the module, and a problem with a calendar
# only stops the jobs that depend on it.

$script:CronCalendarVersion = [version]'0.1.1'

# How far from the day of the cron expression, or of the interval, the next, or the previous, business day is looked for
$script:CronMoveLimit = 31

function Get-CronWorkdayCalendar {
    # The calendars of ElektoCalendarPosh that stand for those of the schedule
    param([Parameter(Mandatory)][object[]]$Calendars)

    foreach ($calendar in $Calendars) {
        if (-not $calendar.Workdays -and -not $calendar.Problem) {
            try {
                Import-CronCompanion -Name ElektoCalendarPosh -MinimumVersion $script:CronCalendarVersion -Purpose 'The calendars of a schedule need'
                $parameters = @{ Name = $calendar.Name }
                if ($calendar.HolidaysPath) { $parameters.Path = $calendar.HolidaysPath }
                if ($null -ne $calendar.Weekend) { $parameters.Weekend = $calendar.Weekend }
                $calendar.Workdays = New-WorkdayCalendar @parameters -ErrorAction Stop
            }
            catch {
                $calendar.Problem = "Calendar '$($calendar.Name)': $(Get-CronErrorMessage $_)"
            }
        }
        if ($calendar.Problem) { throw $calendar.Problem }
        $calendar.Workdays
    }
}

function Test-CronCalendarDay {
    # The day is a business day in every given calendar
    param([Parameter(Mandatory)][object[]]$Calendars, [Parameter(Mandatory)][datetime]$Date)

    Test-Workday -Date $Date -Calendar @(Get-CronWorkdayCalendar $Calendars) -ErrorAction Stop
}

function Test-CronJobCondition {
    <#
    .SYNOPSIS
    Evaluates the calendar condition of the job for the given day.

    .DESCRIPTION
    Without a calendar, the condition is always true. Throws if a calendar cannot be read or does not
    cover the dates that have to be looked up.
    #>
    param([Parameter(Mandatory)]$Job, [Parameter(Mandatory)][datetime]$Date)

    if (-not $Job.Calendars) { return $true }

    $day = $Date.Date
    $matched = switch ($Job.When) {
        'BusinessDay' { Test-CronCalendarDay -Calendars $Job.Calendars -Date $day }
        'NonBusinessDay' { -not (Test-CronCalendarDay -Calendars $Job.Calendars -Date $day) }
        'DayBeforeBusinessDay' { Test-CronCalendarDay -Calendars $Job.Calendars -Date $day.AddDays(1) }
        'DayAfterBusinessDay' { Test-CronCalendarDay -Calendars $Job.Calendars -Date $day.AddDays(-1) }
    }
    if (-not $matched -or -not $Job.BusinessDayOfMonth) { return $matched }

    $day -eq (Get-NthWorkdayInMonth $Job.BusinessDayOfMonth -Date $day -Calendar @(Get-CronWorkdayCalendar $Job.Calendars) -ErrorAction Stop)
}

function Test-CronMovedDay {
    <#
    .SYNOPSIS
    Whether a day of the cron expression, or of the interval, lands on the given one, with NextOrSameBusinessDay or
    PreviousOrSameBusinessDay. Answers as Test-CronJobDay does.
    #>
    param([Parameter(Mandatory)]$Job, [Parameter(Mandatory)][datetime]$Date)

    # Only the nearest of those days can: one further away would have to go past it
    $step = $Job.When -eq 'NextOrSameBusinessDay' ? -1 : 1
    $origin = $Date
    for ($i = 0; -not (Test-CronJobDate -Job $Job -Date $origin); $i++) {
        if ($i -eq $script:CronMoveLimit) { return }
        $origin = $origin.AddDays($step)
    }

    # A business day on the way stops it. One is enough to tell, even if the calendar does not cover the others
    $problem = $null
    for ($day = $Date; $day -ne $origin; ) {
        $day = $day.AddDays($step)
        try { if (Test-CronCalendarDay -Calendars $Job.Calendars -Date $day) { return } }
        catch { $problem ??= $_ }
    }
    if (Test-CronCalendarDay -Calendars $Job.Calendars -Date $Date) {
        if ($problem) { throw $problem }
        return $true
    }
    if ($Date -eq $origin) { $false }
}

function Test-CronJobDay {
    <#
    .SYNOPSIS
    Whether the job runs on the given day, whatever the time.

    .DESCRIPTION
    The cron expression, or the interval, gives a day; the calendar accepts it, refuses it or moves the run to a business day;
    and addDays or addBusinessDays count from there. This goes the other way, from the day of the run to that
    of the expression.

    Returns nothing if the expression has nothing for the day, and $false if it has, but the calendar refused
    it or moved it. Throws if a calendar cannot be read or does not cover the dates that have to be looked up.
    #>
    param([Parameter(Mandatory)]$Job, [Parameter(Mandatory)][datetime]$Date)

    $day = $Date.Date
    if ($Job.AddDays) { $day = $day.AddDays(-$Job.AddDays) }
    elseif ($Job.AddBusinessDays) {
        # It counts from a business day, so it always ends in one
        if (-not (Test-CronCalendarDay -Calendars $Job.Calendars -Date $day)) { return }
        $day = Add-Workday (-$Job.AddBusinessDays) -Date $day -Calendar @(Get-CronWorkdayCalendar $Job.Calendars) -ErrorAction Stop
    }

    if ($Job.When -in 'NextOrSameBusinessDay', 'PreviousOrSameBusinessDay') { return Test-CronMovedDay -Job $Job -Date $day }
    if (-not (Test-CronJobDate -Job $Job -Date $day)) { return }
    Test-CronJobCondition -Job $Job -Date $day
}
