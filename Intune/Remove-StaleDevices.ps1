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
    "Directory.Read.All",
    "User.Read.All" `
    -NoWelcome

$PendingDevices = Import-Csv $PendingFile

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

    try
    {
        $Device = Get-MgDeviceManagementManagedDevice `
            -ManagedDeviceId $Pending.DeviceId `
            -ErrorAction Stop

        $UPN = $Device.UserPrincipalName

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
                DeviceId      = $Device.Id
                DeviceName    = $Device.DeviceName
                UserPrincipal = $UPN
                LastSync      = $Device.LastSyncDateTime
            }
        }
    }
    catch
    {
        Write-Warning "Appareil introuvable : $($Pending.DeviceName)"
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
    DeviceName,
    UserPrincipal,
    LastSync -AutoSize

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
Export-Csv `
    -Path $BackupFile `
    -NoTypeInformation `
    -Encoding UTF8

Write-Host ""
Write-Host "Sauvegarde créée : $BackupFile"
Write-Host ""

foreach ($Device in $ToDelete)
{
    try
    {
        Remove-MgDeviceManagementManagedDevice `
            -ManagedDeviceId $Device.DeviceId `
            -Confirm:$false

        Write-Host `
            "[OK] $($Device.DeviceName)" `
            -ForegroundColor Green
    }
    catch
    {
        Write-Warning `
            "Erreur suppression : $($Device.DeviceName)"
    }
}

Write-Host ""
Write-Host "Suppression terminée."