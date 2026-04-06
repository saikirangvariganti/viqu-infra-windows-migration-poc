<#
.SYNOPSIS
    VM Lifecycle Management — VMware vSphere & Microsoft Hyper-V

.DESCRIPTION
    Provides unified VM lifecycle operations (create, snapshot, clone,
    migrate, decommission) across VMware vSphere and Hyper-V platforms.
    Designed for Windows Server 2016/2025 migration scenarios.

.PARAMETER Action
    Operation to perform: Provision | Snapshot | Rollback | Clone | Migrate | Decommission | Status

.PARAMETER Platform
    Virtualisation platform: VMware | HyperV

.PARAMETER VMName
    Target VM name.

.PARAMETER SnapshotName
    Snapshot name (for Snapshot/Rollback actions).

.PARAMETER TemplateName
    Template VM name (for Clone/Provision actions).

.PARAMETER TargetHost
    Destination host (for Migrate action).

.EXAMPLE
    # Create snapshot
    .\vm_lifecycle.ps1 -Action Snapshot -Platform VMware -VMName "SERVER-001" `
        -SnapshotName "PreMigration-20250401"

    # Rollback to snapshot
    .\vm_lifecycle.ps1 -Action Rollback -Platform VMware -VMName "SERVER-001" `
        -SnapshotName "PreMigration-20250401"

    # Provision from template
    .\vm_lifecycle.ps1 -Action Provision -Platform HyperV -VMName "SERVER-NEW-001" `
        -TemplateName "WS2025-Template" -CPUCount 4 -MemoryGB 8 -DiskGB 100
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("Provision", "Snapshot", "Rollback", "Clone", "Migrate", "Decommission", "Status", "ListSnapshots")]
    [string]$Action,

    [Parameter(Mandatory = $false)]
    [ValidateSet("VMware", "HyperV")]
    [string]$Platform = "VMware",

    [Parameter(Mandatory = $true)]
    [string]$VMName,

    [Parameter(Mandatory = $false)]
    [string]$SnapshotName,

    [Parameter(Mandatory = $false)]
    [string]$TemplateName,

    [Parameter(Mandatory = $false)]
    [string]$TargetHost,

    [Parameter(Mandatory = $false)]
    [string]$DatastoreName,

    [Parameter(Mandatory = $false)]
    [string]$NetworkName = "VM Network",

    [Parameter(Mandatory = $false)]
    [int]$CPUCount = 4,

    [Parameter(Mandatory = $false)]
    [int]$MemoryGB = 8,

    [Parameter(Mandatory = $false)]
    [int]$DiskGB = 80,

    [Parameter(Mandatory = $false)]
    [string]$VCenterServer = $env:VCENTER_SERVER,

    [Parameter(Mandatory = $false)]
    [string]$HyperVHost = $env:HYPERV_HOST,

    [Parameter(Mandatory = $false)]
    [string]$LogPath = "C:\migration_reports\vm_lifecycle_$(Get-Date -Format 'yyyyMMdd').log"
)

$ErrorActionPreference = "Stop"

function Write-VmLog {
    param([string]$Message, [string]$Level = "INFO")
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $color = switch ($Level) { "ERROR" { "Red" } "WARN" { "Yellow" } "SUCCESS" { "Green" } default { "Cyan" } }
    $line = "[$ts][$Level][$Platform][$VMName] $Message"
    Write-Host $line -ForegroundColor $color
    $line | Out-File -FilePath $LogPath -Append -Encoding UTF8
}

function Ensure-LogDir {
    $dir = Split-Path $LogPath -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
}

# ─── VMware Operations ───────────────────────────────────────────────────────

function Connect-VCenter {
    if (-not $VCenterServer) {
        Write-VmLog "VCENTER_SERVER not set. Using local/mock mode." "WARN"
        return $false
    }
    try {
        Import-Module VMware.PowerCLI -ErrorAction Stop
        Set-PowerCLIConfiguration -InvalidCertificateAction Ignore -Confirm:$false | Out-Null
        Connect-VIServer -Server $VCenterServer -ErrorAction Stop | Out-Null
        Write-VmLog "Connected to vCenter: $VCenterServer" "SUCCESS"
        return $true
    } catch {
        Write-VmLog "Cannot connect to vCenter: $_" "WARN"
        return $false
    }
}

function Get-VMwareVMStatus {
    $vm = Get-VM -Name $VMName -ErrorAction Stop
    [PSCustomObject]@{
        Name          = $vm.Name
        PowerState    = $vm.PowerState
        NumCPU        = $vm.NumCpu
        MemoryGB      = [math]::Round($vm.MemoryGB, 1)
        DiskGB        = [math]::Round(($vm.HardDisks | Measure-Object -Property CapacityGB -Sum).Sum, 1)
        Host          = $vm.VMHost.Name
        Folder        = $vm.Folder.Name
        ToolsStatus   = $vm.ExtensionData.Guest.ToolsStatus
        GuestOS       = $vm.Guest.OSFullName
        Snapshots     = (Get-Snapshot -VM $vm).Count
    }
}

function New-VMwareSnapshot {
    param([string]$Description = "Migration checkpoint")
    $vm = Get-VM -Name $VMName -ErrorAction Stop
    $snap = New-Snapshot -VM $vm -Name $SnapshotName -Description $Description -Memory:$false -Quiesce:$true
    Write-VmLog "Snapshot created: $($snap.Name) on $VMName" "SUCCESS"
    return $snap
}

function Restore-VMwareSnapshot {
    $vm = Get-VM -Name $VMName -ErrorAction Stop
    $snap = Get-Snapshot -VM $vm -Name $SnapshotName -ErrorAction Stop
    Write-VmLog "Rolling back $VMName to snapshot: $SnapshotName..."
    Set-VM -VM $vm -Snapshot $snap -Confirm:$false
    Write-VmLog "Rollback complete: $VMName → $SnapshotName" "SUCCESS"
}

function Get-VMwareSnapshots {
    $vm = Get-VM -Name $VMName -ErrorAction Stop
    $snaps = Get-Snapshot -VM $vm
    foreach ($s in $snaps) {
        Write-VmLog "Snapshot: $($s.Name) | Created: $($s.Created) | Description: $($s.Description)"
    }
    return $snaps
}

function New-VMwareFromTemplate {
    $template = Get-Template -Name $TemplateName -ErrorAction Stop
    $ds = if ($DatastoreName) { Get-Datastore -Name $DatastoreName } else { Get-Datastore | Sort-Object FreeSpaceGB -Descending | Select-Object -First 1 }
    $host = if ($TargetHost) { Get-VMHost -Name $TargetHost } else { Get-VMHost | Where-Object { $_.State -eq "Connected" } | Select-Object -First 1 }

    Write-VmLog "Provisioning $VMName from template $TemplateName on $($host.Name)..."
    $vm = New-VM -Name $VMName -Template $template -Datastore $ds -VMHost $host
    Get-VM -Name $VMName | Set-VM -NumCpu $CPUCount -MemoryGB $MemoryGB -Confirm:$false

    Write-VmLog "VM provisioned: $VMName | CPU=$CPUCount | RAM=${MemoryGB}GB" "SUCCESS"
    return $vm
}

function Move-VMwareVM {
    $vm = Get-VM -Name $VMName -ErrorAction Stop
    $destHost = Get-VMHost -Name $TargetHost -ErrorAction Stop
    Write-VmLog "Migrating $VMName → $TargetHost (vMotion)..."
    Move-VM -VM $vm -Destination $destHost -Confirm:$false
    Write-VmLog "vMotion complete: $VMName → $TargetHost" "SUCCESS"
}

function Remove-VMwareVM {
    $vm = Get-VM -Name $VMName -ErrorAction Stop
    if ($vm.PowerState -eq "PoweredOn") {
        Write-VmLog "Stopping $VMName before decommission..."
        Stop-VM -VM $vm -Confirm:$false
        Start-Sleep -Seconds 10
    }
    Write-VmLog "Removing VM: $VMName..."
    Remove-VM -VM $vm -DeletePermanently -Confirm:$false
    Write-VmLog "VM decommissioned: $VMName" "SUCCESS"
}

# ─── Hyper-V Operations ──────────────────────────────────────────────────────

function Get-HyperVVMStatus {
    $params = if ($HyperVHost) { @{ComputerName = $HyperVHost} } else { @{} }
    $vm = Get-VM -Name $VMName @params -ErrorAction Stop
    [PSCustomObject]@{
        Name       = $vm.Name
        State      = $vm.State
        Generation = $vm.Generation
        CPUUsage   = $vm.CPUUsage
        MemoryGB   = [math]::Round($vm.MemoryAssigned / 1GB, 1)
        UptimeHrs  = [math]::Round($vm.Uptime.TotalHours, 1)
        Host       = if ($HyperVHost) { $HyperVHost } else { $env:COMPUTERNAME }
        Snapshots  = (Get-VMSnapshot -VMName $VMName @params).Count
    }
}

function New-HyperVSnapshot {
    $params = if ($HyperVHost) { @{ComputerName = $HyperVHost} } else { @{} }
    $snap = Checkpoint-VM -Name $VMName -SnapshotName $SnapshotName @params
    Write-VmLog "Hyper-V checkpoint created: $SnapshotName on $VMName" "SUCCESS"
    return $snap
}

function Restore-HyperVSnapshot {
    $params = if ($HyperVHost) { @{ComputerName = $HyperVHost} } else { @{} }
    $snap = Get-VMSnapshot -VMName $VMName -Name $SnapshotName @params -ErrorAction Stop
    Restore-VMSnapshot -VMSnapshot $snap -Confirm:$false
    Write-VmLog "Hyper-V rollback complete: $VMName → $SnapshotName" "SUCCESS"
}

function Get-HyperVSnapshots {
    $params = if ($HyperVHost) { @{ComputerName = $HyperVHost} } else { @{} }
    $snaps = Get-VMSnapshot -VMName $VMName @params
    foreach ($s in $snaps) {
        Write-VmLog "Checkpoint: $($s.Name) | Created: $($s.CreationTime) | Type: $($s.SnapshotType)"
    }
    return $snaps
}

function New-HyperVFromTemplate {
    $params = if ($HyperVHost) { @{ComputerName = $HyperVHost} } else { @{} }
    Write-VmLog "Creating Hyper-V VM $VMName from VHDX template..."
    New-VM -Name $VMName -Generation 2 `
        -MemoryStartupBytes ([int64]($MemoryGB) * 1GB) `
        -SwitchName $NetworkName @params

    Set-VM -Name $VMName -ProcessorCount $CPUCount @params
    Write-VmLog "Hyper-V VM created: $VMName | CPU=$CPUCount | RAM=${MemoryGB}GB" "SUCCESS"
}

function Remove-HyperVVM {
    $params = if ($HyperVHost) { @{ComputerName = $HyperVHost} } else { @{} }
    $vm = Get-VM -Name $VMName @params -ErrorAction Stop
    if ($vm.State -ne "Off") {
        Write-VmLog "Stopping $VMName..."
        Stop-VM -Name $VMName -Force @params
    }
    Remove-VM -Name $VMName -Force @params
    Write-VmLog "Hyper-V VM removed: $VMName" "SUCCESS"
}

# ─── Dispatcher ─────────────────────────────────────────────────────────────

try {
    Ensure-LogDir
    Write-VmLog "=== VM Lifecycle: $Action on $VMName ($Platform) ==="

    if ($Platform -eq "VMware") {
        $connected = Connect-VCenter
        switch ($Action) {
            "Status"        { Get-VMwareVMStatus | Format-List }
            "Snapshot"      { New-VMwareSnapshot }
            "Rollback"      { Restore-VMwareSnapshot }
            "ListSnapshots" { Get-VMwareSnapshots | Format-Table Name, Created, Description -AutoSize }
            "Provision"     { New-VMwareFromTemplate }
            "Clone"         { New-VMwareFromTemplate }
            "Migrate"       { Move-VMwareVM }
            "Decommission"  { Remove-VMwareVM }
        }
        if ($connected) { Disconnect-VIServer -Server * -Confirm:$false }
    }
    elseif ($Platform -eq "HyperV") {
        Import-Module Hyper-V -ErrorAction Stop
        switch ($Action) {
            "Status"        { Get-HyperVVMStatus | Format-List }
            "Snapshot"      { New-HyperVSnapshot }
            "Rollback"      { Restore-HyperVSnapshot }
            "ListSnapshots" { Get-HyperVSnapshots | Format-Table Name, CreationTime, SnapshotType -AutoSize }
            "Provision"     { New-HyperVFromTemplate }
            "Decommission"  { Remove-HyperVVM }
        }
    }

    Write-VmLog "Action '$Action' completed successfully." "SUCCESS"

} catch {
    Write-VmLog "Error during '$Action': $_" "ERROR"
    exit 1
}
