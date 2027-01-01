<#
.SYNOPSIS
    Audits Windows edition across servers and desktops, and flags desktops not running Enterprise.

.DESCRIPTION
    Queries Windows devices via CIM to return OS edition, version, and build number.
    Supports two input modes: a flat text file of computer names, or a live Active Directory query.
    Results are exported to CSV and displayed in the console.
    Servers and desktops are summarized separately, so a server running Standard or
    Datacenter is never counted as a desktop that is missing Enterprise.

    Companion script for the blog post:
    "The quiet licensing drift nobody notices until it matters"
    https://wrongroadsworthtaking.com

.PARAMETER Mode
    Required. Specifies the source of target computers.
    "List" reads from a text file. "AD" queries Active Directory.

.PARAMETER ComputerListPath
    Path to the text file containing computer names, one per line.
    Only used when Mode is "List". Defaults to .\computers.txt.

.PARAMETER ADNameFilter
    Wildcard filter applied to computer names when querying Active Directory.
    Only used when Mode is "AD". Defaults to "*" (all Windows computers).

.PARAMETER OutputPath
    Path for the exported CSV results file.
    Defaults to .\Windows11EnterpriseAudit.csv.

.EXAMPLE
    .\Get-WindowsEditionAudit.ps1 -Mode List -ComputerListPath .\computers.txt

.EXAMPLE
    .\Get-WindowsEditionAudit.ps1 -Mode AD

.EXAMPLE
    .\Get-WindowsEditionAudit.ps1 -Mode AD -ADNameFilter "VM-*"

.NOTES
    Author:  Shannon Eldridge-Kuehn
    Date:    2026-05-25
    Version: 1.0

    Requirements:
    - PowerShell 5.1 or later
    - WinRM enabled on target machines for remote CIM queries
    - ActiveDirectory module required when using -Mode AD
    - Appropriate permissions to query remote systems

    Unreachable machines are included in output with Reachable = $false
    so you have a complete picture of what was attempted vs. what responded.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("List", "AD")]
    [string]$Mode,

    [string]$ComputerListPath = ".\computers.txt",

    [string]$ADNameFilter = "*",

    [string]$OutputPath = ".\Windows11EnterpriseAudit.csv"
)

function Get-TargetComputers {
    param(
        [string]$Mode,
        [string]$ComputerListPath,
        [string]$ADNameFilter
    )

    if ($Mode -eq "List") {
        if (-not (Test-Path $ComputerListPath)) {
            throw "Computer list file not found: $ComputerListPath"
        }

        return Get-Content $ComputerListPath | Where-Object { $_ -and $_.Trim() -ne "" }
    }

    if ($Mode -eq "AD") {
        Import-Module ActiveDirectory -ErrorAction Stop

        return Get-ADComputer -Filter "Name -like '$ADNameFilter' -and OperatingSystem -like '*Windows*'" `
            -Properties OperatingSystem |
            Select-Object -ExpandProperty Name
    }
}

Write-Host "Windows Edition Audit" -ForegroundColor Cyan
Write-Host "Author: Shannon Eldridge-Kuehn | Date: 2026-05-25" -ForegroundColor DarkGray
Write-Host "Mode: $Mode`n" -ForegroundColor DarkGray

$computers = @(Get-TargetComputers -Mode $Mode -ComputerListPath $ComputerListPath -ADNameFilter $ADNameFilter)

Write-Host "Found $($computers.Count) target computer(s). Querying..." -ForegroundColor Yellow

$results = foreach ($computer in $computers) {
    try {
        $os = Get-CimInstance -ClassName Win32_OperatingSystem -ComputerName $computer -ErrorAction Stop

        [pscustomobject]@{
            ComputerName = $computer
            # Goes by name, because Windows 11 multi-session reports a server ProductType
            DeviceType   = if ($os.Caption -like "*Server*") { "Server" } else { "Desktop" }
            OSName       = $os.Caption
            Version      = $os.Version
            BuildNumber  = $os.BuildNumber
            SourceMode   = $Mode
            Reachable    = $true
        }
    }
    catch {
        Write-Warning "Could not reach $computer : $_"

        [pscustomobject]@{
            ComputerName = $computer
            DeviceType   = "Unknown"
            OSName       = "Unreachable or access denied"
            Version      = $null
            BuildNumber  = $null
            SourceMode   = $Mode
            Reachable    = $false
        }
    }
}

$results | Sort-Object ComputerName | Export-Csv $OutputPath -NoTypeInformation

Write-Host "`nResults exported to: $OutputPath`n" -ForegroundColor Green

$results | Format-Table -AutoSize

# @() keeps the counts right when only one machine matches
$reachable     = @($results   | Where-Object { $_.Reachable })
$desktops      = @($reachable | Where-Object { $_.DeviceType -eq "Desktop" })
$servers       = @($reachable | Where-Object { $_.DeviceType -eq "Server" })
$enterprise    = @($desktops  | Where-Object { $_.OSName -like "*Enterprise*" })
$notEnterprise = $desktops.Count - $enterprise.Count

Write-Host "Summary" -ForegroundColor Cyan
Write-Host "  Total targets:          $($computers.Count)"
Write-Host "  Reachable:              $($reachable.Count)"

Write-Host "`nDesktops: $($desktops.Count)" -ForegroundColor Cyan
Write-Host "  Running Enterprise:     $($enterprise.Count)"
Write-Host "  Not Enterprise:         $notEnterprise" -ForegroundColor $(if ($notEnterprise -gt 0) { "Yellow" } else { "Green" })

Write-Host "`nServers: $($servers.Count)" -ForegroundColor Cyan
$servers | Group-Object OSName | Sort-Object Name | ForEach-Object {
    Write-Host "  $($_.Name): $($_.Count)"
}
