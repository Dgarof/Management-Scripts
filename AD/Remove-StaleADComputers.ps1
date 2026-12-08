<#
.SYNOPSIS
Supprime des comptes ordinateur AD déclarés inactifs dans un rapport d'audit.

.DESCRIPTION
Par défaut, le script affiche les candidats sans rien supprimer.
Avec -Execute, il revalide l'objet AD et son inactivité actuelle, puis propose
sa suppression via ShouldProcess (-WhatIf et -Confirm sont pris en charge).
Les appareils et identités Entra ID ne sont jamais supprimés par ce script.

.PARAMETER AuditFile
Chemin du rapport produit par Audit-StaleADComputers.ps1.

.PARAMETER DaysInactive
Seuil d'inactivité à revalider au moment de la suppression. Valeur par défaut :
180 jours.

.PARAMETER Execute
Autorise la suppression des comptes AD admissibles. Sans ce paramètre, le
script est en mode aperçu.

.EXAMPLE
.\Remove-StaleADComputers.ps1 -AuditFile .\StaleADComputers-20261207-120000.csv

.EXAMPLE
.\Remove-StaleADComputers.ps1 -AuditFile .\StaleADComputers-20261207-120000.csv -Execute -WhatIf

.NOTES
Prérequis : module ActiveDirectory (RSAT) et droit de supprimer les comptes
ordinateur concernés. Les correspondances Entra du rapport sont informatives.
#>

[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = "High")]
param(
    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$AuditFile,

    [ValidateRange(1, 36500)]
    [int]$DaysInactive = 180,

    [switch]$Execute
)

$ErrorActionPreference = "Stop"

if (!(Get-Module -ListAvailable -Name ActiveDirectory))
{
    throw "Le module ActiveDirectory (RSAT) est requis."
}

Import-Module ActiveDirectory

if (!(Test-Path -LiteralPath $AuditFile -PathType Leaf))
{
    throw "Fichier d'audit introuvable : $AuditFile"
}

[string]$CsvHeader = Get-Content -LiteralPath $AuditFile -TotalCount 1
$CsvDelimiter = if ($CsvHeader.Contains(";")) { ";" } else { "," }
$PendingDevices = @(
    Import-Csv -LiteralPath $AuditFile -Delimiter $CsvDelimiter
)
if ($PendingDevices.Count -eq 0)
{
    Write-Host "Le rapport ne contient aucun ordinateur. Aucune action effectuée."
    return
}

$ThresholdDate = (Get-Date).AddDays(-$DaysInactive)
$Candidates = [System.Collections.Generic.List[object]]::new()

foreach ($Pending in $PendingDevices)
{
    if ($Pending.AuditStatus -ne "Inactif")
    {
        continue
    }

    $PendingObjectGuid = $Pending.ADObjectGuid
    if ([string]::IsNullOrWhiteSpace($PendingObjectGuid))
    {
        $PendingObjectGuid = $Pending.ObjectGuid
    }

    $PendingObjectSid = $Pending.ADObjectSid
    if ([string]::IsNullOrWhiteSpace($PendingObjectSid))
    {
        $PendingObjectSid = $Pending.SID
    }

    if (
        [string]::IsNullOrWhiteSpace($PendingObjectGuid) -or
        [string]::IsNullOrWhiteSpace($PendingObjectSid)
    )
    {
        Write-Warning "Rapport incomplet pour $($Pending.ADComputerName) : GUID ou SID AD absent. Objet ignoré."
        continue
    }

    $CurrentComputer = $null

    try
    {
        $CurrentComputer = Get-ADComputer `
            -Identity ([guid]$PendingObjectGuid) `
            -Properties LastLogonTimestamp, ObjectSid `
            -ErrorAction Stop
    }
    catch [Microsoft.ActiveDirectory.Management.ADIdentityNotFoundException]
    {
        Write-Warning "Objet AD déjà absent : $($Pending.ADComputerName) ($PendingObjectGuid)"
        continue
    }

    if (
        ![string]::Equals(
            $CurrentComputer.SID.Value,
            $PendingObjectSid,
            [StringComparison]::OrdinalIgnoreCase
        )
    )
    {
        Write-Warning "Le SID ne correspond plus au rapport pour $($Pending.ADComputerName). Objet ignoré."
        continue
    }

    if (
        $null -eq $CurrentComputer.LastLogonTimestamp -or
        [long]$CurrentComputer.LastLogonTimestamp -le 0
    )
    {
        Write-Warning "Aucune date de dernière connexion pour $($Pending.ADComputerName). Objet ignoré."
        continue
    }

    $CurrentLastLogonDate = [DateTime]::FromFileTimeUtc(
        [long]$CurrentComputer.LastLogonTimestamp
    ).ToLocalTime()

    if ($CurrentLastLogonDate -gt $ThresholdDate)
    {
        Write-Host "Activité récente : $($CurrentComputer.Name). Objet ignoré."
        continue
    }

    $Candidates.Add($CurrentComputer)
}

if ($Candidates.Count -eq 0)
{
    Write-Host "Aucun ordinateur encore admissible. Aucune suppression effectuée."
    return
}

Write-Host ""
Write-Host "Comptes AD inactifs revalidés :"
$Candidates |
    Select-Object Name, DistinguishedName, Enabled, SID |
    Format-Table -AutoSize

if (!$Execute)
{
    Write-Host ""
    Write-Host "Mode aperçu : aucune suppression effectuée."
    Write-Host "Relancez avec -Execute pour autoriser les suppressions."
    return
}

foreach ($Computer in $Candidates)
{
    if ($PSCmdlet.ShouldProcess(
        $Computer.DistinguishedName,
        "Supprimer le compte ordinateur Active Directory"
    ))
    {
        Remove-ADComputer `
            -Identity $Computer.ObjectGUID `
            -Confirm:$false `
            -ErrorAction Stop

        Write-Host "[OK] Compte AD supprimé : $($Computer.Name)" -ForegroundColor Green
    }
}

Write-Host ""
Write-Host "Traitement terminé. Aucun objet Entra ID n'a été supprimé directement."
