<#
.SYNOPSIS
    DNS and DHCP Configuration & Validation Script
    Post-migration DNS/DHCP setup for Windows Server 2025

.DESCRIPTION
    Configures DNS forwarders, conditional forwarders, reverse lookup zones,
    and DHCP scopes after Windows Server migration. Includes pre/post-migration
    validation to ensure continuity of name resolution and IP assignment.

.PARAMETER DnsServer
    FQDN or IP of the DNS server to configure.

.PARAMETER DhcpServer
    FQDN or IP of the DHCP server to configure.

.PARAMETER DomainName
    The target domain name (e.g., newdomain.local).

.PARAMETER ValidateOnly
    If $true, only runs validation — no configuration changes.

.EXAMPLE
    .\dns_dhcp_config.ps1 -DnsServer "10.0.0.10" -DhcpServer "10.0.0.11" `
        -DomainName "newdomain.local" -ValidateOnly $false
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$DnsServer = $env:DNS_SERVER,

    [Parameter(Mandatory = $false)]
    [string]$DhcpServer = $env:DHCP_SERVER,

    [Parameter(Mandatory = $false)]
    [string]$DomainName = "newdomain.local",

    [Parameter(Mandatory = $false)]
    [string[]]$DnsForwarders = @("8.8.8.8", "8.8.4.4", "1.1.1.1"),

    [Parameter(Mandatory = $false)]
    [string]$NetworkID = "10.0.0.0/24",

    [Parameter(Mandatory = $false)]
    [bool]$ValidateOnly = $true,

    [Parameter(Mandatory = $false)]
    [string]$ReportPath = "C:\migration_reports\dns_dhcp_$(Get-Date -Format 'yyyyMMdd_HHmmss').json"
)

$ErrorActionPreference = "Stop"
$script:ValidationResults = @()
$script:ConfigChanges = @()

function Write-DnsLog {
    param([string]$Message, [string]$Level = "INFO")
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $color = switch ($Level) { "ERROR" { "Red" } "WARN" { "Yellow" } "SUCCESS" { "Green" } default { "Cyan" } }
    Write-Host "[$ts][$Level] $Message" -ForegroundColor $color
}

function Test-DnsModuleAvailable {
    if (-not (Get-Module -ListAvailable -Name DnsServer)) {
        Write-DnsLog "DnsServer module not available. Install DNS Server Tools." "WARN"
        return $false
    }
    Import-Module DnsServer -ErrorAction SilentlyContinue
    return $true
}

function Test-DhcpModuleAvailable {
    if (-not (Get-Module -ListAvailable -Name DhcpServer)) {
        Write-DnsLog "DhcpServer module not available. Install DHCP Server Tools." "WARN"
        return $false
    }
    Import-Module DhcpServer -ErrorAction SilentlyContinue
    return $true
}

# ─── DNS Configuration ───────────────────────────────────────────────────────

function Set-DnsForwarders {
    param([string]$Server, [string[]]$Forwarders)
    Write-DnsLog "Configuring DNS forwarders on $Server..."

    try {
        $current = Get-DnsServerForwarder -ComputerName $Server | Select-Object -ExpandProperty IPAddress
        Write-DnsLog "Current forwarders: $($current -join ', ')"

        if (-not $ValidateOnly) {
            Set-DnsServerForwarder -ComputerName $Server -IPAddress $Forwarders
            Write-DnsLog "DNS forwarders set: $($Forwarders -join ', ')" "SUCCESS"
            $script:ConfigChanges += "DNS forwarders updated: $($Forwarders -join ', ')"
        }

        $script:ValidationResults += [PSCustomObject]@{
            Check   = "DNS Forwarders"
            Status  = "Configured"
            Details = $Forwarders -join ", "
        }
    } catch {
        Write-DnsLog "Failed to set DNS forwarders: $_" "WARN"
        $script:ValidationResults += [PSCustomObject]@{
            Check   = "DNS Forwarders"
            Status  = "Error"
            Details = $_.Exception.Message
        }
    }
}

function New-DnsConditionalForwarder {
    param([string]$Server, [string]$ZoneName, [string[]]$MasterServers)
    Write-DnsLog "Adding conditional forwarder for $ZoneName → $($MasterServers -join ', ')..."

    try {
        $existing = Get-DnsServerZone -ComputerName $Server -Name $ZoneName -ErrorAction SilentlyContinue
        if ($existing) {
            Write-DnsLog "Conditional forwarder for $ZoneName already exists." "WARN"
            return
        }

        if (-not $ValidateOnly) {
            Add-DnsServerConditionalForwarderZone -ComputerName $Server `
                -Name $ZoneName -MasterServers $MasterServers -ReplicationScope "Forest"
            Write-DnsLog "Conditional forwarder added: $ZoneName" "SUCCESS"
        }

        $script:ValidationResults += [PSCustomObject]@{
            Check   = "Conditional Forwarder: $ZoneName"
            Status  = "Added"
            Details = $MasterServers -join ", "
        }
    } catch {
        Write-DnsLog "Failed to add conditional forwarder for ${ZoneName}: $_" "WARN"
    }
}

function New-DnsReverseLookupZone {
    param([string]$Server, [string]$NetworkID)
    $parts = $NetworkID -split '\.'
    $reverseName = "$($parts[2]).$($parts[1]).$($parts[0]).in-addr.arpa"
    Write-DnsLog "Creating reverse lookup zone: $reverseName..."

    try {
        $existing = Get-DnsServerZone -ComputerName $Server -Name $reverseName -ErrorAction SilentlyContinue
        if ($existing) {
            Write-DnsLog "Reverse zone $reverseName already exists." "WARN"
            return
        }

        if (-not $ValidateOnly) {
            Add-DnsServerPrimaryZone -ComputerName $Server `
                -NetworkID ($NetworkID -replace '/\d+$', '') `
                -ReplicationScope "Forest"
            Write-DnsLog "Reverse lookup zone created: $reverseName" "SUCCESS"
        }

        $script:ValidationResults += [PSCustomObject]@{
            Check   = "Reverse Lookup Zone"
            Status  = "Created"
            Details = $reverseName
        }
    } catch {
        Write-DnsLog "Failed to create reverse zone: $_" "WARN"
    }
}

function Test-DnsResolution {
    param([string]$Server, [string]$Domain)
    Write-DnsLog "Validating DNS resolution for $Domain..."

    $testHosts = @(
        "_ldap._tcp.$Domain",
        "_kerberos._tcp.$Domain",
        $Domain
    )

    foreach ($host in $testHosts) {
        try {
            $result = Resolve-DnsName -Name $host -Server $Server -ErrorAction Stop
            Write-DnsLog "DNS resolved: $host → $($result[0].IPAddress)" "SUCCESS"
            $script:ValidationResults += [PSCustomObject]@{
                Check   = "DNS Resolution: $host"
                Status  = "Pass"
                Details = $result[0].IPAddress
            }
        } catch {
            Write-DnsLog "DNS resolution FAILED for ${host}: $_" "WARN"
            $script:ValidationResults += [PSCustomObject]@{
                Check   = "DNS Resolution: $host"
                Status  = "Fail"
                Details = $_.Exception.Message
            }
        }
    }
}

# ─── DHCP Configuration ──────────────────────────────────────────────────────

function Get-DhcpScopeInfo {
    param([string]$Server)
    Write-DnsLog "Enumerating DHCP scopes on $Server..."

    try {
        $scopes = Get-DhcpServerv4Scope -ComputerName $Server
        foreach ($scope in $scopes) {
            Write-DnsLog "Scope: $($scope.ScopeId) | Range: $($scope.StartRange)-$($scope.EndRange) | State: $($scope.State)" "SUCCESS"
            $script:ValidationResults += [PSCustomObject]@{
                Check   = "DHCP Scope: $($scope.ScopeId)"
                Status  = $scope.State
                Details = "$($scope.StartRange) - $($scope.EndRange) | Lease: $($scope.LeaseDuration)"
            }
        }
        return $scopes
    } catch {
        Write-DnsLog "Failed to enumerate DHCP scopes: $_" "WARN"
        return @()
    }
}

function Set-DhcpDnsUpdateOptions {
    param([string]$Server)
    Write-DnsLog "Configuring DHCP DNS dynamic update settings..."

    try {
        if (-not $ValidateOnly) {
            Set-DhcpServerv4DnsSetting -ComputerName $Server `
                -DynamicUpdates "Always" `
                -DeleteDnsRROnLeaseExpiry $true `
                -UpdateDnsRRForOlderClients $true
            Write-DnsLog "DHCP DNS update options configured." "SUCCESS"
        }

        $script:ValidationResults += [PSCustomObject]@{
            Check   = "DHCP DNS Integration"
            Status  = "Configured"
            Details = "DynamicUpdates=Always, DeleteOnExpiry=True"
        }
    } catch {
        Write-DnsLog "Failed to configure DHCP DNS settings: $_" "WARN"
    }
}

function Set-DhcpScopeOptions {
    param([string]$Server, [string]$ScopeId, [string]$DnsServerIP, [string]$RouterIP, [string]$Domain)
    Write-DnsLog "Setting DHCP scope options for $ScopeId..."

    try {
        if (-not $ValidateOnly) {
            Set-DhcpServerv4OptionValue -ComputerName $Server -ScopeId $ScopeId `
                -DnsServer $DnsServerIP `
                -Router $RouterIP `
                -DnsDomain $Domain
            Write-DnsLog "DHCP scope $ScopeId options updated." "SUCCESS"
        }

        $script:ValidationResults += [PSCustomObject]@{
            Check   = "DHCP Scope Options: $ScopeId"
            Status  = "Configured"
            Details = "DNS=$DnsServerIP, Router=$RouterIP, Domain=$Domain"
        }
    } catch {
        Write-DnsLog "Failed to set DHCP scope options: $_" "WARN"
    }
}

function Validate-DhcpLeaseHealth {
    param([string]$Server)
    Write-DnsLog "Checking DHCP lease health..."

    try {
        $scopes = Get-DhcpServerv4Scope -ComputerName $Server
        foreach ($scope in $scopes) {
            $stats = Get-DhcpServerv4ScopeStatistics -ComputerName $Server -ScopeId $scope.ScopeId
            $utilizationPct = if ($stats.TotalAddresses -gt 0) {
                [math]::Round(($stats.InUse / $stats.TotalAddresses) * 100, 1)
            } else { 0 }

            $status = if ($utilizationPct -gt 90) { "WARN" } else { "SUCCESS" }
            Write-DnsLog "Scope $($scope.ScopeId): $($stats.InUse)/$($stats.TotalAddresses) IPs used ($utilizationPct%)" $status

            $script:ValidationResults += [PSCustomObject]@{
                Check   = "DHCP Utilisation: $($scope.ScopeId)"
                Status  = if ($utilizationPct -gt 90) { "High" } else { "Healthy" }
                Details = "$utilizationPct% utilised ($($stats.InUse)/$($stats.TotalAddresses))"
            }
        }
    } catch {
        Write-DnsLog "Failed to check DHCP lease health: $_" "WARN"
    }
}

# ─── Report ──────────────────────────────────────────────────────────────────

function Export-ValidationReport {
    param([string]$Path)
    $dir = Split-Path $Path -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }

    $report = @{
        GeneratedAt     = Get-Date -Format "o"
        DnsServer       = $DnsServer
        DhcpServer      = $DhcpServer
        Domain          = $DomainName
        ValidationOnly  = $ValidateOnly
        Results         = $script:ValidationResults
        ConfigChanges   = $script:ConfigChanges
        Summary = @{
            TotalChecks = $script:ValidationResults.Count
            Passed      = ($script:ValidationResults | Where-Object { $_.Status -in @("Pass","Configured","Added","Created","Active","Healthy","Migrated","SUCCESS") }).Count
            Warnings    = ($script:ValidationResults | Where-Object { $_.Status -in @("WARN","High","Error","Fail") }).Count
        }
    }

    $report | ConvertTo-Json -Depth 10 | Out-File -FilePath $Path -Encoding UTF8
    Write-DnsLog "Validation report saved: $Path" "SUCCESS"

    Write-Host "`n=== DNS/DHCP Validation Summary ===" -ForegroundColor White
    Write-Host "Total Checks : $($report.Summary.TotalChecks)" -ForegroundColor Cyan
    Write-Host "Passed       : $($report.Summary.Passed)" -ForegroundColor Green
    Write-Host "Warnings     : $($report.Summary.Warnings)" -ForegroundColor Yellow
}

# ─── Main ────────────────────────────────────────────────────────────────────

try {
    Write-DnsLog "Starting DNS/DHCP Configuration & Validation"
    Write-DnsLog "Mode: $(if($ValidateOnly){'Validate Only'}else{'Configure + Validate'})"

    $dnsAvailable  = Test-DnsModuleAvailable
    $dhcpAvailable = Test-DhcpModuleAvailable

    if ($dnsAvailable -and $DnsServer) {
        Set-DnsForwarders -Server $DnsServer -Forwarders $DnsForwarders
        New-DnsConditionalForwarder -Server $DnsServer -ZoneName "legacy.local" -MasterServers @($DnsServer)
        New-DnsReverseLookupZone -Server $DnsServer -NetworkID $NetworkID
        Test-DnsResolution -Server $DnsServer -Domain $DomainName
    }

    if ($dhcpAvailable -and $DhcpServer) {
        $scopes = Get-DhcpScopeInfo -Server $DhcpServer
        Set-DhcpDnsUpdateOptions -Server $DhcpServer
        foreach ($scope in $scopes) {
            Set-DhcpScopeOptions -Server $DhcpServer -ScopeId $scope.ScopeId `
                -DnsServerIP $DnsServer -RouterIP ($scope.StartRange -replace '\.\d+$', '.1') `
                -Domain $DomainName
        }
        Validate-DhcpLeaseHealth -Server $DhcpServer
    }

    Export-ValidationReport -Path $ReportPath
    Write-DnsLog "DNS/DHCP configuration complete." "SUCCESS"

} catch {
    Write-DnsLog "Critical error: $_" "ERROR"
    Export-ValidationReport -Path $ReportPath
    exit 1
}
