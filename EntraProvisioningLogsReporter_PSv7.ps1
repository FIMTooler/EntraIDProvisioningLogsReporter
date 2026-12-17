[CmdletBinding(DefaultParameterSetName = 'Changes')]
Param(
    [Parameter(Mandatory=$true, ParameterSetName = 'AllRecords')]
    [Parameter(Mandatory=$true, ParameterSetName = 'Changes')]
    [Parameter(Mandatory=$true, ParameterSetName = 'Failures')]
    [ValidateScript({Test-Path -Path $_ -PathType Leaf })]
    [String]$JsonFile,
    [Parameter(Mandatory=$true, ParameterSetName = 'AllRecords')]
    [Parameter(Mandatory=$true, ParameterSetName = 'Changes')]
    [Parameter(Mandatory=$true, ParameterSetName = 'Failures')]
    [ValidateScript({Test-Path -Path $_ -PathType Container })]
    [String]$OutputFolder,
    [Parameter(Mandatory=$true, ParameterSetName = 'AllRecords')]
    [switch]$AllRecords = $false,
    [Parameter(Mandatory=$true, ParameterSetName = 'Failures')]
    [switch]$Failures = $false,
    [Parameter(Mandatory=$false, ParameterSetName = 'AllRecords')]
    [Parameter(Mandatory=$false, ParameterSetName = 'Changes')]
    [Parameter(Mandatory=$false, ParameterSetName = 'Failures')]
    [switch]$Detailed = $false
)

# Functions required
Function Append-HashTable
{
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true, ValueFromPipeline = $true)]
        [AllowNull()]
        [object]
        $Source,
        [Parameter(Mandatory = $true)]
        [object]
        $Target,
        [Parameter(Mandatory = $false)]
        [object]
        $PropertyNamePrefix
    )

    if ($null -eq $Source) {
        return $Target
    }
    if ($null -eq $Target) {
        return $null
    }
    if ($Source -is [System.Collections.IDictionary] -or $Source -is [Hashtable] -or $Source -is [System.Text.Json.Nodes.JsonObject])
    {
        foreach ($prop in $Source.Keys)
        {
            $key = $PropertyNamePrefix + $prop
            # details can contain a name we already added, like description. Keep both values
            if ($Target.ContainsKey($key))
            {
                $key = $PropertyNamePrefix + "details_" + $prop
            }
            $Target.Add($key, $Source[$prop])
        }
    }
    else
    {
        foreach ($prop in ($Source.PSObject.Properties | sort -Property name))
        {
            if ($prop.MemberType -notin @('AliasProperty', 'ScriptProperty', 'NoteProperty'))
            {
                continue
            }
            $Target.Add(($PropertyNamePrefix + $prop.Name), $prop.value)
        }
    }
    return $Target
}


$fileTime = (Get-Date).ToString("yyyy-MM-dd_HHmmss")
$baseFileName = [IO.Path]::GetFileName($JsonFile) -split '\.' | Select-Object -First 1
$OutputCSVFile = "$($OutputFolder)\Report_$($baseFileName)_GeneratedOn_$($fileTime)_$($PSCmdlet.ParameterSetName).csv"

if ($Detailed)
{
    $OutputCSVFile = $OutputCSVFile.Replace(".csv","_Detailed.csv")
}

$StartDate = Get-Date

"Reading JSON - $((Get-Date).ToString("g"))" | Write-Host
# Multiple times faster and less memory intensive
$logObj = [System.Text.Json.JsonSerializer]::Deserialize[System.Text.Json.Nodes.JsonArray]([IO.File]::OpenRead(($JsonFile | Convert-Path)))
#$logObj = Get-Content -Path $JsonFile -Raw | ConvertFrom-Json -AsHashTable -DateKind String -NoEnumerate
"Reading JSON COMPLETED - $((Get-Date).ToString("g"))" | Write-Host

"Records in file: $($logObj.Count) - $((Get-Date).ToString("g"))" | Write-Host
switch ($PSCmdlet.ParameterSetName)
{
    'AllRecords'
    {
        # all entries
        "No filtering. All log events" | Write-Host
    }
    'Changes'
    {
        # successful exports. Filtering on ProvisioningStatusInfo:Status=Success includes non-changes
        "Filtering for successful exports" | Write-Host
        $logObj = @($logObj | where { $_['provisioningSteps'] | where { $_['provisioningStepType'] -in "export" -and $_['status'] -in "success" } })
    }
    'Failures'
    {
        # failures
        "Filtering for failures" | Write-Host
        $logObj = @($logObj | where {$_['provisioningStatusInfo']['status'] -in "failure" })
    }
}
"Number of items to process: $($logObj.Count)" | Write-Host
"Processing items - $((Get-Date).ToString("g"))" | Write-Host

$totalProcessedItems = [system.collections.generic.List[Object]]::new($logObj.Count)
$counter = 0
$dynamicColumns = [System.Collections.Generic.HashSet[string]]::new(200)
for ($i = 0; $i -lt $logObj.Count; $i++)
{
    if ($counter -gt 0 -and (($counter % 500) -eq 0 -or $counter -eq $logObj.count))
    {
        Write-Progress -Activity "Processing items" -Status "$($counter) of $($logObj.Count)" -PercentComplete (($counter/$logObj.Count) * 100)
    }
    try
    {
        # ***** CRITICAL NOTES *****
        # *****
        # ***** logObj[$i] is System.Text.Json.Nodes.JsonObject. Property\Key names ARE case-sensitive
        # *****
        # ***** lobObj[$i]['property\key'] does NOT reference string object, but JsonValueOfElement object
        # ***** Thus
        # ***** 1. Objects added to Hashtable are of type JsonValueOfElement, not string. They are implicitly cast to string during export to CSV
        # ***** 2. To access string value for comparison, ToString() must be called
        # ***** 3. Without ToString(), '-eq' operator for string comparision will always return $false
        # ***** 4. ALWAYS check for $null before calling ToString() to avoid error of calling method on null-valued expression
        # ***** 5. Operators such as '-in' that do implicit casts can be used in place of ToString(). Also does not require $null check
        # ***** 6. '+' operator cannot be used for string concatenation without ToString() as there is no 'op_Addition' method
        # *****    Alternative to checking for $null and calling ToString() is use expression within string - "$(lobObj[$i]['property\key'])"
        # *****

        # prep hashTable with known fields on all objects
        $updateHT = [System.Collections.Hashtable]::new(200, [StringComparer]::OrdinalIgnoreCase)
        $updateHT.Add("id", $logObj[$i]['id'])
        if ($logObj[$i]['activityDateTime'] -is [DateTime])
        {
            $updateHT.Add("activityDateTime", $logObj[$i]['activityDateTime'].ToString("u"))
        }
        else
        {
            $updateHT.Add("activityDateTime", $logObj[$i]['activityDateTime'].ToString().Replace('T', ' ').Replace('Z',''))
        }
        $updateHT.Add("durationInMilliseconds", $logObj[$i]['durationInMilliseconds'])
        $updateHT.Add("tenantId", $logObj[$i]['tenantId'])
        $updateHT.Add("jobId", $logObj[$i]['jobId'])
        $updateHT.Add("cycleId", $logObj[$i]['cycleId'])
        $updateHT.Add("changeId", $logObj[$i]['changeId'])
        $updateHT.Add("provisioningAction", $logObj[$i]['provisioningAction'])
        $updateHT.Add("sourceSystemDisplayName", $logObj[$i]['sourceSystem']['displayName'])
        $updateHT.Add("targetSystemDisplayName", $logObj[$i]['targetSystem']['displayName'])
        $updateHT.Add("initiatedByDisplayName", $logObj[$i]['initiatedBy']['displayName'])
        $updateHT.Add("provisioningStatusInfoStatus", $logObj[$i]['provisioningStatusInfo']['status'])
        $updateHT.Add("reportableIdentifier", $logObj[$i]['provisioningSteps'].Where({$_['provisioningStepType'] -in "export", "matching", "processing", "scoping" -and $null -ne $_['details']['ReportableIdentifier']}).ForEach({$_['details']['ReportableIdentifier']})[0])

        # if AllRecords or Failures selected, include failure details
        switch ($PSCmdlet.ParameterSetName)
        {
            { $_ -in 'AllRecords','Failures' }
            {
                if ($logObj[$i]['provisioningStatusInfo']['status'] -notin "success", "skipped")
                {
                    # failure known fields
                    $updateHT.Add("provisioningStatusInfo_Status", $logObj[$i]['provisioningStatusInfo']['status'])
                    $updateHT.Add("provisioningStatusInfo_errorCode", $logObj[$i]['provisioningStatusInfo']['errorInformation']['errorCode'])
                    $updateHT.Add("provisioningStatusInfo_reason", $logObj[$i]['provisioningStatusInfo']['errorInformation']['reason'])
                    $updateHT.Add("provisioningStatusInfo_additionalDetails", $logObj[$i]['provisioningStatusInfo']['errorInformation']['additionalDetails'])
                    $updateHT.Add("provisioningStatusInfo_errorCategory", $logObj[$i]['provisioningStatusInfo']['errorInformation']['errorCategory'])
                    $updateHT.Add("provisioningStatusInfo_recommendedAction", $logObj[$i]['provisioningStatusInfo']['errorInformation']['recommendedAction'])

                    # not sure if there can be multiple failed steps. Would seem unlikely. Why continue after one step failed?
                    # a warning can come before the failure, so look for a failure first
                    $failedStep = $logObj[$i]['provisioningSteps'].Where({$_['status'] -in "failure"})[0]
                    if ($null -eq $failedStep)
                    {
                        $failedStep = $logObj[$i]['provisioningSteps'].Where({$_['status'] -in "warning"})[0]
                    }
                    $updateHT.Add("provisioningSteps_Status", $failedStep['status'])
                    $updateHT.Add("provisioningSteps_name", $failedStep['name'])
                    $updateHT.Add("provisioningSteps_provisioningStepType", $failedStep['provisioningStepType'])
                    $updateHT.Add("provisioningSteps_description", $failedStep['description'])
                    # append dynamic details properties
                    $updateHT = Append-HashTable -Source $failedStep['details'] -Target $updateHT -PropertyNamePrefix "provisioningSteps_"
                }
            }
        }
        # add sourceIdentity_ properties
        # SourceIdentity object doesn't have any real details, use this to get details of identity in source system.
        # import stepType can have name of EntryImportAdd or EntryImport. Use either and pick 1st
        $updateHT.Add("sourceIdentity_EntraId", $logObj[$i]['sourceIdentity']['id'])

        # Detailed switch determines if we add sourceIdentity_ columns
        if ($Detailed -and $logObj[$i]['provisioningSteps'].Where({$_['provisioningStepType'] -in "import" -and $_['name'] -in "EntryImportAdd", "EntryImport"}).Count -gt 0)
        {
            $temp = $logObj[$i]['provisioningSteps'].Where({$_['provisioningStepType'] -in "import" -and $_['name'] -in "EntryImportAdd", "EntryImport"})[0]['details']
            $updateHT = Append-HashTable -Source $temp -Target $updateHT -PropertyNamePrefix "sourceIdentity_"
        }

        # add targetIdentity_ properties
        # TargetIdentity object doesn't have any real details, use this to get details of identity in target system.
        # matching stepType can have name of EntryImportByJoiningProperty or EntryImportByMatchingProperty or EntryImport. Use either and pick 1st
        $updateHT.Add("targetIdentity_EntraId", $logObj[$i]['targetIdentity']['id'])

        # Detailed switch determines if we add targetIdentity_ columns
        if ($Detailed -and $logObj[$i]['provisioningSteps'].Where({$_['provisioningStepType'] -in "matching" -and $_['name'] -in "EntryImport", "EntryImportByMatchingProperty", "EntryImportByJoiningProperty"}).Count -gt 0)
        {
            $temp = $logObj[$i]['provisioningSteps'].Where({$_['provisioningStepType'] -in "matching" -and $_['name'] -in "EntryImport", "EntryImportByMatchingProperty", "EntryImportByJoiningProperty"})[0]['details']
            $updateHT = Append-HashTable -Source $temp -Target $updateHT -PropertyNamePrefix "targetIdentity_"
        }

        # add modified properties
        # Entra always logs accountDisabled with a null oldValue, whether or not the value actually changed,
        # so it is ignored when deciding whether this entry represents a real change
        $realChange = $false

        # Collect target values from every matching step. There can be more than one, and the first can be empty.
        # @{} ignores case, so employeeType and EmployeeType are treated as the same attribute
        $targetDetails = @{}
        foreach ($step in $logObj[$i]['provisioningSteps'].Where({$_['provisioningStepType'] -in "matching" -and $_['name'] -in "EntryImport", "EntryImportByMatchingProperty", "EntryImportByJoiningProperty"}))
        {
            if ($null -eq $step['details'])
            {
                continue
            }
            foreach ($name in $step['details'].Keys)
            {
                # ReportableIdentifier on its own doesn't prove the target's attribute values were logged
                if ($name -ne "ReportableIdentifier" -and -not $targetDetails.ContainsKey($name) -and -not [string]::IsNullOrEmpty([string]$step['details'][$name]))
                {
                    $targetDetails[$name] = $step['details'][$name]
                }
            }
        }

        foreach ($property in $logObj[$i]['modifiedProperties'])
        {
            $targetValue = $null
            # If old value is null, use target value from provisioning steps. Else leave null so oldValue will be used
            if ($null -eq $property['oldValue'])
            {
                $targetValue = $targetDetails["$($property['displayName'])"]
            }

            # "Flow null values" logs oldValue=null, newValue="" on every run, even if the target is already empty.
            # Only ignore it when a matching step has target data, but no value for the attribute.
            $alreadyEmpty = $null -eq $property['oldValue'] -and
                [string]::IsNullOrEmpty($property['newValue']) -and
                $targetDetails.Count -gt 0 -and
                [string]::IsNullOrEmpty([string]$targetValue)

            # Some attributes, like proxyAddresses, are logged even when the value is the same.
            # Case-sensitive, because SMTP: and smtp: mean different things.
            $previousValue = if ($null -ne $property['oldValue']) { $property['oldValue'] } else { $targetValue }
            $sameValue = $null -ne $previousValue -and [string]$previousValue -ceq [string]$property['newValue']

            if ($property['displayName'] -notin "accountDisabled" -and -not $alreadyEmpty -and -not $sameValue)
            {
                $realChange = $true
            }

            # determine whether to use oldValue or targetValue
            if ($property['oldValue'] -eq $targetValue)
            {
                $updateHT.Add("$($property['displayName'])_oldValue", $property['oldValue'])
            }
            elseif ($null -ne $property['oldValue'])
            {
                $updateHT.Add("$($property['displayName'])_oldValue", $property['oldValue'])
            }
            elseif ($null -ne $targetValue)
            {
                $updateHT.Add("$($property['displayName'])_oldValue", $targetValue)
            }
            # Write warning that neither is null and values not equal
            else
            {
                "Neither oldValue or targetValue are null, but they're not equal - oldValue: '$($property['oldValue'])', targetValue: '$($targetValue)'" | Write-Warning
            }

            if ($null -eq $property['newValue'])
            {
                $updateHT.Add("$($property['displayName'])_updatedValue", "(Null)")
            }
            elseif ([string]::IsNullOrWhiteSpace($property['newValue']))
            {
                $updateHT.Add("$($property['displayName'])_updatedValue", "(EmptyString)")
            }
            else
            {
                $updateHT.Add("$($property['displayName'])_updatedValue", $property['newValue'])
            }
        }
        # records with no modifiedProperties, or only accountDisabled, clears of already-empty attributes and/or unchanged values, report no real change
        $updateHT.Add("changesExcludingAccountDisabled", $realChange)
    }
    catch
    {
        "Error parsing record #$($i) with unique id: $($logObj[$i]['id'])" | Write-Host -ForegroundColor Red
        $_ | Write-Host -ForegroundColor Red
        "Skipping and continuing on" | Write-Host -ForegroundColor Red
        continue
    }
    $totalProcessedItems.Add([PSCustomObject]$updateHT)

    foreach ($propertyName in $updateHT.Keys)
    {
        $null = $dynamicColumns.Add($propertyName)
    }
    Clear-Variable updateHT
    $counter++
}
Write-Progress -Activity "Processing items" -Completed
"Processing items COMPLETED - $((Get-Date).ToString("g"))" | Write-Host

# dynamic sourceIdentity\targetIdentity columns
$totalSourceTargetColumns = [System.Collections.Generic.HashSet[string]]::new()
# dynamic oldValue\updatedValue columns
$totalOldNewColumns = [System.Collections.Generic.HashSet[string]]::new()
# dynamic failed columns
$totalFailedColumns = [System.Collections.Generic.HashSet[string]]::new()

# populate columns that DO NOT contain oldValue\updatedValue. These will be the dynamic sourceIdentity_ and targetIdentity_ columns
# populate columns that ONLY contain oldValue\updatedValue. These will be the dynamic oldValue_ and updatedValue_ columns
$dynamicColumns | where { $_.Contains("sourceIdentity") -or $_.Contains("targetIdentity") } | % { $null = $totalSourceTargetColumns.Add($_) }
$dynamicColumns | where { $_.Contains("oldValue") -or $_.Contains("updatedValue") } | % { $null = $totalOldNewColumns.Add($_) }
$dynamicColumns | where { $_.Contains("provisioningStatusInfo") -or $_.Contains("provisioningSteps") } | % { $null = $totalFailedColumns.Add($_) }

# Beginning of CSV always has these columns
$totalColumns = [ordered]@{
    id = $null
    activityDateTime = $null
    durationInMilliseconds = $null
    tenantId = $null
    jobId = $null
    cycleId = $null
    changeId = $null
    provisioningAction = $null
    sourceSystemDisplayName = $null
    targetSystemDisplayName = $null
    initiatedByDisplayName = $null
    provisioningStatusInfoStatus = $null
    reportableIdentifier = $null
}

# ensure sourceIdentity\targetIdentity columns are always on towards the left of CSV by adding after required columns
foreach ($key in $totalSourceTargetColumns | sort)
{
    try{$totalColumns.Add($key, $null)}catch{ $Error.RemoveAt(0) }
}

# ensure failed columns are always after sourceIdentity\targetIdentity columns
foreach ($key in $totalFailedColumns | sort)
{
    try{$totalColumns.Add($key, $null)}catch{ $Error.RemoveAt(0) }
}

# change indicator sits immediately before the old\updated columns
$totalColumns.Add("changesExcludingAccountDisabled", $null)

# ensure old\updated columns are always on far right of CSV by adding to end of columns
foreach ($key in $totalOldNewColumns | sort)
{
    try{$totalColumns.Add($key, $null)}catch{ $Error.RemoveAt(0) }
}

"Exporting to CSV - $((Get-Date).ToString("g"))" | Write-Host
if ($totalProcessedItems.Count -gt 0)
{
    "Number of items to export to CSV: $($totalProcessedItems.Count)" | Write-Host
    #$totalProcessedItems | select -Property ($totalColumns.Keys -join ',').Split(',') | Export-Csv -Path $OutputCSVFile -NoTypeInformation -Encoding UTF8
    # account for attribute names like emails[type eq "work"].value where [...] can be read like a wildcard with select-object
    $totalProcessedItems | ForEach-Object {
        $row = [ordered]@{}
        foreach ($column in $totalColumns.Keys) { $row[$column] = $_.PSObject.Properties[$column].Value }
        [PSCustomObject]$row
    } | Export-Csv -Path $OutputCSVFile -NoTypeInformation -Encoding UTF8
    "Generated file: $($OutputCSVFile)" | Write-Host
}
else
{
    "No items to export to CSV: $($totalProcessedItems.Count)" | Write-Host -ForegroundColor Red
}
"Exporting to CSV COMPLETED - $((Get-Date).ToString("g"))" | Write-Host

Remove-Variable logObj,totalProcessedItems,totalColumns,totalSourceTargetColumns,totalOldNewColumns,dynamicColumns
$EndDate = Get-Date
$ElapsedTime = ($EndDate - $StartDate)
if ($ElapsedTime.Hours -eq 0)
{
    "Elapsed Time : " + $ElapsedTime.Minutes + " Minutes " + $ElapsedTime.Seconds + " Seconds" | Write-Host
}
else
{
    "Elapsed Time : " + $ElapsedTime.Hours + "Hours " + $ElapsedTime.Minutes + " Minutes " + $ElapsedTime.Seconds + " Seconds" | Write-Host
}

[System.GC]::Collect()