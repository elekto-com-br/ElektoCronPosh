# Jobs that run at an interval: every="07:45:00" startingAt="2027-01-04T00:00".
#
# It is for what cron cannot say, because its fields start over at each hour, day or month: every 90 minutes,
# every other Monday. The runs are startingAt, startingAt + every, startingAt + 2 x every and so on, by the local
# clock. They are always counted from startingAt, and never from the last run: a late run does not push the
# others, and nothing has to be kept in the state.
#
# Test-CronJobDate, Get-CronDayTime and Get-CronLongestGap answer for both kinds of job, so that nobody else has to
# tell them apart.

# The longest every
$script:CronMaxInterval = [timespan]::FromDays(366)

function Read-CronInterval {
    # The every and the startingAt of a Job, validated together with its cron. Every is $null if there is none, or
    # if there is something wrong with it
    param([Parameter(Mandatory)][Xml.Linq.XElement]$Node,
        [Parameter(Mandatory)][AllowEmptyCollection()][Collections.Generic.List[string]]$Problems)

    $interval = @{ Every = $null; StartingAt = $null }
    $has = @{}
    foreach ($name in 'cron', 'every', 'startingAt') { $has[$name] = $null -ne $Node.Attribute($name) }
    if ($has.cron -and -not $has.every -and -not $has.startingAt) { return $interval }

    if ($has.cron -and $has.every) { Add-CronProblem $Problems $Node 'it has both cron and every: use one of them.' }
    elseif ($has.startingAt -and -not $has.every) { Add-CronProblem $Problems $Node 'startingAt only goes with every, which is missing.' }
    elseif (-not $has.cron -and -not $has.every) {
        Add-CronProblem $Problems $Node 'it does not say when it runs: give it a cron, or an every with a startingAt.'
    }
    if ($has.every -and -not $has.startingAt) {
        Add-CronProblem $Problems $Node 'every needs a startingAt, the time of the first run, from which the others are counted.'
    }

    $every = Get-CronDuration $Node 'every' $null -Maximum $script:CronMaxInterval -Problems $Problems
    if ($every -and $every.Seconds) {
        Add-CronProblem $Problems $Node "every=`"$(Get-CronAttribute $Node 'every')`" is not valid; it has to be in whole minutes."
        $every = $null
    }

    $start = [datetime]::MinValue
    $text = Get-CronAttribute $Node 'startingAt'
    if ($text) {
        $formats = [string[]]@('yyyy-MM-ddTHH:mm', 'yyyy-MM-ddTHH:mm:ss')
        if ([datetime]::TryParseExact($text, $formats, [cultureinfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$start)) {
            $interval.StartingAt = $start
        }
        else { Add-CronProblem $Problems $Node "startingAt=`"$text`" is not valid; there is no such date or time." }
    }

    if ($every -and $interval.StartingAt) { $interval.Every = $every }
    $interval
}

function Test-CronWholeDay {
    # Every so many days, and always at the same time
    param([Parameter(Mandatory)][timespan]$Every)

    $Every.Ticks % [timespan]::TicksPerDay -eq 0
}

function Get-CronIntervalMinute {
    # The first run from the start of the day on, in minutes after it. 1440 or more if the day has none
    param([Parameter(Mandatory)]$Job, [Parameter(Mandatory)][datetime]$Date)

    $every = [long]$Job.Every.TotalMinutes
    $passed = [long]($Date.Date - $Job.StartingAt).TotalMinutes
    if ($passed -le 0) { return -$passed }
    ($every - $passed % $every) % $every
}

function Test-CronJobDate {
    # The day has a run, by the cron expression or by the interval, before the calendar has its say
    param([Parameter(Mandatory)]$Job, [Parameter(Mandatory)][datetime]$Date)

    if ($Job.CronExpression) { return Test-CronDate -Cron $Job.CronExpression -Date $Date }
    (Get-CronIntervalMinute $Job $Date) -lt 1440
}

function Get-CronDayTime {
    # The times of the runs of a day that has them, in minutes after midnight, in order
    param([Parameter(Mandatory)]$Job, [Parameter(Mandatory)][datetime]$Date)

    if ($cron = $Job.CronExpression) {
        foreach ($hour in $cron.HourList) {
            foreach ($minute in $cron.MinuteList) { 60 * $hour + $minute }
        }
        return
    }
    # The calendar may have moved the run to this day, but not to another time
    if (Test-CronWholeDay $Job.Every) { return [int]$Job.StartingAt.TimeOfDay.TotalMinutes }
    $every = [long]$Job.Every.TotalMinutes
    for ($time = Get-CronIntervalMinute $Job $Date; $time -lt 1440; $time += $every) { [int]$time }
}

function Get-CronLongestGap {
    # The longest time from one run to the next, among the days that have them
    param([Parameter(Mandatory)]$Job)

    if ($Job.Every) { return $Job.Every }
    $times = @(Get-CronDayTime $Job ([datetime]::MinValue))
    # From the last one of a day to the first one of the next
    $longest = 1440 + $times[0] - $times[-1]
    for ($i = 1; $i -lt $times.Count; $i++) { $longest = [Math]::Max($longest, $times[$i] - $times[$i - 1]) }
    [timespan]::FromMinutes($longest)
}
