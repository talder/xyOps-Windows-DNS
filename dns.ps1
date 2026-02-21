#requires -Version 7.0
# Copyright (c) 2026 Tim Alderweireldt. All rights reserved.
<#!
xyOps Windows DNS Event Plugin (PowerShell 7)
Manage Microsoft Windows DNS Server records including:
- Add A/AAAA records (with optional PTR auto-creation)
- Add CNAME records
- Remove DNS records (A, AAAA, CNAME) with optional PTR cleanup
- Remove PTR records
- Query DNS records by name and type

Requires: Windows DnsServer PowerShell module (RSAT or DNS Server role)
Platform: Windows only — must run on the DNS server itself (via xyOps Satellite)

I/O contract:
- Read one JSON object from STDIN (job), write progress/messages as JSON lines of the
  form: { "xy": 1, ... } to STDOUT.
- On success, emit: { "xy": 1, "code": 0, "data": <result>, "description": "..." }
- On error, emit:   { "xy": 1, "code": <nonzero>, "description": "..." } and exit 1.

Test locally:
  pwsh -NoProfile -ExecutionPolicy Bypass -File .\dns.ps1 < job.json
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

#region xyOps Output Helpers

function Write-XY {
  param([hashtable]$Object)
  $payload = [ordered]@{ xy = 1 }
  foreach ($k in $Object.Keys) { $payload[$k] = $Object[$k] }
  [Console]::Out.WriteLine(($payload | ConvertTo-Json -Depth 20 -Compress))
  [Console]::Out.Flush()
}

function Write-XYProgress {
  param([double]$Value, [string]$Status)
  $o = @{ progress = [math]::Round($Value, 4) }
  if ($Status) { $o.status = $Status }
  Write-XY $o
}

function Write-XYSuccess {
  param($Data, [string]$Description, [array]$Files = @())
  $o = @{ code = 0; data = $Data }
  if ($Description) { $o.description = $Description }
  if ($Files.Count -gt 0) { $o.files = $Files }
  Write-XY $o
}

function Write-XYError {
  param([int]$Code, [string]$Description)
  Write-XY @{ code = $Code; description = $Description }
}

function Read-JobFromStdin {
  $raw = [Console]::In.ReadToEnd()
  if ([string]::IsNullOrWhiteSpace($raw)) { throw 'No job JSON received on STDIN' }
  return $raw | ConvertFrom-Json -ErrorAction Stop
}

function Get-Param {
  param($Params, [string]$Name, $Default = $null)
  if ($Params.PSObject.Properties.Name -contains $Name) { return $Params.$Name }
  return $Default
}

function Get-NestedValue {
  param($Object, [string]$Path)
  if (-not $Path -or ($Path.Trim() -eq '')) { return $Object }
  $cur = $Object
  foreach ($part in $Path.Split('.')) {
    if ($null -eq $cur) { return $null }
    if ($cur -is [System.Collections.IDictionary]) {
      if (-not $cur.Contains($part)) { return $null }
      $cur = $cur[$part]
    }
    else {
      $cur = $cur.PSObject.Properties[$part].Value
    }
  }
  return $cur
}

#endregion

#region DnsServer Module Check

function Assert-DnsServerModule {
  if (-not (Get-Module -ListAvailable -Name 'DnsServer')) {
    throw ('The DnsServer PowerShell module is not installed. ' +
           'This plugin requires Windows with the DNS Server role or RSAT DNS Server Tools. ' +
           'Install RSAT: Add-WindowsCapability -Online -Name Rsat.Dns.Tools~~~~0.0.1.0')
  }
  Import-Module DnsServer -ErrorAction Stop
}

#endregion

#region Helper Functions

function Get-ReverseZoneName {
  param([string]$IPAddress, [int]$Prefix = 24)
  # Returns the zone name where the PTR record should be placed.
  # /16:      O2.O1.in-addr.arpa
  # /17-/24:  O3.O2.O1.in-addr.arpa
  $octets = $IPAddress -split '\.'
  if ($octets.Count -ne 4) { return $null }
  if ($Prefix -le 16) {
    return "$($octets[1]).$($octets[0]).in-addr.arpa"
  }
  return "$($octets[2]).$($octets[1]).$($octets[0]).in-addr.arpa"
}

function Get-PtrRecordName {
  param([string]$IPAddress, [int]$Prefix = 24)
  # /16:      O4.O3  (e.g. 100.1 for 192.168.1.100)
  # /17-/24:  O4     (e.g. 100)
  $octets = $IPAddress -split '\.'
  if ($octets.Count -ne 4) { return $null }
  if ($Prefix -le 16) {
    return "$($octets[3]).$($octets[2])"
  }
  return $octets[3]
}

function Get-ReverseZoneList {
  param([string]$IPAddress, [int]$Prefix = 24)
  # Returns all reverse zone names to create for a given IP/prefix.
  # /16:      single zone  O2.O1.in-addr.arpa
  # /24:      single zone  O3.O2.O1.in-addr.arpa
  # /17-/23:  multiple /24 zones covering the subnet
  $octets = $IPAddress -split '\.'
  if ($octets.Count -ne 4) { return @() }

  if ($Prefix -le 16) {
    return @("$($octets[1]).$($octets[0]).in-addr.arpa")
  }
  if ($Prefix -ge 24) {
    return @("$($octets[2]).$($octets[1]).$($octets[0]).in-addr.arpa")
  }

  # /17 through /23 — compute all /24 blocks in the subnet
  $hostBits  = 24 - $Prefix
  $blockSize = [math]::Pow(2, $hostBits)
  $thirdOctet = [int]$octets[2]
  $startOctet = [int]($thirdOctet - ($thirdOctet % $blockSize))
  $endOctet   = $startOctet + $blockSize - 1

  $zones = @()
  for ($i = $startOctet; $i -le $endOctet; $i++) {
    $zones += "$i.$($octets[1]).$($octets[0]).in-addr.arpa"
  }
  return $zones
}

function Format-TTL {
  param([string]$TTLSeconds)
  $sec = [int]$TTLSeconds
  if ($sec -ge 86400) { return "$([math]::Floor($sec / 86400))d $([math]::Floor(($sec % 86400) / 3600))h" }
  if ($sec -ge 3600) { return "$([math]::Floor($sec / 3600))h $([math]::Floor(($sec % 3600) / 60))m" }
  if ($sec -ge 60) { return "$([math]::Floor($sec / 60))m $($sec % 60)s" }
  return "${sec}s"
}

function Resolve-InputValue {
  param($Params, $JobInput, [string]$FieldName, [string]$SourceField, [string]$DataPathField)

  $source = Get-Param $Params $SourceField 'manual'
  if ($source -eq 'input') {
    if (-not $JobInput) { throw 'No input data available from previous job' }
    $inputData = if ($JobInput.PSObject.Properties.Name -contains 'data') { $JobInput.data } else { $JobInput }
    $path = Get-Param $Params $DataPathField ''
    $val = Get-NestedValue $inputData $path
    if ($null -eq $val) { throw "Data path '$path' not found in input data" }
    return [string]$val
  }

  return Get-Param $Params $FieldName ''
}

function New-DnsZone {
  param([string]$ZoneName)
  # Generic zone creator: checks existence, tries AD-integrated, then file-based.
  try {
    $null = Get-DnsServerZone -Name $ZoneName -ErrorAction Stop
    return @{ zone = $ZoneName; existed = $true; created = $false }
  }
  catch {
    # Zone does not exist — attempt to create it
  }

  try {
    Add-DnsServerPrimaryZone -Name $ZoneName -ReplicationScope 'Domain' -ErrorAction Stop
    return @{ zone = $ZoneName; existed = $false; created = $true; method = 'AD-integrated (Domain)' }
  }
  catch {
    try {
      Add-DnsServerPrimaryZone -Name $ZoneName -ZoneFile "$ZoneName.dns" -ErrorAction Stop
      return @{ zone = $ZoneName; existed = $false; created = $true; method = 'File-based' }
    }
    catch {
      throw "Failed to create zone '$ZoneName': $($_.Exception.Message)"
    }
  }
}

function Ensure-ReverseZones {
  param([string]$IPAddress, [int]$Prefix = 24)
  # Creates all reverse zones needed for the given IP/prefix.
  $zoneNames = Get-ReverseZoneList -IPAddress $IPAddress -Prefix $Prefix
  $results = @()
  foreach ($z in $zoneNames) {
    $results += New-DnsZone -ZoneName $z
  }
  return $results
}

#endregion

#region Tool: Add A/AAAA Record

function Invoke-AddRecord {
  param($Params, $JobInput)

  Write-XYProgress 0.10 'Validating parameters...'

  $zoneName   = (Resolve-InputValue $Params $JobInput 'zoneName' 'inputSource' 'dataPath').Trim()
  $recordName = (Resolve-InputValue $Params $JobInput 'recordName' 'inputSource' 'dataPath').Trim()
  $recordType = (Get-Param $Params 'recordType' 'A').ToUpper()
  $ipAddress  = (Resolve-InputValue $Params $JobInput 'ipAddress' 'inputSource' 'dataPath').Trim()
  $ttlStr     = (Get-Param $Params 'ttl' '3600').ToString().Trim()
  $createPtr  = if ($Params.PSObject.Properties.Name -contains 'createPtr') { [bool]$Params.createPtr } else { $true }
  $createReverseZone = if ($Params.PSObject.Properties.Name -contains 'createReverseZone') { [bool]$Params.createReverseZone } else { $false }
  $reverseZonePrefix = [int](Get-Param $Params 'reverseZonePrefix' '24').ToString().Trim().TrimStart('/')
  $reverseZone = (Get-Param $Params 'reverseZone' '').Trim()

  if (-not $zoneName)   { throw 'Zone Name is required' }
  if (-not $recordName) { throw 'Record Name is required' }
  if (-not $ipAddress)  { throw 'IP Address is required' }
  if ($recordType -notin @('A', 'AAAA')) { throw "Record Type must be A or AAAA, got: $recordType" }

  # Validate IP address
  $parsedIP = $null
  if (-not [System.Net.IPAddress]::TryParse($ipAddress, [ref]$parsedIP)) {
    throw "Invalid IP address: $ipAddress"
  }
  if ($recordType -eq 'A' -and $parsedIP.AddressFamily -ne 'InterNetwork') {
    throw "A record requires an IPv4 address, got IPv6: $ipAddress"
  }
  if ($recordType -eq 'AAAA' -and $parsedIP.AddressFamily -ne 'InterNetworkV6') {
    throw "AAAA record requires an IPv6 address, got IPv4: $ipAddress"
  }

  $ttl = [TimeSpan]::FromSeconds([int]$ttlStr)
  $fqdn = "$recordName.$zoneName"

  # Display configuration
  Write-XY @{ table = @{
    title  = 'Configuration'
    header = @('Setting', 'Value')
    rows   = @(
      @('Zone', $zoneName),
      @('Record', "$recordName ($recordType)"),
      @('IP Address', $ipAddress),
      @('TTL', "$(Format-TTL $ttlStr) ($ttlStr seconds)"),
      @('Create PTR', $(if ($createPtr) { 'Yes' } else { 'No' })),
      @('Create Reverse Zone', $(if ($createReverseZone) { 'Yes (if missing)' } else { 'No' })),
      @('Reverse Zone Prefix', "/$reverseZonePrefix"),
      @('FQDN', $fqdn)
    )
    caption = ''
  } }

  # Build common parameters
  $dnsParams = @{
    ZoneName     = $zoneName
    Name         = $recordName
    TimeToLive   = $ttl
    ErrorAction  = 'Stop'
  }

  # Add the record
  Write-XYProgress 0.40 "Adding $recordType record: $fqdn -> $ipAddress..."

  if ($recordType -eq 'A') {
    Add-DnsServerResourceRecordA @dnsParams -IPv4Address $ipAddress
  } else {
    Add-DnsServerResourceRecordAAAA @dnsParams -IPv6Address $ipAddress
  }

  Write-XYProgress 0.60 "$recordType record added successfully"

  # Create PTR record if requested (IPv4 only for now)
  $ptrCreated = $false
  $ptrDetails = $null
  $reverseZoneCreated = $false

  if ($createPtr -and $recordType -eq 'A') {
    Write-XYProgress 0.65 'Creating PTR record...'

    $ptrZone = if ($reverseZone) { $reverseZone } else { Get-ReverseZoneName -IPAddress $ipAddress -Prefix $reverseZonePrefix }
    $ptrName = Get-PtrRecordName -IPAddress $ipAddress -Prefix $reverseZonePrefix

    if ($ptrZone -and $ptrName) {
      # Optionally create the reverse lookup zone(s) if they do not exist
      if ($createReverseZone) {
        Write-XYProgress 0.70 "Ensuring reverse zone(s) exist (/$reverseZonePrefix)..."
        try {
          $zoneResults = Ensure-ReverseZones -IPAddress $ipAddress -Prefix $reverseZonePrefix
          $newZones = @($zoneResults | Where-Object { $_.created })
          if ($newZones.Count -gt 0) {
            $reverseZoneCreated = $true
            $zoneRows = @()
            foreach ($zr in $newZones) {
              $zoneRows += ,@($zr.zone, $zr.method)
            }
            Write-XY @{ table = @{
              title  = 'Reverse Zone(s) Created'
              header = @('Zone', 'Method')
              rows   = $zoneRows
              caption = "$($newZones.Count) reverse lookup zone(s) created automatically"
            } }
          }
        }
        catch {
          $ptrDetails = @{ zone = $ptrZone; name = $ptrName; error = "Reverse zone creation failed: $($_.Exception.Message)" }
          Write-XY @{ table = @{
            title  = 'Reverse Zone Warning'
            header = @('Property', 'Value')
            rows   = @(
              @('Zone', $ptrZone),
              @('Error', $_.Exception.Message)
            )
            caption = 'Could not create reverse zone — PTR record will not be created'
          } }
        }
      }

      # Create the PTR record (only if we did not already fail on zone creation)
      if (-not $ptrDetails) {
        try {
          Write-XYProgress 0.80 'Adding PTR record...'
          $ptrParams = @{
            ZoneName        = $ptrZone
            Name            = $ptrName
            PtrDomainName   = "$fqdn."
            TimeToLive      = $ttl
            ErrorAction     = 'Stop'
          }

          Add-DnsServerResourceRecordPtr @ptrParams
          $ptrCreated = $true
          $ptrDetails = @{ zone = $ptrZone; name = $ptrName; target = "$fqdn." }
          Write-XYProgress 0.85 'PTR record created successfully'
        }
        catch {
          # PTR creation failure is non-fatal — report it but don't fail the whole operation
          $ptrDetails = @{ zone = $ptrZone; name = $ptrName; error = $_.Exception.Message }
          Write-XY @{ table = @{
            title  = 'PTR Warning'
            header = @('Property', 'Value')
            rows   = @(
              @('Reverse Zone', $ptrZone),
              @('PTR Name', $ptrName),
              @('Error', $_.Exception.Message)
            )
            caption = 'PTR record creation failed (the A record was still created successfully)'
          } }
        }
      }
    }
    else {
      $ptrDetails = @{ error = 'Could not determine reverse zone from IP address. Specify reverseZone manually.' }
    }
  }

  Write-XYProgress 0.95 'Finalizing...'

  # Results table
  $resultRows = @(
    @('Record', "$recordName.$zoneName"),
    @('Type', $recordType),
    @('IP Address', $ipAddress),
    @('TTL', $(Format-TTL $ttlStr)),
    @('Status', 'Created')
  )
  if ($createPtr -and $recordType -eq 'A') {
    $ptrStatus = if ($ptrCreated) { "Created ($($ptrDetails.name).$($ptrDetails.zone))" } elseif ($ptrDetails.error) { "Failed: $($ptrDetails.error)" } else { 'Skipped' }
    $resultRows += ,@('PTR Record', $ptrStatus)
  }

  Write-XY @{ table = @{
    title   = 'Result'
    header  = @('Property', 'Value')
    rows    = $resultRows
    caption = "$recordType record created successfully"
  } }

  [pscustomobject]@{
    tool               = 'addRecord'
    success            = $true
    zone               = $zoneName
    name               = $recordName
    fqdn               = $fqdn
    type               = $recordType
    ipAddress          = $ipAddress
    ttl                = [int]$ttlStr
    ptrCreated         = $ptrCreated
    reverseZoneCreated = $reverseZoneCreated
    ptr                = $ptrDetails
    timestamp          = [datetime]::UtcNow.ToString('o')
  }
}

#endregion

#region Tool: Add CNAME Record

function Invoke-AddCname {
  param($Params, $JobInput)

  Write-XYProgress 0.10 'Validating parameters...'

  $zoneName   = (Resolve-InputValue $Params $JobInput 'zoneName' 'inputSource' 'dataPath').Trim()
  $aliasName  = (Resolve-InputValue $Params $JobInput 'aliasName' 'inputSource' 'dataPath').Trim()
  $targetFqdn = (Resolve-InputValue $Params $JobInput 'targetFqdn' 'inputSource' 'dataPath').Trim()
  $ttlStr     = (Get-Param $Params 'ttl' '3600').ToString().Trim()

  if (-not $zoneName)   { throw 'Zone Name is required' }
  if (-not $aliasName)  { throw 'Alias Name is required' }
  if (-not $targetFqdn) { throw 'Target FQDN is required' }

  # Ensure target ends with a dot (FQDN)
  if (-not $targetFqdn.EndsWith('.')) { $targetFqdn = "$targetFqdn." }

  $ttl = [TimeSpan]::FromSeconds([int]$ttlStr)
  $fqdn = "$aliasName.$zoneName"

  Write-XY @{ table = @{
    title  = 'Configuration'
    header = @('Setting', 'Value')
    rows   = @(
      @('Zone', $zoneName),
      @('Alias', $aliasName),
      @('Target', $targetFqdn),
      @('TTL', "$(Format-TTL $ttlStr) ($ttlStr seconds)"),
      @('FQDN', $fqdn)
    )
    caption = ''
  } }

  Write-XYProgress 0.50 "Adding CNAME record: $fqdn -> $targetFqdn..."

  $dnsParams = @{
    ZoneName      = $zoneName
    Name          = $aliasName
    HostNameAlias = $targetFqdn
    TimeToLive    = $ttl
    ErrorAction   = 'Stop'
  }

  Add-DnsServerResourceRecordCName @dnsParams

  Write-XYProgress 0.95 'Finalizing...'

  Write-XY @{ table = @{
    title   = 'Result'
    header  = @('Property', 'Value')
    rows    = @(
      @('Alias', "$aliasName.$zoneName"),
      @('Type', 'CNAME'),
      @('Target', $targetFqdn),
      @('TTL', $(Format-TTL $ttlStr)),
      @('Status', 'Created')
    )
    caption = 'CNAME record created successfully'
  } }

  [pscustomobject]@{
    tool       = 'addCname'
    success    = $true
    zone       = $zoneName
    alias      = $aliasName
    fqdn       = $fqdn
    target     = $targetFqdn
    ttl        = [int]$ttlStr
    timestamp  = [datetime]::UtcNow.ToString('o')
  }
}

#endregion

#region Tool: Remove DNS Record

function Invoke-RemoveRecord {
  param($Params, $JobInput)

  Write-XYProgress 0.10 'Validating parameters...'

  $zoneName       = (Resolve-InputValue $Params $JobInput 'zoneName' 'inputSource' 'dataPath').Trim()
  $recordName     = (Resolve-InputValue $Params $JobInput 'recordName' 'inputSource' 'dataPath').Trim()
  $removeType     = (Get-Param $Params 'removeRecordType' 'A').ToUpper()
  $removePtr      = if ($Params.PSObject.Properties.Name -contains 'removePtr') { [bool]$Params.removePtr } else { $true }
  $reverseZonePrefix = [int](Get-Param $Params 'reverseZonePrefix' '24').ToString().Trim().TrimStart('/')
  $reverseZone    = (Get-Param $Params 'reverseZone' '').Trim()

  if (-not $zoneName)   { throw 'Zone Name is required' }
  if (-not $recordName) { throw 'Record Name is required' }
  if ($removeType -notin @('A', 'AAAA', 'CNAME')) { throw "Record Type must be A, AAAA, or CNAME, got: $removeType" }

  $fqdn = "$recordName.$zoneName"

  Write-XY @{ table = @{
    title  = 'Configuration'
    header = @('Setting', 'Value')
    rows   = @(
      @('Zone', $zoneName),
      @('Record', "$recordName ($removeType)"),
      @('Also Remove PTR', $(if ($removePtr -and $removeType -in @('A', 'AAAA')) { 'Yes' } else { 'N/A' }))
    )
    caption = ''
  } }

  # First, look up the record to get its data (needed for PTR removal)
  Write-XYProgress 0.30 "Looking up $removeType record: $fqdn..."

  $getParams = @{
    ZoneName    = $zoneName
    Name        = $recordName
    RRType      = $removeType
    ErrorAction = 'Stop'
  }

  try {
    $existingRecords = @(Get-DnsServerResourceRecord @getParams)
  }
  catch {
    throw "Record '$recordName' ($removeType) was not found in zone '$zoneName'."
  }
  if ($existingRecords.Count -eq 0) {
    throw "Record '$recordName' ($removeType) was not found in zone '$zoneName'."
  }

  # Collect IP addresses before deletion (for PTR cleanup)
  $ipAddresses = @()
  foreach ($rec in $existingRecords) {
    if ($removeType -eq 'A' -and $rec.RecordData.IPv4Address) {
      $ipAddresses += $rec.RecordData.IPv4Address.ToString()
    }
    elseif ($removeType -eq 'AAAA' -and $rec.RecordData.IPv6Address) {
      $ipAddresses += $rec.RecordData.IPv6Address.ToString()
    }
  }

  # Remove the record(s)
  Write-XYProgress 0.50 "Removing $removeType record: $fqdn..."

  $removeParams = @{
    ZoneName    = $zoneName
    Name        = $recordName
    RRType      = $removeType
    Force       = $true
    ErrorAction = 'Stop'
  }

  Remove-DnsServerResourceRecord @removeParams

  Write-XYProgress 0.70 "$removeType record removed"

  # Remove associated PTR records
  $ptrResults = @()
  if ($removePtr -and $removeType -eq 'A' -and $ipAddresses.Count -gt 0) {
    Write-XYProgress 0.75 'Removing associated PTR records...'

    foreach ($ip in $ipAddresses) {
      $ptrZone = if ($reverseZone) { $reverseZone } else { Get-ReverseZoneName -IPAddress $ip -Prefix $reverseZonePrefix }
      $ptrName = Get-PtrRecordName -IPAddress $ip -Prefix $reverseZonePrefix

      if ($ptrZone -and $ptrName) {
        try {
          $ptrRemoveParams = @{
            ZoneName    = $ptrZone
            Name        = $ptrName
            RRType      = 'PTR'
            Force       = $true
            ErrorAction = 'Stop'
          }

          Remove-DnsServerResourceRecord @ptrRemoveParams
          $ptrResults += @{ ip = $ip; zone = $ptrZone; name = $ptrName; removed = $true }
        }
        catch {
          $ptrResults += @{ ip = $ip; zone = $ptrZone; name = $ptrName; removed = $false; error = $_.Exception.Message }
        }
      }
    }
  }

  Write-XYProgress 0.95 'Finalizing...'

  $resultRows = @(
    @('Record', "$recordName.$zoneName"),
    @('Type', $removeType),
    @('Records Removed', $existingRecords.Count),
    @('Status', 'Deleted')
  )

  if ($ptrResults.Count -gt 0) {
    $ptrOk = @($ptrResults | Where-Object { $_.removed }).Count
    $ptrFail = @($ptrResults | Where-Object { -not $_.removed }).Count
    $resultRows += ,@('PTR Records Removed', "$ptrOk removed, $ptrFail failed")
  }

  Write-XY @{ table = @{
    title   = 'Result'
    header  = @('Property', 'Value')
    rows    = $resultRows
    caption = "$removeType record deleted successfully"
  } }

  [pscustomobject]@{
    tool           = 'removeRecord'
    success        = $true
    zone           = $zoneName
    name           = $recordName
    fqdn           = $fqdn
    type           = $removeType
    recordsRemoved = $existingRecords.Count
    ipAddresses    = $ipAddresses
    ptrResults     = $ptrResults
    timestamp      = [datetime]::UtcNow.ToString('o')
  }
}

#endregion

#region Tool: Remove PTR Record

function Invoke-RemovePtr {
  param($Params, $JobInput)

  Write-XYProgress 0.10 'Validating parameters...'

  $reverseZone  = (Resolve-InputValue $Params $JobInput 'zoneName' 'inputSource' 'dataPath').Trim()
  $ptrName      = (Resolve-InputValue $Params $JobInput 'ptrRecordName' 'inputSource' 'dataPath').Trim()

  if (-not $reverseZone) { throw 'Reverse Zone is required (e.g., 1.168.192.in-addr.arpa)' }
  if (-not $ptrName)     { throw 'PTR Record Name is required (e.g., the last octet like 100)' }

  Write-XY @{ table = @{
    title  = 'Configuration'
    header = @('Setting', 'Value')
    rows   = @(
      @('Reverse Zone', $reverseZone),
      @('PTR Name', $ptrName)
    )
    caption = ''
  } }

  # Look up the PTR record first
  Write-XYProgress 0.30 "Looking up PTR record: $ptrName in $reverseZone..."

  $getParams = @{
    ZoneName    = $reverseZone
    Name        = $ptrName
    RRType      = 'PTR'
    ErrorAction = 'Stop'
  }

  try {
    $existingRecords = @(Get-DnsServerResourceRecord @getParams)
  }
  catch {
    throw "PTR record '$ptrName' was not found in zone '$reverseZone'."
  }
  if ($existingRecords.Count -eq 0) {
    throw "PTR record '$ptrName' was not found in zone '$reverseZone'."
  }

  $ptrTarget = $existingRecords[0].RecordData.PtrDomainName

  # Remove
  Write-XYProgress 0.60 "Removing PTR record: $ptrName.$reverseZone -> $ptrTarget..."

  $removeParams = @{
    ZoneName    = $reverseZone
    Name        = $ptrName
    RRType      = 'PTR'
    Force       = $true
    ErrorAction = 'Stop'
  }

  Remove-DnsServerResourceRecord @removeParams

  Write-XYProgress 0.95 'Finalizing...'

  Write-XY @{ table = @{
    title   = 'Result'
    header  = @('Property', 'Value')
    rows    = @(
      @('PTR Record', "$ptrName.$reverseZone"),
      @('Target', $ptrTarget),
      @('Status', 'Deleted')
    )
    caption = 'PTR record deleted successfully'
  } }

  [pscustomobject]@{
    tool       = 'removePtr'
    success    = $true
    zone       = $reverseZone
    name       = $ptrName
    target     = $ptrTarget
    timestamp  = [datetime]::UtcNow.ToString('o')
  }
}

#endregion

#region Tool: Create Forward Zone

function Invoke-CreateForwardZone {
  param($Params, $JobInput)

  Write-XYProgress 0.10 'Validating parameters...'

  $zoneName = (Resolve-InputValue $Params $JobInput 'zoneName' 'inputSource' 'dataPath').Trim()
  if (-not $zoneName) { throw 'Zone Name is required' }

  Write-XY @{ table = @{
    title  = 'Configuration'
    header = @('Setting', 'Value')
    rows   = @(
      @('Zone', $zoneName),
      @('Type', 'Forward Lookup')
    )
    caption = ''
  } }

  Write-XYProgress 0.50 "Creating forward zone $zoneName..."

  $result = New-DnsZone -ZoneName $zoneName

  Write-XYProgress 0.95 'Finalizing...'

  $status = if ($result.existed) { 'Already exists' } else { "Created ($($result.method))" }
  Write-XY @{ table = @{
    title   = 'Result'
    header  = @('Property', 'Value')
    rows    = @(
      @('Zone', $zoneName),
      @('Status', $status)
    )
    caption = $(if ($result.existed) { 'Zone already existed — no changes made' } else { 'Forward lookup zone created successfully' })
  } }

  [pscustomobject]@{
    tool      = 'createForwardZone'
    success   = $true
    zone      = $zoneName
    existed   = [bool]$result.existed
    created   = [bool]$result.created
    method    = if ($result.method) { $result.method } else { $null }
    timestamp = [datetime]::UtcNow.ToString('o')
  }
}

#endregion

#region Tool: Create Reverse Zone

function Invoke-CreateReverseZone {
  param($Params, $JobInput)

  Write-XYProgress 0.10 'Validating parameters...'

  $networkId = (Resolve-InputValue $Params $JobInput 'networkId' 'inputSource' 'dataPath').Trim()
  $prefixStr = (Get-Param $Params 'reverseZonePrefix' '24').ToString().Trim().TrimStart('/')
  $prefix    = [int]$prefixStr

  if (-not $networkId) { throw 'Network ID is required (e.g., 192.168.1.0)' }
  if ($prefix -lt 16 -or $prefix -gt 24) { throw "Prefix must be between /16 and /24, got: /$prefix" }

  $zoneNames = Get-ReverseZoneList -IPAddress $networkId -Prefix $prefix
  if ($zoneNames.Count -eq 0) { throw "Invalid Network ID: $networkId" }

  Write-XY @{ table = @{
    title  = 'Configuration'
    header = @('Setting', 'Value')
    rows   = @(
      @('Network ID', $networkId),
      @('Prefix', "/$prefix"),
      @('Zones to Create', $zoneNames.Count),
      @('Type', 'Reverse Lookup')
    )
    caption = ''
  } }

  Write-XYProgress 0.30 "Creating $($zoneNames.Count) reverse zone(s)..."

  $results = @()
  $step = 0.6 / [math]::Max($zoneNames.Count, 1)
  $progress = 0.30

  foreach ($z in $zoneNames) {
    $progress += $step
    Write-XYProgress $progress "Creating zone $z..."
    $results += New-DnsZone -ZoneName $z
  }

  Write-XYProgress 0.95 'Finalizing...'

  $createdCount = @($results | Where-Object { $_.created }).Count
  $existedCount = @($results | Where-Object { $_.existed }).Count

  $rows = @()
  foreach ($r in $results) {
    $status = if ($r.existed) { 'Already exists' } else { "Created ($($r.method))" }
    $rows += ,@($r.zone, $status)
  }

  Write-XY @{ table = @{
    title   = 'Result'
    header  = @('Zone', 'Status')
    rows    = $rows
    caption = "$createdCount created, $existedCount already existed"
  } }

  [pscustomobject]@{
    tool      = 'createReverseZone'
    success   = $true
    networkId = $networkId
    prefix    = $prefix
    zones     = $results
    created   = $createdCount
    existed   = $existedCount
    timestamp = [datetime]::UtcNow.ToString('o')
  }
}

#endregion

#region Tool: Query DNS Records

function Invoke-QueryRecords {
  param($Params, $JobInput)

  Write-XYProgress 0.10 'Validating parameters...'

  $zoneName  = (Resolve-InputValue $Params $JobInput 'zoneName' 'inputSource' 'dataPath').Trim()
  $queryName = (Resolve-InputValue $Params $JobInput 'queryName' 'inputSource' 'dataPath').Trim()
  $queryType = (Get-Param $Params 'queryType' 'ALL').ToUpper()

  if (-not $zoneName) { throw 'Zone Name is required' }

  Write-XY @{ table = @{
    title  = 'Configuration'
    header = @('Setting', 'Value')
    rows   = @(
      @('Zone', $zoneName),
      @('Name Filter', $(if ($queryName) { $queryName } else { '(all records)' })),
      @('Type Filter', $queryType)
    )
    caption = ''
  } }

  Write-XYProgress 0.30 "Querying DNS records in zone $zoneName..."

  $getParams = @{
    ZoneName    = $zoneName
    ErrorAction = 'Stop'
  }
  if ($queryName) { $getParams.Name = $queryName }
  if ($queryType -ne 'ALL') { $getParams.RRType = $queryType }

  $records = @(Get-DnsServerResourceRecord @getParams)

  Write-XYProgress 0.70 "Found $($records.Count) record(s)"

  # Build results table
  $rows = @()
  $outputItems = @()
  $idx = 0

  foreach ($rec in $records) {
    $idx++
    $name  = $rec.HostName
    $type  = $rec.RecordType
    $ttl   = $rec.TimeToLive.TotalSeconds
    $value = ''

    switch ($type) {
      'A'     { $value = $rec.RecordData.IPv4Address.ToString() }
      'AAAA'  { $value = $rec.RecordData.IPv6Address.ToString() }
      'CNAME' { $value = $rec.RecordData.HostNameAlias }
      'PTR'   { $value = $rec.RecordData.PtrDomainName }
      'MX'    { $value = "$($rec.RecordData.Preference) $($rec.RecordData.MailExchange)" }
      'NS'    { $value = $rec.RecordData.NameServer }
      'SOA'   { $value = "Primary: $($rec.RecordData.PrimaryServer)" }
      'SRV'   { $value = "$($rec.RecordData.Priority) $($rec.RecordData.Weight) $($rec.RecordData.Port) $($rec.RecordData.DomainName)" }
      'TXT'   { $value = ($rec.RecordData.DescriptiveText -join ' ') }
      default { $value = $rec.RecordData.ToString() }
    }

    $rows += ,@($idx, $name, $type, $value, (Format-TTL $ttl.ToString()))

    $outputItems += [pscustomobject]@{
      name  = $name
      type  = $type
      value = $value
      ttl   = [int]$ttl
    }
  }

  if ($rows.Count -gt 0) {
    Write-XY @{ table = @{
      title   = "DNS Records — $zoneName"
      header  = @('#', 'Name', 'Type', 'Value', 'TTL')
      rows    = $rows
      caption = "Found $($records.Count) record(s)"
    } }
  }
  else {
    Write-XY @{ table = @{
      title   = "DNS Records — $zoneName"
      header  = @('Result')
      rows    = @(,@('No records found matching the specified criteria'))
      caption = ''
    } }
  }

  Write-XYProgress 0.85 'Saving results to files...'

  # Generate CSV and Markdown files
  $generatedFiles = @()
  $baseName = "dns_query_$($zoneName -replace '[^a-zA-Z0-9._-]', '_')"
  $timestamp = [datetime]::UtcNow.ToString('o')

  # --- CSV file ---
  $csvFileName = "$baseName.csv"
  $csvPath = Join-Path (Get-Location).Path $csvFileName
  $outputItems | Select-Object name, type, value, ttl | Export-Csv -Path $csvPath -NoTypeInformation -Encoding UTF8
  if (Test-Path $csvPath) { $generatedFiles += $csvFileName }

  # --- Markdown file ---
  $mdFileName = "$baseName.md"
  $mdPath = Join-Path (Get-Location).Path $mdFileName
  $mdLines = @()
  $mdLines += "# DNS Records — $zoneName"
  $mdLines += ''
  $mdLines += "- **Zone:** $zoneName"
  $mdLines += "- **Filter:** $(if ($queryName) { $queryName } else { '(all)' })"
  $mdLines += "- **Type:** $queryType"
  $mdLines += "- **Records:** $($outputItems.Count)"
  $mdLines += "- **Timestamp:** $timestamp"
  $mdLines += ''
  $mdLines += '| # | Name | Type | Value | TTL |'
  $mdLines += '|---|------|------|-------|-----|'
  $mdIdx = 0
  foreach ($item in $outputItems) {
    $mdIdx++
    $mdLines += "| $mdIdx | $($item.name) | $($item.type) | $($item.value) | $(Format-TTL $item.ttl.ToString()) |"
  }
  ($mdLines -join "`n") | Out-File -FilePath $mdPath -Encoding UTF8
  if (Test-Path $mdPath) { $generatedFiles += $mdFileName }

  Write-XYProgress 0.95 'Finalizing...'

  [pscustomobject]@{
    tool           = 'queryRecords'
    success        = $true
    zone           = $zoneName
    nameFilter     = $queryName
    typeFilter     = $queryType
    count          = $records.Count
    records        = $outputItems
    generatedFiles = $generatedFiles
    timestamp      = $timestamp
  }
}

#endregion

#region Main Entry Point

try {
  $job    = Read-JobFromStdin
  $Params = $job.params

  # Event plugin STDIN: cwd and input are top-level properties
  $Cwd = if ($job.PSObject.Properties.Name -contains 'cwd') { $job.cwd } else { $null }
  if ($Cwd -and (Test-Path $Cwd -PathType Container)) { Set-Location $Cwd }

  # Resolve job input from the previous workflow step
  $JobInput = $null
  if ($job.PSObject.Properties.Name -contains 'input') {
    $JobInput = $job.input
  }

  Write-XYProgress 0.02 'Initializing Windows DNS plugin...'

  # Verify DnsServer module
  Assert-DnsServerModule

  # Dispatch to the selected tool
  $tool = (Get-Param $Params 'tool' '').ToLower()

  $result = switch ($tool) {
    'addrecord'          { Invoke-AddRecord          -Params $Params -JobInput $JobInput }
    'addcname'           { Invoke-AddCname           -Params $Params -JobInput $JobInput }
    'createforwardzone'  { Invoke-CreateForwardZone  -Params $Params -JobInput $JobInput }
    'createreversezone'  { Invoke-CreateReverseZone  -Params $Params -JobInput $JobInput }
    'removerecord'       { Invoke-RemoveRecord       -Params $Params -JobInput $JobInput }
    'removeptr'          { Invoke-RemovePtr          -Params $Params -JobInput $JobInput }
    'queryrecords'       { Invoke-QueryRecords       -Params $Params -JobInput $JobInput }
    default              { throw "Unknown tool: '$tool'. Expected: addRecord, addCname, createForwardZone, createReverseZone, removeRecord, removePtr, queryRecords" }
  }

  # Collect generated files (from queryRecords)
  $filesArray = @()
  if ($result.PSObject.Properties['generatedFiles'] -and $result.generatedFiles) {
    $filesArray = @($result.generatedFiles)
  }

  Write-XYSuccess -Data $result -Files $filesArray -Description $(switch ($tool) {
    'addrecord'          { "Added $($result.type) record: $($result.fqdn) -> $($result.ipAddress)" }
    'addcname'           { "Added CNAME record: $($result.fqdn) -> $($result.target)" }
    'createforwardzone'  { "Forward zone '$($result.zone)': $(if ($result.created) { 'created' } else { 'already exists' })" }
    'createreversezone'  { "Reverse zone(s) for $($result.networkId)/$($result.prefix): $($result.created) created, $($result.existed) existed" }
    'removerecord'       { "Removed $($result.type) record: $($result.fqdn) ($($result.recordsRemoved) record(s))" }
    'removeptr'          { "Removed PTR record: $($result.name).$($result.zone)" }
    'queryrecords'       { "Found $($result.count) record(s) in zone $($result.zone)" }
  })

  exit 0
}
catch {
  Write-XYError -Code 1 -Description $_.Exception.Message
  exit 1
}

#endregion
