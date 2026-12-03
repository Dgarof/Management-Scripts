<#
.SYNOPSIS
Supprime après validation les appareils inactifs listés dans PendingDeletion.csv.

.DESCRIPTION
Remove-StaleDevices.ps1 revalide les appareils dont le statut est
"A supprimer", attend une période de grâce configurable, puis propose les
appareils encore admissibles à l'opérateur.

Le script prend une sauvegarde CSV avant toute suppression. Il exige ensuite
une confirmation O/N puis la saisie exacte de DELETE. Il peut supprimer des
identités Windows Autopilot et des appareils gérés Intune associés.

.PARAMETER GracePeriodDays
Nombre minimal de jours écoulés depuis DetectionDate dans PendingDeletion.csv
avant qu'un appareil puisse être proposé à la suppression.
La valeur par défaut est 30 jours.

.EXAMPLE
.\Remove-StaleDevices.ps1
Applique une période de grâce de 30 jours.

.EXAMPLE
.\Remove-StaleDevices.ps1 -GracePeriodDays 60
Applique une période de grâce de 60 jours.

.NOTES
Prérequis :
- Module Microsoft.Graph
- Fichier PendingDeletion.csv dans le dossier courant
- Permissions Graph : DeviceManagementManagedDevices.ReadWrite.All,
  DeviceManagementServiceConfig.ReadWrite.All, Directory.Read.All, User.Read.All
- Le script doit être exécuté depuis le dossier Intune

Le script est destructif. Il ne doit être exécuté qu'après validation du
rapport d'audit et dans le respect de la politique de conservation interne.
#>

param(
    [int]$GracePeriodDays = 30
)

$PendingFile = ".\PendingDeletion.csv"

if (!(Test-Path $PendingFile))
{
    throw "Fichier introuvable : $PendingFile"
}

Connect-MgGraph `
    -Scopes `
    "DeviceManagementManagedDevices.ReadWrite.All",
    "DeviceManagementServiceConfig.ReadWrite.All",
    "Directory.Read.All",
    "User.Read.All" `
    -NoWelcome

$PendingDevices = Import-Csv $PendingFile
$AutopilotDevices = Get-MgDeviceManagementWindowsAutopilotDeviceIdentity `
    -All `
    -ErrorAction Stop

$Today = Get-Date

$ToDelete = @()

Write-Host ""
Write-Host "Vérification des appareils..."
Write-Host ""

foreach ($Pending in $PendingDevices)
{
    if ($Pending.Status -ne "A supprimer")
    {
        continue
    }

    $Age = ($Today - [datetime]$Pending.DetectionDate).Days

    if ($Age -lt $GracePeriodDays)
    {
        continue
    }

    $ManagedDeviceId = $null
    $AutopilotDevice = $null

    if ($Pending.DeviceType -eq "Autopilot")
    {
        $AutopilotDevice = $AutopilotDevices |
        Where-Object {
            $_.Id -eq $Pending.DeviceId
        } |
        Select-Object -First 1

        if (!$AutopilotDevice)
        {
            Write-Warning "Appareil Autopilot introuvable : $($Pending.DeviceName)"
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

        $LastSync = $AutopilotDevice.LastContactedDateTime
        $MatchingAutopilotDevices = @($AutopilotDevice)
    }
    else
    {
        try
        {
            $Device = Get-MgDeviceManagementManagedDevice `
                -ManagedDeviceId $Pending.DeviceId `
                -ErrorAction Stop

            $ManagedDeviceId = $Device.Id
            $UPN = $Device.UserPrincipalName
            $DeviceName = $Device.DeviceName
            $LastSync = $Device.LastSyncDateTime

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
        }
        catch
        {
            Write-Warning "Appareil introuvable : $($Pending.DeviceName)"
            continue
        }
    }

    $StillEligible = $false

    try
    {
        if (![string]::IsNullOrWhiteSpace($UPN))
        {
            $User = Get-MgUser `
                -UserId $UPN `
                -Property AccountEnabled

            if ($User.AccountEnabled -eq $false)
            {
                $StillEligible = $true
            }
        }
        else
        {
            $StillEligible = $true
        }
    }
    catch
    {
        $StillEligible = $true
    }

    if ($StillEligible)
    {
        $ToDelete += [PSCustomObject]@{
            DeviceType           = if ($Pending.DeviceType -eq "Autopilot") { "Autopilot" } else { "Intune" }
            DeviceId             = $Pending.DeviceId
            ManagedDeviceId      = $ManagedDeviceId
            DeviceName           = $DeviceName
            UserPrincipal        = $UPN
            LastSync             = $LastSync
            AutopilotDeviceIds   = @($MatchingAutopilotDevices | ForEach-Object { $_.Id })
            AutopilotDeviceCount = $MatchingAutopilotDevices.Count
        }
    }
}

if ($ToDelete.Count -eq 0)
{
    Write-Host ""
    Write-Host "Aucun appareil éligible à la suppression."
    return
}

Write-Host ""
Write-Host "==========================================="
Write-Host "APPAREILS ÉLIGIBLES À LA SUPPRESSION"
Write-Host "==========================================="
Write-Host ""

$ToDelete |
Sort-Object DeviceName |
Format-Table `
    DeviceType,
    DeviceName,
    UserPrincipal,
    LastSync,
    AutopilotDeviceCount -AutoSize

Write-Host ""
Write-Host "Nombre d'appareils : $($ToDelete.Count)"
Write-Host ""

$Confirm = Read-Host "Continuer ? (O/N)"

if ($Confirm -notin @("O","o","Oui","oui"))
{
    Write-Host "Opération annulée."
    return
}

$FinalConfirm = Read-Host "Tapez DELETE pour confirmer"

if ($FinalConfirm -ne "DELETE")
{
    Write-Host "Opération annulée."
    return
}

$BackupFile = ".\DeletedDevices-$($Today.ToString('yyyyMMdd-HHmmss')).csv"

$ToDelete |
Select-Object `
    DeviceType,
    DeviceId,
    ManagedDeviceId,
    DeviceName,
    UserPrincipal,
    LastSync,
    @{Name = "AutopilotDeviceIds"; Expression = { $_.AutopilotDeviceIds -join ";" }} |
Export-Csv `
    -Path $BackupFile `
    -NoTypeInformation `
    -Encoding UTF8

Write-Host ""
Write-Host "Sauvegarde créée : $BackupFile"
Write-Host ""

foreach ($Device in $ToDelete)
{
    $DeviceFailed = $false

    foreach ($AutopilotDeviceId in $Device.AutopilotDeviceIds)
    {
        try
        {
            Remove-MgDeviceManagementWindowsAutopilotDeviceIdentity `
                -WindowsAutopilotDeviceIdentityId $AutopilotDeviceId `
                -Confirm:$false `
                -ErrorAction Stop
        }
        catch
        {
            $DeviceFailed = $true
            Write-Warning `
                "Erreur suppression Autopilot pour $($Device.DeviceName) (ID : $AutopilotDeviceId) : $($_.Exception.Message)"
        }
    }

    try
    {
        if (![string]::IsNullOrWhiteSpace($Device.ManagedDeviceId))
        {
            Remove-MgDeviceManagementManagedDevice `
                -ManagedDeviceId $Device.ManagedDeviceId `
                -Confirm:$false `
                -ErrorAction Stop
        }

        if (!$DeviceFailed)
        {
            Write-Host `
                "[OK] $($Device.DeviceName) ($($Device.DeviceType))" `
                -ForegroundColor Green
        }
        else
        {
            Write-Warning `
                "Suppression terminée avec une erreur Autopilot : $($Device.DeviceName)"
        }
    }
    catch
    {
        $DeviceFailed = $true
        Write-Warning `
            "Erreur suppression Intune : $($Device.DeviceName) : $($_.Exception.Message)"
    }
}

Write-Host ""
Write-Host "Suppression terminée."