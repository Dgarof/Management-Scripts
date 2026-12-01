param(
    [int]$DaysInactive = 730
)

$PendingFile = ".\PendingDeletion.csv"
$ExcludedUsersFile = ".\ExcludedUsers.csv"

Connect-MgGraph `
    -Scopes `
    "DeviceManagementManagedDevices.Read.All",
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

    $ExcludedEntry = $ExcludedUsersData |
    Where-Object {
        $_.UserPrincipalName -eq $UPN
    }

    if ($ExcludedEntry)
    {
        $Results += [PSCustomObject]@{
            DeviceId        = $Device.Id
            DeviceName      = $Device.DeviceName
            UserPrincipal   = $UPN
            LastSync        = $Device.LastSyncDateTime
            Status          = "Exclure"
            Reason          = $ExcludedEntry.Reason
            DetectionDate   = $Today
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
        DeviceId        = $Device.Id
        DeviceName      = $Device.DeviceName
        UserPrincipal   = $UPN
        LastSync        = $Device.LastSyncDateTime
        Status          = $Status
        Reason          = $Reason
        DetectionDate   = $Today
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