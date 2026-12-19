<#
.SYNOPSIS
Tells whether a date is a business day in a calendar of the schedule.

.DESCRIPTION
With more than one calendar, the day is a business day if it is one in all of them (joint calendar).

A script started by the scheduler gets the path of the schedule in ELEKTOCRON_SCHEDULE and can use the
same calendars. For more than this question, use ElektoCalendarPosh itself (Get-NextWorkday, Add-Workday
and others), with the same holiday files.

Needs the ElektoCalendarPosh module.

.PARAMETER Path
The schedule file where the calendars are declared.

.PARAMETER Calendar
The name of one or more calendars.

.PARAMETER Date
The date. Today, when omitted.

.EXAMPLE
Test-CronBusinessDay -Path D:\Jobs\schedule.xml -Calendar br -Date 2026-12-25

.EXAMPLE
Test-CronBusinessDay -Path $env:ELEKTOCRON_SCHEDULE -Calendar br, us

Inside a script started by the scheduler: is today a business day in both Brazil and the United States?
#>
function Test-CronBusinessDay {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory, Position = 0)]
        [string]$Path,

        [Parameter(Mandatory, Position = 1)]
        [string[]]$Calendar,

        [Parameter(Position = 2, ValueFromPipeline)]
        [datetime]$Date = (Get-Date)
    )

    begin {
        $schedule = Import-CronSchedule -Path (Get-CronFullPath $Path)
        $calendars = foreach ($name in $Calendar) {
            if (-not $schedule.Calendars.Contains($name)) {
                throw "The calendar '$name' is not declared in '$($schedule.Path)'."
            }
            $schedule.Calendars[$name]
        }
    }

    process {
        Test-CronCalendarDay -Calendars $calendars -Date $Date
    }
}
