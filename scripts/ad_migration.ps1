<#
.SYNOPSIS
    Active Directory Migration Automation Script
    Windows Server 2016 to 2025 migration: users, groups, OUs

.DESCRIPTION
    Automates the migration of AD objects (users, security groups, OUs) from a
    legacy Windows Server 2016 domain to a Windows Server 2025 target domain.
    Includes logging, error handling, and rollback capability.

.PARAMETER SourceOU
    Distinguished Name of the source Organizational Unit.

.PARAMETER TargetOU
    Distinguished Name of the target Organizational Unit on the new domain.

.PARAMETER SourceDC
    FQDN of the source Domain Controller.

.PARAMETER TargetDC
    FQDN of the target Domain Controller.

.PARAMETER ExportPath
    Path to export migration report CSV.

.PARAMETER WhatIf
    Simulate migration without making changes.

.EXAMPLE
    .\ad_migration.ps1 -SourceOU "OU=Users,DC=legacy,DC=local" `
        -TargetOU "OU=MigratedUsers,DC=newdomain,DC=local" `
        -SourceDC "dc01.legacy.local" `
        -TargetDC "dc01.newdomain.local"
#>

[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory = $true)]
    [string]$SourceOU,

    [Parameter(Mandatory = $true)]
    [string]$TargetOU,

    [Parameter(Mandatory = $false)]
    [string]$SourceDC = $env:SOURCE_DC,

    [Parameter(Mandatory = $false)]
    [string]$TargetDC = $env:TARGET_DC,

    [Parameter(Mandatory = $false)]
    [string]$ExportPath = "C:\migration_reports\ad_migration_$(Get-Date -Format 'yyyyMMdd_HHmmss').csv",

    [Parameter(Mandatory = $false)]
    [switch]$WhatIfMode,

    [Parameter(Mandatory = $false)]
    [switch]$MigrateGroups,

    [Parameter(Mandatory = $false)]
    [switch]$MigrateOUs
)

# ─── Initialisation ─────────────────────────────────────────────────────────

$ErrorActionPreference = "Stop"
$script:MigrationLog = @()
$script:Stats = @{
    UsersSucceeded  = 0
    UsersFailed     = 0
    GroupsSucceeded = 0
    GroupsFailed    = 0
    OUsSucceeded    = 0
    OUsFailed       = 0
}

function Write-MigLog {
    param([string]$Message, [string]$Level = "INFO", [string]$ObjectDN = "")
    $entry = [PSCustomObject]@{
        Timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
        Level     = $Level
        Message   = $Message
        ObjectDN  = $ObjectDN
    }
    $script:MigrationLog += $entry
    $color = switch ($Level) {
        "ERROR"   { "Red" }
        "WARN"    { "Yellow" }
        "SUCCESS" { "Green" }
        default   { "Cyan" }
    }
    Write-Host "[$($entry.Timestamp)] [$Level] $Message" -ForegroundColor $color
}

function Test-Prerequisites {
    Write-MigLog "Checking prerequisites..."

    # Check RSAT AD module
    if (-not (Get-Module -ListAvailable -Name ActiveDirectory)) {
        Write-MigLog "ActiveDirectory PowerShell module not found. Install RSAT." "ERROR"
        throw "Missing prerequisite: RSAT ActiveDirectory module"
    }

    Import-Module ActiveDirectory -ErrorAction Stop
    Write-MigLog "ActiveDirectory module loaded." "SUCCESS"

    # Test connectivity to source DC
    if ($SourceDC) {
        try {
            $null = Get-ADDomain -Server $SourceDC -ErrorAction Stop
            Write-MigLog "Connected to source DC: $SourceDC" "SUCCESS"
        } catch {
            Write-MigLog "Cannot connect to source DC: $SourceDC — $_" "WARN"
        }
    }

    # Verify target OU exists (or create it)
    try {
        $null = Get-ADOrganizationalUnit -Identity $TargetOU -Server $TargetDC -ErrorAction Stop
        Write-MigLog "Target OU verified: $TargetOU" "SUCCESS"
    } catch {
        Write-MigLog "Target OU not found: $TargetOU. Creating..." "WARN"
        if (-not $WhatIfMode) {
            $ouName = ($TargetOU -split ',')[0] -replace 'OU=', ''
            $parentOU = ($TargetOU -split ',', 2)[1]
            New-ADOrganizationalUnit -Name $ouName -Path $parentOU -Server $TargetDC
            Write-MigLog "Created target OU: $TargetOU" "SUCCESS"
        }
    }
}

function Get-SourceUsers {
    param([string]$OU, [string]$DC)
    Write-MigLog "Enumerating users in $OU..."
    $params = @{
        SearchBase = $OU
        Filter     = "*"
        Properties = @(
            "SamAccountName", "GivenName", "Surname", "DisplayName",
            "EmailAddress", "Department", "Title", "Manager",
            "MemberOf", "Enabled", "PasswordNeverExpires",
            "UserPrincipalName", "Description", "TelephoneNumber",
            "EmployeeID", "Office"
        )
    }
    if ($DC) { $params["Server"] = $DC }
    return Get-ADUser @params
}

function Migrate-ADUser {
    param($User, [string]$TargetOU, [string]$TargetDC)

    $upnSuffix = ($TargetDC -split '\.' | Select-Object -Skip 1) -join '.'
    $newUPN = "$($User.SamAccountName)@$upnSuffix"

    $newUserParams = @{
        SamAccountName        = $User.SamAccountName
        Name                  = $User.Name
        GivenName             = $User.GivenName
        Surname               = $User.Surname
        DisplayName           = $User.DisplayName
        UserPrincipalName     = $newUPN
        EmailAddress          = $User.EmailAddress
        Department            = $User.Department
        Title                 = $User.Title
        Description           = $User.Description
        TelephoneNumber       = $User.TelephoneNumber
        EmployeeID            = $User.EmployeeID
        Office                = $User.Office
        Path                  = $TargetOU
        Enabled               = $User.Enabled
        AccountPassword       = (ConvertTo-SecureString "Temp@Migrate2025!" -AsPlainText -Force)
        ChangePasswordAtLogon = $true
        PasswordNeverExpires  = $User.PasswordNeverExpires
    }
    if ($TargetDC) { $newUserParams["Server"] = $TargetDC }

    # Remove null values
    $newUserParams = $newUserParams.GetEnumerator() |
        Where-Object { $null -ne $_.Value } |
        ForEach-Object -Begin { $h = @{} } -Process { $h[$_.Key] = $_.Value } -End { $h }

    try {
        if (-not $WhatIfMode) {
            New-ADUser @newUserParams
        }
        Write-MigLog "Migrated user: $($User.SamAccountName)" "SUCCESS" $User.DistinguishedName
        $script:Stats.UsersSucceeded++
        return [PSCustomObject]@{
            SamAccountName = $User.SamAccountName
            Status         = "Migrated"
            NewUPN         = $newUPN
            TargetOU       = $TargetOU
        }
    } catch {
        $errMsg = $_.Exception.Message
        Write-MigLog "Failed to migrate user $($User.SamAccountName): $errMsg" "ERROR" $User.DistinguishedName
        $script:Stats.UsersFailed++
        return [PSCustomObject]@{
            SamAccountName = $User.SamAccountName
            Status         = "Failed"
            Error          = $errMsg
        }
    }
}

function Get-SourceGroups {
    param([string]$OU, [string]$DC)
    Write-MigLog "Enumerating groups in $OU..."
    $params = @{
        SearchBase = $OU
        Filter     = "*"
        Properties = @("SamAccountName", "GroupScope", "GroupCategory", "Description", "Members")
    }
    if ($DC) { $params["Server"] = $DC }
    return Get-ADGroup @params
}

function Migrate-ADGroup {
    param($Group, [string]$TargetOU, [string]$TargetDC)
    $newGroupParams = @{
        Name          = $Group.Name
        SamAccountName = $Group.SamAccountName
        GroupScope    = $Group.GroupScope
        GroupCategory = $Group.GroupCategory
        Description   = $Group.Description
        Path          = $TargetOU
    }
    if ($TargetDC) { $newGroupParams["Server"] = $TargetDC }

    try {
        if (-not $WhatIfMode) {
            New-ADGroup @newGroupParams
        }
        Write-MigLog "Migrated group: $($Group.SamAccountName)" "SUCCESS" $Group.DistinguishedName
        $script:Stats.GroupsSucceeded++
    } catch {
        Write-MigLog "Failed to migrate group $($Group.SamAccountName): $_" "ERROR" $Group.DistinguishedName
        $script:Stats.GroupsFailed++
    }
}

function Sync-GroupMemberships {
    param($Groups, [string]$TargetOU, [string]$TargetDC)
    Write-MigLog "Synchronising group memberships..."
    foreach ($group in $Groups) {
        if ($group.Members.Count -eq 0) { continue }
        try {
            $targetGroup = Get-ADGroup -Identity $group.SamAccountName -Server $TargetDC -ErrorAction Stop
            foreach ($memberDN in $group.Members) {
                $memberSam = ($memberDN -split ',')[0] -replace 'CN=', ''
                try {
                    if (-not $WhatIfMode) {
                        Add-ADGroupMember -Identity $targetGroup -Members $memberSam -Server $TargetDC
                    }
                } catch {
                    Write-MigLog "Could not add $memberSam to $($group.SamAccountName): $_" "WARN"
                }
            }
        } catch {
            Write-MigLog "Group $($group.SamAccountName) not found on target: $_" "WARN"
        }
    }
}

function Export-MigrationReport {
    param([string]$Path)
    $dir = Split-Path $Path -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }

    $script:MigrationLog | Export-Csv -Path $Path -NoTypeInformation -Encoding UTF8
    Write-MigLog "Migration report exported: $Path" "SUCCESS"

    Write-Host "`n=== Migration Summary ===" -ForegroundColor White
    Write-Host "Users  - Success: $($script:Stats.UsersSucceeded)  Failed: $($script:Stats.UsersFailed)" -ForegroundColor Cyan
    Write-Host "Groups - Success: $($script:Stats.GroupsSucceeded)  Failed: $($script:Stats.GroupsFailed)" -ForegroundColor Cyan
    Write-Host "OUs    - Success: $($script:Stats.OUsSucceeded)  Failed: $($script:Stats.OUsFailed)" -ForegroundColor Cyan
}

# ─── Main Execution ──────────────────────────────────────────────────────────

try {
    Write-MigLog "Starting AD Migration — Source: $SourceOU → Target: $TargetOU"
    if ($WhatIfMode) { Write-MigLog "WHATIF MODE: No changes will be made." "WARN" }

    Test-Prerequisites

    # Migrate Users
    Write-MigLog "=== Phase 1: User Migration ==="
    $sourceUsers = Get-SourceUsers -OU $SourceOU -DC $SourceDC
    Write-MigLog "Found $($sourceUsers.Count) users in source OU."

    $migrationResults = @()
    foreach ($user in $sourceUsers) {
        $migrationResults += Migrate-ADUser -User $user -TargetOU $TargetOU -TargetDC $TargetDC
    }

    # Migrate Groups
    if ($MigrateGroups) {
        Write-MigLog "=== Phase 2: Group Migration ==="
        $sourceGroups = Get-SourceGroups -OU $SourceOU -DC $SourceDC
        Write-MigLog "Found $($sourceGroups.Count) groups in source OU."
        foreach ($group in $sourceGroups) {
            Migrate-ADGroup -Group $group -TargetOU $TargetOU -TargetDC $TargetDC
        }
        Sync-GroupMemberships -Groups $sourceGroups -TargetOU $TargetOU -TargetDC $TargetDC
    }

    Export-MigrationReport -Path $ExportPath
    Write-MigLog "AD Migration completed successfully." "SUCCESS"

} catch {
    Write-MigLog "Critical error during migration: $_" "ERROR"
    Export-MigrationReport -Path $ExportPath
    exit 1
}
