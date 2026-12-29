# Five-field cron expressions: minute, hour, day of month, month and day of week.
#
# Each field takes '*', a value ('5'), a list ('1,3,5'), a range ('1-5'), a step ('*/10', '0-30/5',
# '5/15') and, for the month and the day of week, the English names ('JAN', 'MON'). The step can also
# be written '/10', a shorthand for '*/10'. A step that goes past the end of its range is refused: '*/90' would
# be the same as '0', once an hour, which is not what it seems to say.
#
# Day of month and day of week follow cron: when both are restricted, matching one of them is enough, so
# '0 2 1,15 * MON' runs on the 1st, on the 15th and on every Monday. A field that starts with '*', even '*/2',
# is not restricted: then the day has to match both.
#
# Beyond cron, the day of week takes 'WED#2', the second Wednesday of the month, and 'FRIL', the last Friday, as
# Quartz and others do. Only with names: in those, the numbers of the days are not the ones of cron.

$script:CronMonthNames = @{
    JAN = 1; FEB = 2; MAR = 3; APR = 4; MAY = 5; JUN = 6
    JUL = 7; AUG = 8; SEP = 9; OCT = 10; NOV = 11; DEC = 12
}

$script:CronDayNames = @{ SUN = 0; MON = 1; TUE = 2; WED = 3; THU = 4; FRI = 5; SAT = 6 }

$script:CronFieldSpecs = @(
    @{ Label = 'minute'; Min = 0; Max = 59; Names = @{}; Unit = 'minutes'; UnitMinutes = 1 }
    @{ Label = 'hour'; Min = 0; Max = 23; Names = @{}; Unit = 'hours'; UnitMinutes = 60 }
    @{ Label = 'day of month'; Min = 1; Max = 31; Names = @{}; Unit = 'days'; UnitMinutes = 1440 }
    @{ Label = 'month'; Min = 1; Max = 12; Names = $script:CronMonthNames }
    # Sunday is 0 or 7; ranges can wrap around the week ('5-1' is Friday to Monday)
    @{ Label = 'day of week'; Min = 0; Max = 7; Names = $script:CronDayNames; Circular = $true; Unit = 'days'; UnitMinutes = 1440 }
)

$script:CronMacros = @{
    '@yearly'   = '0 0 1 1 *'
    '@annually' = '0 0 1 1 *'
    '@monthly'  = '0 0 1 * *'
    '@weekly'   = '0 0 * * 0'
    '@daily'    = '0 0 * * *'
    '@midnight' = '0 0 * * *'
    '@hourly'   = '0 * * * *'
}

function ConvertFrom-CronValue {
    param([string]$Token, [hashtable]$Spec, [string]$Field)

    if ($Token -match '^\d{1,4}$') {
        $value = [int]$Token
    }
    elseif ($Spec.Names.ContainsKey($Token)) {
        $value = $Spec.Names[$Token]
    }
    else {
        throw "$($Spec.Label) field '$Field': value '$Token' not recognized."
    }

    if ($value -lt $Spec.Min -or $value -gt $Spec.Max) {
        throw "$($Spec.Label) field '$Field': $value is out of the range $($Spec.Min)-$($Spec.Max)."
    }
    $value
}

function Get-CronEveryHint {
    # How to say a step as an interval
    param([Parameter(Mandatory)][hashtable]$Spec, [Parameter(Mandatory)][int]$Step)

    $every = [timespan]::FromMinutes([long]$Step * $Spec.UnitMinutes)
    if ($every -le $script:CronMaxInterval) { "For a run every $Step $($Spec.Unit), use every=`"$every`" and startingAt instead of cron." }
}

function Get-CronUnevenStep {
    # The steps that do not come out even, such as '*/7' in the hours: the field starts over before the interval is
    # up. It is what cron does, but not what it looks like. Returns what to say about each one. Only if the fields
    # after it are all '*': '*/7 9-17 * * *' means the working hours, and no interval would do
    param([Parameter(Mandatory)][string]$Expression)

    $fields = @($Expression -split '\s+')
    if ($fields.Count -ne 5) { return }
    foreach ($i in 0, 1, 2) {
        if ($fields[$i] -notmatch '^\*?/(\d+)$' -or $fields[($i + 1)..4] -ne '*') { continue }
        $step = [int]$Matches[1]
        $spec = $script:CronFieldSpecs[$i]
        # The months do not have the same number of days, so no step of theirs comes out even
        if ($step -eq 1 -or ($i -lt 2 -and ($spec.Max + 1) % $step -eq 0)) { continue }
        $again = ('at minute 0 of every hour', 'at midnight', 'on the 1st of every month')[$i]
        "$($spec.Label) field '$($fields[$i])': it starts over $again, even if $step $($spec.Unit) have not passed. $(Get-CronEveryHint -Spec $spec -Step $step)"
    }
}

function ConvertFrom-CronField {
    # NthDays receives what the day of week has of WED#2 and FRIL: for each day of the week, six places, the last
    # one of the month and then the first to the fifth
    param([string]$Text, [hashtable]$Spec, [bool[]]$NthDays)

    # For the day of week, '*' and open steps only go up to Saturday; 7 is a synonym of Sunday
    $last = if ($Spec.Circular) { 6 } else { $Spec.Max }
    $set = [bool[]]::new($last + 1)

    foreach ($item in $Text.Split(',')) {
        if (-not $item) {
            throw "$($Spec.Label) field '$Text': the list has an empty item."
        }

        if ($Spec.Circular -and $item -match '^(?<day>[^#]*)#(?<nth>.*)$|^(?<day>[A-Za-z]{3}|\d+)L$') {
            $name, $nth = $Matches['day'], $Matches['nth']
            if ($name -match '^\d+$') {
                throw "$($Spec.Label) field '$Text': '$item' needs the name of the day, such as WED#2 or FRIL, because the numbers mean other days in other schedulers."
            }
            $weekday = ConvertFrom-CronValue -Token $name -Spec $Spec -Field $Text
            if ($null -ne $nth -and $nth -notmatch '^[1-5]$') {
                throw "$($Spec.Label) field '$Text': '$item' is not a day of the month. WED#2 is the second Wednesday (from 1 to 5), and FRIL is the last Friday."
            }
            $NthDays[6 * $weekday + [int]$nth] = $true
            continue
        }

        $range = $item
        $step = 1
        $hasStep = $false
        $slash = $item.IndexOf('/')
        if ($slash -ge 0) {
            $hasStep = $true
            $range = $item.Substring(0, $slash)
            $stepText = $item.Substring($slash + 1)
            if ($stepText -notmatch '^\d{1,4}$' -or [int]$stepText -lt 1) {
                throw "$($Spec.Label) field '$Text': invalid step '$stepText'."
            }
            $step = [int]$stepText
            if ($range -eq '') { $range = '*' }
        }

        if ($range -eq '*') {
            $from = $Spec.Min
            $to = $last
        }
        elseif ($range -match '^([^-]+)-([^-]+)$') {
            $from = ConvertFrom-CronValue -Token $Matches[1] -Spec $Spec -Field $Text
            $to = ConvertFrom-CronValue -Token $Matches[2] -Spec $Spec -Field $Text
        }
        else {
            $from = ConvertFrom-CronValue -Token $range -Spec $Spec -Field $Text
            $to = if ($hasStep) { $last } else { $from }
        }

        if ($from -gt $to) {
            if (-not $Spec.Circular) {
                throw "$($Spec.Label) field '$Text': the range '$range' is reversed."
            }
            $to += 7
        }
        if ($hasStep -and $step -gt $to - $from) {
            $only = if ($Spec.Circular) { $from % 7 } else { $from }
            # '*/60' says the same as '0', and so does '*/24' in the hours; the others say something else
            $hint = if ($range -eq '*' -and $step -eq $to - $from + 1) { "Write $only, which is the same." }
            elseif ($Spec.UnitMinutes) { Get-CronEveryHint -Spec $Spec -Step $step }
            throw "$($Spec.Label) field '$Text': the step $step does not fit between $from and $to, so only $only would ever match. $hint".TrimEnd()
        }

        for ($value = $from; $value -le $to; $value += $step) {
            $index = if ($Spec.Circular) { $value % 7 } else { $value }
            $set[$index] = $true
        }
    }

    , $set
}

function ConvertFrom-CronExpression {
    <#
    .SYNOPSIS
    Parses a cron expression, returning the values accepted by each field.
    #>
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Expression)

    $text = $Expression.Trim()
    if ($text.StartsWith('@')) {
        $expanded = $script:CronMacros[$text.ToLowerInvariant()]
        if (-not $expanded) {
            throw "Cron expression '$Expression': unknown macro. Use @yearly, @monthly, @weekly, @daily or @hourly."
        }
        $text = $expanded
    }

    $fields = @($text -split '\s+' | Where-Object { $_ })
    if ($fields.Count -ne 5) {
        throw ("Cron expression '$Expression': expected 5 fields (minute hour day month day-of-week), such as '0 22 * * 1-5', " +
            "and found $($fields.Count).$(if ($fields.Count -eq 6) { ' There is no field for seconds.' })")
    }

    $sets = [System.Collections.Generic.List[bool[]]]::new()
    $nthDays = [bool[]]::new(42)
    $problems = for ($i = 0; $i -lt 5; $i++) {
        try {
            $sets.Add((ConvertFrom-CronField -Text $fields[$i] -Spec $script:CronFieldSpecs[$i] -NthDays $nthDays))
        }
        catch {
            $_.Exception.Message
        }
    }
    if ($problems) { throw "Cron expression '$Expression': $($problems -join ' ')" }

    # '/2' is '*/2'
    $open = @(foreach ($i in 2, 4) { $fields[$i][0] -in [char]'*', [char]'/' })

    [pscustomobject]@{
        PSTypeName  = 'ElektoCron.Expression'
        Expression  = $Expression.Trim()
        Minutes     = $sets[0]
        Hours       = $sets[1]
        DaysOfMonth = $sets[2]
        Months      = $sets[3]
        DaysOfWeek  = $sets[4]
        NthDays     = if ($nthDays -contains $true) { $nthDays } else { $null }
        EitherDay   = $open -notcontains $true
        MinuteList  = [int[]]@(for ($m = 0; $m -lt 60; $m++) { if ($sets[0][$m]) { $m } })
        HourList    = [int[]]@(for ($h = 0; $h -lt 24; $h++) { if ($sets[1][$h]) { $h } })
    }
}

function Test-CronWeekday {
    # The day matches the day of week field
    param($Cron, [datetime]$Date)

    $weekday = [int]$Date.DayOfWeek
    if ($Cron.DaysOfWeek[$weekday]) { return $true }
    if (-not $Cron.NthDays) { return $false }
    $Cron.NthDays[6 * $weekday + 1 + [int][Math]::Floor(($Date.Day - 1) / 7)] -or
    ($Cron.NthDays[6 * $weekday] -and $Date.AddDays(7).Month -ne $Date.Month)
}

function Test-CronDate {
    # The day matches the day of month, month and day of week fields
    param($Cron, [datetime]$Date)

    if (-not $Cron.Months[$Date.Month]) { return $false }
    $ofMonth = $Cron.DaysOfMonth[$Date.Day]
    $ofWeek = Test-CronWeekday -Cron $Cron -Date $Date
    $Cron.EitherDay ? ($ofMonth -or $ofWeek) : ($ofMonth -and $ofWeek)
}

function Test-CronTime {
    # The minute matches the whole expression
    param($Cron, [datetime]$Time)

    $Cron.Minutes[$Time.Minute] -and $Cron.Hours[$Time.Hour] -and (Test-CronDate -Cron $Cron -Date $Time)
}

function Test-CronEver {
    # Some day of some year matches: '0 22 31 2 *' never does
    param([Parameter(Mandatory)]$Cron)

    if ($Cron.EitherDay) { return $true }
    foreach ($month in 1..12) {
        if (-not $Cron.Months[$month]) { continue }
        foreach ($day in 1..[datetime]::DaysInMonth(2028, $month)) {
            if (-not $Cron.DaysOfMonth[$day]) { continue }
            if (-not $Cron.NthDays) { return $true }
            # The days of the week repeat every 28 years, February 29th included
            foreach ($year in 2026..2053) {
                if ($day -le [datetime]::DaysInMonth($year, $month) -and (Test-CronWeekday $Cron ([datetime]::new($year, $month, $day)))) { return $true }
            }
        }
    }
    $false
}

function Find-CronRun {
    <#
    .SYNOPSIS
    Looks for the runs of the job between two minutes, both included.

    .DESCRIPTION
    Returns the Latest one and how many there are (Count). Refused is the last day of the cron expression, or of
    the interval, on which the job did not run because of the calendar, and Failure, why the calendar could not
    tell.
    #>
    param([Parameter(Mandatory)]$Job, [Parameter(Mandatory)][datetime]$From, [Parameter(Mandatory)][datetime]$To)

    $found = [pscustomobject]@{ Latest = $null; Count = 0; Refused = $null; Failure = $null }
    for ($day = $To.Date; $day -ge $From.Date; $day = $day.AddDays(-1)) {
        if (-not $Job.MovesDay -and -not (Test-CronJobDate -Job $Job -Date $day)) { continue }

        $first = if ($day -eq $From.Date) { $From.TimeOfDay.TotalMinutes } else { 0 }
        $last = if ($day -eq $To.Date) { $To.TimeOfDay.TotalMinutes } else { 1439 }
        $count = 0
        $latest = -1
        foreach ($time in Get-CronDayTime $Job $day) {
            if ($time -lt $first -or $time -gt $last) { continue }
            $count++
            $latest = $time
        }
        if ($count -eq 0) { continue }

        try {
            $met = Test-CronJobDay -Job $Job -Date $day
            if ($null -eq $met) { continue }
        }
        catch {
            if (-not $found.Failure) { $found.Failure = $_.Exception.Message }
            $met = $false
        }
        if (-not $met) {
            if (-not $found.Refused) { $found.Refused = $day }
            continue
        }
        if (-not $found.Latest) { $found.Latest = $day.AddMinutes($latest) }
        $found.Count += $count
    }
    $found
}

function Get-CronLateness {
    # How late a run is. A time that the clock skipped (start of daylight saving time) was due when the
    # clock jumped over it
    param([Parameter(Mandatory)][datetime]$Due, [Parameter(Mandatory)][datetime]$Now, [TimeZoneInfo]$Zone = [TimeZoneInfo]::Local)

    $at = [datetime]::SpecifyKind($Due, [DateTimeKind]::Unspecified)
    while ($Zone.IsInvalidTime($at)) { $at = $at.AddMinutes(1) }
    $until = [datetime]::SpecifyKind($Now, [DateTimeKind]::Unspecified)
    while ($Zone.IsInvalidTime($until)) { $until = $until.AddMinutes(1) }

    # The hour that the clock skipped is in the difference of the local times, and not in that of the UTC
    # ones; the hour that it repeated, the other way around, because a local time does not say which of the two
    # it is. The smaller difference is the fair one in the first case, and errs on the side of running in the other
    $local = $until - $at
    $real = [TimeZoneInfo]::ConvertTimeToUtc($until, $Zone) - [TimeZoneInfo]::ConvertTimeToUtc($at, $Zone)
    $real -lt $local ? $real : $local
}

function Get-CronNextRun {
    # The next run of the job after a minute; $null if it is disabled or does not run in the next four
    # years. Throws if the calendar does not go that far
    param([Parameter(Mandatory)]$Job, [datetime]$After = (Get-Date))

    if (-not $Job.Enabled) { return $null }
    $cron = $Job.CronExpression
    $from = (Get-CronMinute $After).AddMinutes(1)
    $limit = $from.AddDays(1462)
    for ($day = $from.Date; $day -le $limit; $day = $day.AddDays(1)) {
        if (-not $cron) {
            if (-not $Job.MovesDay -and -not (Test-CronJobDate $Job $day)) { continue }
        }
        elseif (-not $Job.MovesDay) {
            # Test-CronDate, written out: a call for each of up to 1462 days is slow
            if (-not $cron.Months[$day.Month]) { continue }
            $ofMonth = $cron.DaysOfMonth[$day.Day]
            if (-not $ofMonth -and -not $cron.EitherDay) { continue }
            $ofWeek = $cron.NthDays ? (Test-CronWeekday $cron $day) : $cron.DaysOfWeek[[int]$day.DayOfWeek]
            if (-not ($cron.EitherDay ? ($ofMonth -or $ofWeek) : ($ofMonth -and $ofWeek))) { continue }
        }
        $time = foreach ($minute in Get-CronDayTime $Job $day) {
            $candidate = $day.AddMinutes($minute)
            if ($candidate -ge $from) { $candidate; break }
        }
        if ($time -and (Test-CronJobDay -Job $Job -Date $day)) { return $time }
    }
    $null
}
