# Reading the schedule file, and the files it includes.
#
# Each file is validated against Schemas\ElektoCron.xsd and then interpreted: cron expressions,
# references, inheritance of the defaults and path resolution. The second step goes on past what the
# first one refused, so that all the problems of a file are reported at once.
#
# A problem in the main file stops everything, with an exception. A problem in an included file leaves
# out only its jobs, and is listed in the Includes of the schedule.
#
# Relative paths start from the directory of the file where they are written, and %VARIABLE% is expanded.

$script:CronBuiltInDefaults = @{
    Timeout          = [timespan]::FromDays(1)
    Retries          = 0
    RetryInterval    = [timespan]::FromMinutes(1)
    MaxDelay         = [timespan]::FromMinutes(15)
    AllowOverlap     = $false
    SuccessExitCodes = [int[]]@(0)
}

$script:CronReasons = [string[]]@('ExitCode', 'Timeout', 'NotStarted', 'Interrupted', 'Missed', 'Calendar', 'Include')

# How far back the scheduler looks for runs it owes
$script:CronMaxDelayLimit = [timespan]::FromDays(31)

# How often the scheduler is called, unless somebody chose otherwise (Register-CronSchedulerTask)
$script:CronUsualInterval = [timespan]::FromMinutes(5)
# Without a call for longer than this, the scheduler seems to have stopped
$script:CronUsualSilence = [timespan]::FromMinutes(15)

# The longest waitAfterBoot. A run asked for with Request-CronJob waits for an hour at most, and has to outlive it
$script:CronMaxBootWait = [timespan]::FromMinutes(30)

# Problems

function Get-CronNodeLabel {
    # What to call an element in a message: Job 'nightly', Settings
    param([Parameter(Mandatory)][Xml.Linq.XElement]$Node)

    $name = $Node.Name.LocalName
    $key = switch ($name) {
        'Job' { 'id' }
        'Include' { 'path' }
        { $_ -in 'Executable', 'Calendar' } { 'name' }
    }
    if ($key -and $Node.Attribute($key)) { "$name '$($Node.Attribute($key).Value)'" } else { $name }
}

function Add-CronProblem {
    param([Parameter(Mandatory)][AllowEmptyCollection()][Collections.Generic.List[string]]$Problems,
        [Parameter(Mandatory)][Xml.Linq.XElement]$Node, [Parameter(Mandatory)][string]$Message)

    $Problems.Add("line $(([Xml.IXmlLineInfo]$Node).LineNumber): $(Get-CronNodeLabel $Node): $Message")
}

function Get-CronSortedProblem {
    # In the order of the file, and not of the steps that found them
    param([Parameter(Mandatory)][AllowEmptyCollection()][Collections.Generic.List[string]]$Problems)

    $Problems | Sort-Object -Stable { if ($_ -match '^line (\d+):') { [int]$Matches[1] } else { 0 } }
}

function New-CronScheduleException {
    param([string]$Path, [Collections.Generic.List[string]]$Problems)

    $sorted = [string[]]@(Get-CronSortedProblem $Problems)
    $message = "The schedule '$Path' has $($sorted.Count) problem(s):" + [Environment]::NewLine +
        (($sorted | ForEach-Object { "  - $_" }) -join [Environment]::NewLine)
    $exception = [IO.InvalidDataException]::new($message)
    $exception.Data['Problems'] = $sorted
    $exception
}

function Add-CronSchemaElement {
    # Collects the complex type of an element of the schema and of those inside it, by name
    param([Parameter(Mandatory)][Xml.Schema.XmlSchemaElement]$Element, [Parameter(Mandatory)][hashtable]$Types)

    $type = $Element.ElementSchemaType
    if ($type -isnot [Xml.Schema.XmlSchemaComplexType]) { return }
    $Types[$Element.QualifiedName.Name] = $type
    if ($type.ContentTypeParticle -is [Xml.Schema.XmlSchemaGroupBase]) {
        foreach ($item in $type.ContentTypeParticle.Items) {
            if ($item -is [Xml.Schema.XmlSchemaElement]) { Add-CronSchemaElement -Element $item -Types $Types }
        }
    }
}

function ConvertTo-CronSchemaProblem {
    # What the schema refused, said in terms of the job and of the format expected
    param([Parameter(Mandatory)]$Node, [Parameter(Mandatory)][string]$Message,
        [Parameter(Mandatory)][AllowEmptyCollection()][Collections.Generic.List[string]]$Problems)

    if ($Node -isnot [Xml.Linq.XAttribute]) {
        # Repeated names and ids are checked later, across the files
        if ($Message -notmatch 'duplicate key') { Add-CronProblem $Problems $Node $Message }
        return
    }

    $owner = $Node.Parent
    $name = $Node.Name.LocalName
    # The explanation of a cron expression comes from who reads it
    if ($name -eq 'cron') { return }

    # Whoever interprets the file takes the attribute as absent, so as not to complain about it again
    $Node.AddAnnotation('refused')

    if (-not $script:CronSchemaTypes) {
        $script:CronSchemaTypes = @{}
        foreach ($element in $script:CronSchemaSet.GlobalElements.Values) { Add-CronSchemaElement -Element $element -Types $script:CronSchemaTypes }
    }
    $known = @($script:CronSchemaTypes[$owner.Name.LocalName].AttributeUses.Values)
    $attribute = $known | Where-Object { $_.QualifiedName.Name -ceq $name }
    if (-not $attribute) {
        Add-CronProblem $Problems $owner "there is no attribute '$name'. The attributes are: $(($known | ForEach-Object { $_.QualifiedName.Name } | Sort-Object) -join ', ')."
        return
    }

    $documentation = $attribute.AttributeSchemaType.Annotation.Items | Select-Object -First 1
    $expected = if ($documentation) { (-join $documentation.Markup.InnerText) -replace '\s+', ' ' } elseif ($attribute.FixedValue) { $attribute.FixedValue }
    if ($expected) { $Message = "expected $expected." }
    Add-CronProblem $Problems $owner "$name=`"$($Node.Value)`" is not valid; $Message"
}

# Values

function Get-CronElement {
    # The elements of a section (Jobs/Job), which may be absent
    param([Parameter(Mandatory)][Xml.Linq.XElement]$Root, [Parameter(Mandatory)][string]$Section, [Parameter(Mandatory)][string]$Name)

    foreach ($node in $Root.Elements($Section)) { $node.Elements($Name) }
}

function Get-CronAttribute {
    param($Node, [string]$Name, $Default = $null)

    $attribute = if ($Node) { $Node.Attribute($Name) }
    if ($null -eq $attribute -or $attribute.Annotation([string]) -eq 'refused') { return $Default }
    $attribute.Value.Trim()
}

function ConvertFrom-CronBoolean {
    param([string]$Value)

    $Value -eq 'true' -or $Value -eq '1'
}

function ConvertFrom-CronExitCodeList {
    param([string]$Value)

    [int[]]@($Value -split '\s+' | Where-Object { $_ } | ForEach-Object { [int]$_ })
}

function Get-CronDuration {
    # A duration of the element, or the default
    param($Node, [string]$Name, [AllowNull()]$Default, [timespan]$Maximum = [timespan]::MaxValue,
        [Collections.Generic.List[string]]$Problems, [switch]$AllowZero)

    $value = Get-CronAttribute $Node $Name
    if (-not $value) { return $Default }
    $result = [timespan]::Parse($value, [cultureinfo]::InvariantCulture)
    if ($result -eq [timespan]::Zero -and -not $AllowZero) {
        Add-CronProblem $Problems $Node "$name=`"$value`" is not valid; it has to be greater than zero."
        return $Default
    }
    if ($result -gt $Maximum) {
        $limit = if (Test-CronWholeDay $Maximum) { "$($Maximum.Days) day(s)" } else { "$Maximum" }
        Add-CronProblem $Problems $Node "$name=`"$value`" is not valid; it can be at most $limit."
        return $Default
    }
    $result
}

function Read-CronDefault {
    # Values of Defaults, or of a Job, over those that were there
    param($Node, [Parameter(Mandatory)][hashtable]$Base, [Collections.Generic.List[string]]$Problems)

    $values = $Base.Clone()
    $values.Timeout = Get-CronDuration $Node 'timeout' $Base.Timeout -Problems $Problems
    $values.RetryInterval = Get-CronDuration $Node 'retryInterval' $Base.RetryInterval -Maximum ([timespan]::FromDays(1)) -Problems $Problems
    $values.MaxDelay = Get-CronDuration $Node 'maxDelay' $Base.MaxDelay -Maximum $script:CronMaxDelayLimit -Problems $Problems
    if ($value = Get-CronAttribute $Node 'retries') { $values.Retries = [int]$value }
    if ($value = Get-CronAttribute $Node 'allowOverlap') { $values.AllowOverlap = ConvertFrom-CronBoolean $value }
    if ($value = Get-CronAttribute $Node 'successExitCodes') { $values.SuccessExitCodes = ConvertFrom-CronExitCodeList $value }
    $values
}

# Files

function Read-CronXml {
    # The root element of an XML text
    param([Parameter(Mandatory)][string]$Text)

    $settings = [Xml.XmlReaderSettings]::new()
    $settings.DtdProcessing = [Xml.DtdProcessing]::Prohibit
    $reader = [Xml.XmlReader]::Create([IO.StringReader]::new($Text), $settings)
    try { [Xml.Linq.XDocument]::Load($reader, [Xml.Linq.LoadOptions]::SetLineInfo).Root } finally { $reader.Dispose() }
}

function Read-CronScheduleFile {
    # The root element of a schedule file, validated; nothing if there is nothing to interpret in it
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][AllowEmptyCollection()][Collections.Generic.List[string]]$Problems)

    $text = Read-CronText $Path
    if ($null -eq $text) {
        $Problems.Add("The file '$Path' does not exist.")
        return
    }
    try {
        $root = Read-CronXml $text
    }
    catch {
        $Problems.Add("Malformed XML: $(Get-CronErrorMessage $_)")
        return
    }

    if ($root.Name.LocalName -cne 'Schedule' -or $root.Name.NamespaceName) {
        $namespace = if ($root.Name.NamespaceName) { " in the namespace '$($root.Name.NamespaceName)'" }
        $Problems.Add("The root element is '$($root.Name.LocalName)'$namespace; a schedule file starts with <Schedule>, without a namespace.")
        return
    }

    $refused = [Collections.Generic.List[object]]::new()
    $handler = { param($node, $validation) $refused.Add(@{ Node = $node; Message = $validation.Message }) }.GetNewClosure()
    [Xml.Schema.Extensions]::Validate($root.Document, $script:CronSchemaSet, $handler)
    foreach ($item in $refused) { ConvertTo-CronSchemaProblem -Node $item.Node -Message $item.Message -Problems $Problems }

    $root
}

function Read-CronExecutable {
    # The executables declared in the file, over those it inherits
    param([Parameter(Mandatory)]$Root, [Parameter(Mandatory)][string]$Directory, $Inherited,
        [Parameter(Mandatory)][AllowEmptyCollection()][Collections.Generic.List[string]]$Problems)

    $executables = [ordered]@{}
    if ($Inherited) { foreach ($name in $Inherited.psbase.Keys) { $executables[$name] = $Inherited[$name] } }

    $declared = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($node in Get-CronElement $Root 'Executables' 'Executable') {
        $name = Get-CronAttribute $node 'name'
        $rawPath = Get-CronAttribute $node 'path'
        if (-not $name) { continue }
        if (-not $declared.Add($name)) {
            Add-CronProblem $Problems $node 'there is another executable with this name in the file.'
            continue
        }

        # Bare name ('pwsh', 'cmd.exe'): looked up in the PATH at run time
        $expanded = [Environment]::ExpandEnvironmentVariables([string]$rawPath)
        $isBareName = -not ([IO.Path]::IsPathRooted($expanded) -or $expanded.Contains('\') -or $expanded.Contains('/'))
        $path = if ($isBareName -or -not $rawPath) { $expanded } else { Resolve-CronPath -Path $rawPath -BasePath $Directory }

        $workingDirectory = Get-CronAttribute $node 'workingDirectory'
        if ($workingDirectory) { $workingDirectory = Resolve-CronPath -Path $workingDirectory -BasePath $Directory }

        $encoding = $null
        if ($encodingName = Get-CronAttribute $node 'outputEncoding') {
            try { $encoding = [Text.Encoding]::GetEncoding($encodingName) }
            catch { Add-CronProblem $Problems $node "outputEncoding=`"$encodingName`" is not an encoding this system knows." }
        }

        $successExitCodes = $null
        if ($value = Get-CronAttribute $node 'successExitCodes') { $successExitCodes = ConvertFrom-CronExitCodeList $value }

        $executables[$name] = [pscustomobject]@{
            PSTypeName       = 'ElektoCron.Executable'
            Name             = $name
            Path             = $path
            IsBareName       = $isBareName
            Arguments        = Get-CronAttribute $node 'arguments' ''
            WorkingDirectory = $workingDirectory
            OutputEncoding   = $encoding
            SuccessExitCodes = $successExitCodes
            Description      = Get-CronAttribute $node 'description'
        }
    }
    $executables
}

function Read-CronJob {
    # The jobs written in a file. Unresolved receives the references that only the main file can settle,
    # when the file is being read without it; otherwise they are problems
    param(
        [Parameter(Mandatory)]$Root,
        [Parameter(Mandatory)][string]$File,
        [Parameter(Mandatory)]$Executables,
        [Parameter(Mandatory)]$Calendars,
        [Parameter(Mandatory)][hashtable]$Defaults,
        [Parameter(Mandatory)][AllowEmptyCollection()][Collections.Generic.List[string]]$Problems,
        [Collections.Generic.List[object]]$Unresolved
    )

    $directory = [IO.Path]::GetDirectoryName($File)
    $ids = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($node in Get-CronElement $Root 'Jobs' 'Job') {
        $id = Get-CronAttribute $node 'id'
        if ($id -match '^(con|prn|aux|nul|com\d|lpt\d)(\.|$)') {
            Add-CronProblem $Problems $node 'this id is a reserved name in Windows, and the files of the job could not have it.'
        }
        if ($id -and -not $ids.Add($id)) { Add-CronProblem $Problems $node 'there is another job with this id in the file.' }

        $cronText = Get-CronAttribute $node 'cron'
        $cron = $null
        if ($node.Attribute('cron')) {
            try { $cron = ConvertFrom-CronExpression -Expression $cronText } catch { Add-CronProblem $Problems $node $_.Exception.Message }
        }
        $interval = Read-CronInterval -Node $node -Problems $Problems

        $executableName = Get-CronAttribute $node 'executable'
        $executable = if ($executableName) { $Executables[$executableName] }
        if ($executableName -and -not $executable) {
            if ($null -ne $Unresolved) {
                $Unresolved.Add(@{ Job = $id; Problem = "The executable '$executableName' is not declared in this file, so the main file has to declare it." })
            }
            else {
                $declared = if ($Executables.psbase.Count) { "The declared ones are: $($Executables.psbase.Keys -join ', ')." } else { 'None is declared.' }
                Add-CronProblem $Problems $node "the executable '$executableName' is not declared in Executables. $declared"
            }
        }

        $base = $Defaults
        if ($executable.SuccessExitCodes) {
            $base = $Defaults.Clone()
            $base.SuccessExitCodes = $executable.SuccessExitCodes
        }
        $values = Read-CronDefault -Node $node -Base $base -Problems $Problems

        $workingDirectory = Get-CronAttribute $node 'workingDirectory'
        $workingDirectory = if ($workingDirectory) { Resolve-CronPath -Path $workingDirectory -BasePath $directory }
        elseif ($executable.WorkingDirectory) { $executable.WorkingDirectory }
        else { $directory }

        # Calendar condition

        $calendarNames = [string[]]@((Get-CronAttribute $node 'calendar' '') -split '\s+' | Where-Object { $_ })
        $jobCalendars = [object[]]@(foreach ($calendarName in $calendarNames) {
                if ($Calendars.Contains($calendarName)) { $Calendars[$calendarName] }
                elseif ($null -ne $Unresolved) {
                    $Unresolved.Add(@{ Job = $id; Problem = "The calendar '$calendarName' has to be declared in the main file." })
                }
                else {
                    $declared = if ($Calendars.psbase.Count) { "The declared ones are: $($Calendars.psbase.Keys -join ', ')." } else { 'None is declared.' }
                    Add-CronProblem $Problems $node "the calendar '$calendarName' is not declared in Calendars. $declared"
                }
            })

        $when = Get-CronAttribute $node 'when'
        $businessDayOfMonth = [int](Get-CronAttribute $node 'businessDayOfMonth' 0)
        if (-not $node.Attribute('calendar')) {
            if ($when) { Add-CronProblem $Problems $node "when=`"$when`" needs a calendar (calendar attribute)." }
            if ($businessDayOfMonth) { Add-CronProblem $Problems $node 'businessDayOfMonth needs a calendar (calendar attribute).' }
        }
        elseif ($businessDayOfMonth -and $when -and $when -ne 'BusinessDay') {
            Add-CronProblem $Problems $node 'businessDayOfMonth only goes with when="BusinessDay", which is already the default.'
        }
        if (-not $when) { $when = 'BusinessDay' }

        $addDays = [int](Get-CronAttribute $node 'addDays' 0)
        $addBusinessDays = [int](Get-CronAttribute $node 'addBusinessDays' 0)
        if ($addDays -and $addBusinessDays) { Add-CronProblem $Problems $node 'it has both addDays and addBusinessDays: use one of them.' }
        if ($addBusinessDays) {
            if (-not $node.Attribute('calendar')) { Add-CronProblem $Problems $node 'addBusinessDays needs a calendar (calendar attribute).' }
            elseif ($when -notin 'BusinessDay', 'NextOrSameBusinessDay', 'PreviousOrSameBusinessDay') {
                Add-CronProblem $Problems $node "addBusinessDays counts from a business day, and does not go with when=`"$when`". Use addDays."
            }
        }

        # The job may run on a day other than that of the cron expression, or of the interval
        $movesDay = $addDays -or $addBusinessDays -or ($calendarNames.Count -gt 0 -and $when -in 'NextOrSameBusinessDay', 'PreviousOrSameBusinessDay')
        if ($movesDay -and $interval.Every -and -not (Test-CronWholeDay $interval.Every)) {
            $mover = if ($addDays) { 'addDays' } elseif ($addBusinessDays) { 'addBusinessDays' } else { "when=`"$when`"" }
            Add-CronProblem $Problems $node "$mover takes the run to another day, at the same time, and needs an every in whole days, such as 14.00:00:00."
        }

        $condition = @(
            if ($calendarNames.Count -gt 0) {
                $businessDayOfMonth ? "BusinessDayOfMonth=$businessDayOfMonth($($calendarNames -join ','))" : "$when($($calendarNames -join ','))"
            }
            if ($addDays) { '{0:+0;-0} day{1}' -f $addDays, ([Math]::Abs($addDays) -eq 1 ? '' : 's') }
            if ($addBusinessDays) { '{0:+0;-0} business day{1}' -f $addBusinessDays, ([Math]::Abs($addBusinessDays) -eq 1 ? '' : 's') }
        ) -join ' '

        $arguments = Get-CronAttribute $node 'arguments' ''
        $allArguments = (@($executable.Arguments, $arguments) | Where-Object { $_ }) -join ' '

        [pscustomobject]@{
            PSTypeName         = 'ElektoCron.Job'
            Id                 = $id
            Enabled            = ConvertFrom-CronBoolean (Get-CronAttribute $node 'enabled' 'true')
            # By Disable-CronJob; see Merge-CronDisabled
            DisabledSince      = $null
            DisabledBy         = $null
            Cron               = $cronText
            Every              = $interval.Every
            StartingAt         = $interval.StartingAt
            Condition          = $condition
            Command            = (@($executable.Path, $allArguments) | Where-Object { $_ }) -join ' '
            Description        = Get-CronAttribute $node 'description'
            File               = $File
            CronExpression     = $cron
            Executable         = $executable
            Arguments          = $arguments
            AllArguments       = $allArguments
            WorkingDirectory   = $workingDirectory
            Timeout            = $values.Timeout
            Retries            = $values.Retries
            RetryInterval      = $values.RetryInterval
            MaxDelay           = $values.MaxDelay
            AllowOverlap       = $values.AllowOverlap
            SuccessExitCodes   = $values.SuccessExitCodes
            # What the job leaves to the Defaults
            Inherited          = [string[]]@('timeout', 'retries', 'retryInterval', 'maxDelay', 'allowOverlap', 'successExitCodes' |
                    Where-Object { -not $node.Attribute($_) -and -not ($_ -eq 'successExitCodes' -and $executable.SuccessExitCodes) })
            CalendarNames      = $calendarNames
            Calendars          = $jobCalendars
            When               = if ($calendarNames.Count -gt 0) { $when } else { $null }
            BusinessDayOfMonth = $businessDayOfMonth
            AddDays            = $addDays
            AddBusinessDays    = $addBusinessDays
            MovesDay           = $movesDay
        }
    }
}

function Assert-CronIncludedFile {
    # What belongs to the main file only is a problem in an included one, and not silently ignored
    param([Parameter(Mandatory)]$Root, [Parameter(Mandatory)][AllowEmptyCollection()][Collections.Generic.List[string]]$Problems)

    foreach ($name in 'Settings', 'OnFailure', 'Defaults', 'Calendars') {
        foreach ($node in $Root.Elements($name)) { Add-CronProblem $Problems $node 'only the main file can have this element, not one that is included.' }
    }
    foreach ($node in Get-CronElement $Root 'Jobs' 'Include') {
        Add-CronProblem $Problems $node 'an included file cannot include others; include this one in the main file.'
    }
}

function Get-CronIncludedFile {
    # The files an Include stands for, with the problem of those that cannot be found
    param([Parameter(Mandatory)]$Node, [Parameter(Mandatory)][string]$Directory)

    $path = Resolve-CronPath -Path (Get-CronAttribute $Node 'path') -BasePath $Directory
    $pattern = [IO.Path]::GetFileName($path)
    if ($pattern -notmatch '[*?]') { return @{ Path = $path; Problem = $null } }

    $folder = [IO.Path]::GetDirectoryName($path)
    if (-not [IO.Directory]::Exists($folder)) { return @{ Path = $path; Problem = "The directory '$folder' does not exist." } }
    [IO.Directory]::GetFiles($folder, $pattern) | Where-Object { -not [IO.Path]::GetFileName($_).StartsWith('.') } | Sort-Object |
        ForEach-Object { @{ Path = $_; Problem = $null } }
}

function Read-CronOnFailure {
    param($Node, [Parameter(Mandatory)][string]$Directory, [Parameter(Mandatory)]$Executables,
        [Parameter(Mandatory)][AllowEmptyCollection()][Collections.Generic.List[string]]$Problems)

    if (-not $Node) { return }

    $reasons = Get-CronAttribute $Node 'reasons'
    $onFailure = [pscustomobject]@{
        Reasons        = if ($reasons) { [string[]]($reasons -split '\s+') } else { $script:CronReasons }
        RepeatInterval = Get-CronDuration $Node 'repeatInterval' ([timespan]::FromDays(1)) -Problems $Problems -AllowZero
        Run            = $null
        Mail           = $null
    }

    if ($run = $Node.Element('Run')) {
        $name = Get-CronAttribute $run 'executable'
        $executable = if ($name) { $Executables[$name] }
        if ($executable) {
            $onFailure.Run = [pscustomobject]@{
                Id               = 'OnFailure'
                Executable       = $executable
                AllArguments     = (@($executable.Arguments, (Get-CronAttribute $run 'arguments')) | Where-Object { $_ }) -join ' '
                WorkingDirectory = if ($executable.WorkingDirectory) { $executable.WorkingDirectory } else { $Directory }
                Timeout          = [timespan]::FromMinutes(2)
                SuccessExitCodes = if ($executable.SuccessExitCodes) { $executable.SuccessExitCodes } else { [int[]]@(0) }
            }
        }
        elseif ($name) {
            Add-CronProblem $Problems $Node "the executable '$name' of Run is not declared in Executables."
        }
    }
    if ($mail = $Node.Element('Mail')) {
        $onFailure.Mail = [pscustomobject]@{ To = Get-CronAttribute $mail 'to'; Account = Get-CronAttribute $mail 'account' }
    }
    if (-not $Node.Element('Run') -and -not $Node.Element('Mail')) {
        Add-CronProblem $Problems $Node 'it needs a Run, with the program to start, or a Mail.'
    }
    $onFailure
}

function Import-CronSchedule {
    <#
    .SYNOPSIS
    Reads and validates a schedule file, returning the interpreted schedule.

    .DESCRIPTION
    Throws if the main file has any problem. The problems of the included files are in the Includes of
    the schedule, and their jobs are left out.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        # Does not read the included files: validates this one away from the target machine
        [switch]$SkipIncludes,
        # The file is meant to be included by another: what depends on the main file goes to Unresolved
        [switch]$Included
    )

    $fullPath = [IO.Path]::GetFullPath($Path)
    if (-not [IO.File]::Exists($fullPath)) {
        throw [IO.FileNotFoundException]::new("The schedule file '$fullPath' does not exist.", $fullPath)
    }

    $problems = [Collections.Generic.List[string]]::new()
    $root = Read-CronScheduleFile -Path $fullPath -Problems $problems
    if (-not $root) { throw (New-CronScheduleException -Path $fullPath -Problems $problems) }

    $directory = [IO.Path]::GetDirectoryName($fullPath)
    $unresolved = $null
    if ($Included) {
        $unresolved = [Collections.Generic.List[object]]::new()
        Assert-CronIncludedFile -Root $root -Problems $problems
    }

    $settings = $root.Element('Settings')
    $waitAfterBoot = Get-CronDuration $settings 'waitAfterBoot' ([timespan]::Zero) -Maximum $script:CronMaxBootWait -Problems $problems -AllowZero
    $defaults = Read-CronDefault -Node $root.Element('Defaults') -Base $script:CronBuiltInDefaults -Problems $problems

    # The holiday files are only read when somebody asks about a date (see Get-CronWorkdayCalendar)
    $calendars = [ordered]@{}
    foreach ($node in Get-CronElement $root 'Calendars' 'Calendar') {
        $name = Get-CronAttribute $node 'name'
        if (-not $name) { continue }
        if ($calendars.Contains($name)) {
            Add-CronProblem $problems $node 'there is another calendar with this name.'
            continue
        }
        $holidays = Get-CronAttribute $node 'holidays'
        $weekend = Get-CronAttribute $node 'weekend'
        $calendars[$name] = [pscustomobject]@{
            PSTypeName   = 'ElektoCron.Calendar'
            Name         = $name
            Description  = Get-CronAttribute $node 'description'
            HolidaysPath = if ($holidays) { Resolve-CronPath -Path $holidays -BasePath $directory } else { $null }
            Weekend      = if ($null -ne $weekend) { , [DayOfWeek[]]@($weekend -split '\s+' | Where-Object { $_ }) } else { $null }
            Workdays     = $null
            Problem      = $null
        }
    }

    $executables = Read-CronExecutable -Root $root -Directory $directory -Problems $problems
    $onFailure = Read-CronOnFailure -Node $root.Element('OnFailure') -Directory $directory -Executables $executables -Problems $problems

    $reading = @{ Calendars = $calendars; Defaults = $defaults }
    $jobs = [Collections.Generic.List[object]]@(Read-CronJob @reading -Root $root -File $fullPath -Executables $executables `
            -Problems $problems -Unresolved $unresolved)

    if ($problems.Count -gt 0) { throw (New-CronScheduleException -Path $fullPath -Problems $problems) }

    # Included files

    $includes = [Collections.Generic.List[object]]::new()
    $owners = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($job in $jobs) { $owners[$job.Id] = $fullPath }

    $seen = [Collections.Generic.HashSet[string]]::new(($IsWindows ? [StringComparer]::OrdinalIgnoreCase : [StringComparer]::Ordinal))
    [void]$seen.Add($fullPath)
    foreach ($node in $(if (-not $SkipIncludes -and -not $Included) { Get-CronElement $root 'Jobs' 'Include' })) {
        foreach ($file in Get-CronIncludedFile -Node $node -Directory $directory) {
            if (-not $seen.Add($file.Path)) { continue }

            $fileProblems = [Collections.Generic.List[string]]::new()
            $fileJobs = @()
            try {
                if ($file.Problem) {
                    $fileProblems.Add($file.Problem)
                }
                elseif ($fileRoot = Read-CronScheduleFile -Path $file.Path -Problems $fileProblems) {
                    Assert-CronIncludedFile -Root $fileRoot -Problems $fileProblems
                    $fileExecutables = Read-CronExecutable -Root $fileRoot -Directory ([IO.Path]::GetDirectoryName($file.Path)) `
                        -Inherited $executables -Problems $fileProblems
                    $fileJobs = @(Read-CronJob @reading -Root $fileRoot -File $file.Path -Executables $fileExecutables -Problems $fileProblems)
                    foreach ($job in $fileJobs) {
                        if ($job.Id -and $owners.ContainsKey($job.Id)) {
                            $fileProblems.Add("Job '$($job.Id)': '$($owners[$job.Id])' already has a job with this id.")
                        }
                    }
                }
            }
            catch {
                $fileProblems.Add("The file could not be read: $(Get-CronErrorMessage $_)")
            }

            if ($fileProblems.Count -gt 0) { $fileJobs = @() }
            foreach ($job in $fileJobs) {
                $jobs.Add($job)
                $owners[$job.Id] = $file.Path
            }
            $includes.Add([pscustomobject]@{
                    PSTypeName = 'ElektoCron.Include'
                    Path       = $file.Path
                    Jobs       = $fileJobs.Count
                    Problems   = [string[]]@(Get-CronSortedProblem $fileProblems)
                })
        }
    }

    [pscustomobject]@{
        PSTypeName       = 'ElektoCron.Schedule'
        Path             = $fullPath
        Name             = [IO.Path]::GetFileNameWithoutExtension($fullPath)
        Directory        = $directory
        LogDirectory     = Resolve-CronPath -Path (Get-CronAttribute $settings 'logDirectory' 'logs') -BasePath $directory
        StateDirectory   = Resolve-CronPath -Path (Get-CronAttribute $settings 'stateDirectory' 'state') -BasePath $directory
        LogRetentionDays = [int](Get-CronAttribute $settings 'logRetentionDays' 0)
        HistoryRuns      = [int](Get-CronAttribute $settings 'historyRuns' 50)
        WaitAfterBoot    = $waitAfterBoot
        OnFailure        = $onFailure
        Defaults         = $defaults
        Calendars        = $calendars
        Executables      = $executables
        Jobs             = $jobs.ToArray()
        Includes         = $includes.ToArray()
        Unresolved       = if ($unresolved) { $unresolved.ToArray() } else { @() }
        # A simulation: nothing is written, not even to the log
        DryRun           = $false
    }
}

function Find-CronJob {
    # The jobs with these ids. One that finds nothing is an error
    param([Parameter(Mandatory)]$Schedule, [Parameter(Mandatory)][string[]]$Id, [switch]$Exact)

    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($pattern in $Id) {
        $found = @($Schedule.Jobs | Where-Object { if ($Exact) { $_.Id -eq $pattern } else { $_.Id -like $pattern } })
        if (-not $found) {
            $broken = @($Schedule.Includes | Where-Object { $_.Problems } | ForEach-Object { $_.Path })
            $hint = if ($broken) { " It may be in a file that cannot be used now: $($broken -join ', ')." }
            throw "The job '$pattern' does not exist in '$($Schedule.Path)'.$hint"
        }
        foreach ($job in $found) { if ($seen.Add($job.Id)) { $job } }
    }
}

function Write-CronIncludeWarning {
    # For the commands that only look at the schedule: the jobs of these files are missing from the answer
    param([Parameter(Mandatory)]$Schedule)

    foreach ($include in $Schedule.Includes) {
        if ($include.Problems) { Write-Warning "The jobs of '$($include.Path)' are left out: $($include.Problems -join ' ')" }
    }
}

function Get-CronFallbackSchedule {
    # When the schedule cannot be used, the error still has to go to some log: the declared
    # logDirectory, or 'logs' next to the file. If the file cannot even be read, only a directory that
    # already exists will do: the file may be missing because its directory is being replaced
    param([Parameter(Mandatory)][string]$Path)

    $directory = [IO.Path]::GetDirectoryName($Path)
    $fallback = [pscustomobject]@{
        Path         = $Path
        Name         = [IO.Path]::GetFileNameWithoutExtension($Path)
        Directory    = $directory
        LogDirectory = Join-CronPath $directory 'logs'
        Fallback     = $true
        DryRun       = $false
    }
    try {
        if ($text = Read-CronText $Path) {
            $settings = (Read-CronXml $text).Element('Settings')
            $fallback.LogDirectory = Resolve-CronPath -Path (Get-CronAttribute $settings 'logDirectory' 'logs') -BasePath $directory
            $fallback.Fallback = $false
        }
    }
    catch {
        Write-Verbose "Could not read the logDirectory of '$Path': $(Get-CronErrorMessage $_)"
    }
    $fallback
}
