<#
.SYNOPSIS
Identifie les appareils Intune et Autopilot inactifs en mode audit uniquement.

.DESCRIPTION
Audit-StaleDevices.ps1 récupère les appareils gérés Intune et les appareils
Windows Autopilot, puis identifie ceux dont la dernière communication est
antérieure au seuil configuré. Le script vérifie également l'existence et
l'état du compte utilisateur associé.

Le rapport est exporté dans PendingDeletion.csv. Ce script ne désactive,
ne retire ni ne supprime aucun appareil.

.PARAMETER DaysInactive
Nombre de jours d'inactivité requis pour inclure un appareil dans le rapport.
La valeur par défaut est 730 jours.

.EXAMPLE
.\Audit-StaleDevices.ps1
Exécute l'audit avec un seuil d'inactivité de 730 jours.

.EXAMPLE
.\Audit-StaleDevices.ps1 -DaysInactive 365
Exécute l'audit avec un seuil d'inactivité d'un an.

.NOTES
Prérequis :
- Module Microsoft.Graph
- Permissions Graph : DeviceManagementManagedDevices.Read.All,
  DeviceManagementServiceConfig.Read.All, Directory.Read.All, User.Read.All
- Fichier ExcludedUsers.csv dans le dossier courant
- Le script doit être exécuté depuis le dossier Intune

Fichiers utilisés :
- ExcludedUsers.csv : liste des utilisateurs à exclure
- PendingDeletion.csv : rapport généré
#>

param(
    [int]$DaysInactive = 730
)

$PendingFile = ".\PendingDeletion.csv"
$ExcludedUsersFile = ".\ExcludedUsers.csv"

Connect-MgGraph `
    -Scopes `
    "DeviceManagementManagedDevices.Read.All",
    "DeviceManagementServiceConfig.Read.All",
    "Directory.Read.All",
    "User.Read.All" `
    -NoWelcome

$Today = Get-Date
$ThresholdDate = $Today.AddDays(-$DaysInactive)

if (!(Test-Path $ExcludedUsersFile))
{
    throw "Fichier introuvable : $ExcludedUsersFile"
}

$ExcludedUsersData = Import-Csv $ExcludedUsersFile
$ExcludedUsers = $ExcludedUsersData.UserPrincipalName

Write-Host ""
Write-Host "Exclusions chargées : $($ExcludedUsers.Count)"
Write-Host ""

Write-Host "Récupération des appareils Intune..."

$Devices = Get-MgDeviceManagementManagedDevice -All
$AutopilotDevices = Get-MgDeviceManagementWindowsAutopilotDeviceIdentity `
    -All `
    -ErrorAction Stop

$Results = @()

foreach ($Device in $Devices)
{
    if (!$Device.LastSyncDateTime)
    {
        continue
    }

    if ($Device.LastSyncDateTime -gt $ThresholdDate)
    {
        continue
    }

    $UPN = $Device.UserPrincipalName

    $MatchingAutopilotDevices = @(
        $AutopilotDevices | Where-Object {
            ($_.ManagedDeviceId -eq $Device.Id) -or
            (
                ![string]::IsNullOrWhiteSpace($Device.AzureAdDeviceId) -and
                $_.AzureActiveDirectoryDeviceId -eq $Device.AzureAdDeviceId
            ) -or
            (
                ![string]::IsNullOrWhiteSpace($Device.SerialNumber) -and
                $_.SerialNumber -eq $Device.SerialNumber
            )
        }
    )

    $ExcludedEntry = $ExcludedUsersData |
    Where-Object {
        $_.UserPrincipalName -eq $UPN
    }

    if ($ExcludedEntry)
    {
        $Results += [PSCustomObject]@{
            DeviceType          = "Intune"
            DeviceId            = $Device.Id
            DeviceName          = $Device.DeviceName
            UserPrincipal       = $UPN
            LastSync            = $Device.LastSyncDateTime
            Status              = "Exclure"
            Reason              = $ExcludedEntry.Reason
            DetectionDate       = $Today
            AutopilotDeviceIds  = @($MatchingAutopilotDevices | ForEach-Object { $_.Id }) -join ";"
        }

        continue
    }

    $Status = "A vérifier"
    $Reason = "Compte actif"

    try
    {
        if (![string]::IsNullOrWhiteSpace($UPN))
        {
            $User = Get-MgUser `
                -UserId $UPN `
                -Property AccountEnabled

            if ($User.AccountEnabled -eq $false)
            {
                $Status = "A supprimer"
                $Reason = "Compte désactivé"
            }
        }
        else
        {
            $Status = "A supprimer"
            $Reason = "Aucun utilisateur"
        }
    }
    catch
    {
        $Status = "A supprimer"
        $Reason = "Utilisateur introuvable"
    }

    $Results += [PSCustomObject]@{
        DeviceType          = "Intune"
        DeviceId            = $Device.Id
        DeviceName          = $Device.DeviceName
        UserPrincipal       = $UPN
        LastSync            = $Device.LastSyncDateTime
        Status              = $Status
        Reason              = $Reason
        DetectionDate       = $Today
        AutopilotDeviceIds  = @($MatchingAutopilotDevices | ForEach-Object { $_.Id }) -join ";"
    }
}

Write-Host "Vérification des appareils Autopilot non gérés..."

foreach ($AutopilotDevice in $AutopilotDevices)
{
    $LinkedManagedDevice = $Devices |
    Where-Object {
        (
            ![string]::IsNullOrWhiteSpace($AutopilotDevice.ManagedDeviceId) -and
            $_.Id -eq $AutopilotDevice.ManagedDeviceId
        ) -or
        (
            ![string]::IsNullOrWhiteSpace($AutopilotDevice.AzureActiveDirectoryDeviceId) -and
            $_.AzureAdDeviceId -eq $AutopilotDevice.AzureActiveDirectoryDeviceId
        ) -or
        (
            ![string]::IsNullOrWhiteSpace($AutopilotDevice.SerialNumber) -and
            $_.SerialNumber -eq $AutopilotDevice.SerialNumber
        )
    } |
    Select-Object -First 1

    if ($LinkedManagedDevice)
    {
        continue
    }

    if (!$AutopilotDevice.LastContactedDateTime)
    {
        continue
    }

    if ($AutopilotDevice.LastContactedDateTime -gt $ThresholdDate)
    {
        continue
    }

    $UPN = $AutopilotDevice.UserPrincipalName
    $DeviceName = $AutopilotDevice.DisplayName

    if ([string]::IsNullOrWhiteSpace($DeviceName))
    {
        $DeviceName = $AutopilotDevice.ResourceName
    }

    if ([string]::IsNullOrWhiteSpace($DeviceName))
    {
        $DeviceName = $AutopilotDevice.SerialNumber
    }

    $ExcludedEntry = $ExcludedUsersData |
    Where-Object {
        $_.UserPrincipalName -eq $UPN
    }

    if ($ExcludedEntry)
    {
        $Results += [PSCustomObject]@{
            DeviceType          = "Autopilot"
            DeviceId            = $AutopilotDevice.Id
            DeviceName          = $DeviceName
            UserPrincipal       = $UPN
            LastSync            = $AutopilotDevice.LastContactedDateTime
            Status              = "Exclure"
            Reason              = $ExcludedEntry.Reason
            DetectionDate       = $Today
            AutopilotDeviceIds  = $AutopilotDevice.Id
        }

        continue
    }

    $Status = "A vérifier"
    $Reason = "Compte actif"

    try
    {
        if (![string]::IsNullOrWhiteSpace($UPN))
        {
            $User = Get-MgUser `
                -UserId $UPN `
                -Property AccountEnabled

            if ($User.AccountEnabled -eq $false)
            {
                $Status = "A supprimer"
                $Reason = "Compte désactivé"
            }
        }
        else
        {
            $Status = "A supprimer"
            $Reason = "Aucun utilisateur"
        }
    }
    catch
    {
        $Status = "A supprimer"
        $Reason = "Utilisateur introuvable"
    }

    $Results += [PSCustomObject]@{
        DeviceType          = "Autopilot"
        DeviceId            = $AutopilotDevice.Id
        DeviceName          = $DeviceName
        UserPrincipal       = $UPN
        LastSync            = $AutopilotDevice.LastContactedDateTime
        Status              = $Status
        Reason              = $Reason
        DetectionDate       = $Today
        AutopilotDeviceIds  = $AutopilotDevice.Id
    }
}

$Results |
Export-Csv `
    -Path $PendingFile `
    -NoTypeInformation `
    -Encoding UTF8

Write-Host ""
Write-Host "Rapport généré : $PendingFile"
Write-Host ""

$Results |
Group-Object Status |
Select-Object Name,Count |
Format-Table -AutoSize

Write-Host ""
Write-Host "Mode audit uniquement."
Write-Host "Aucune suppression effectuée."