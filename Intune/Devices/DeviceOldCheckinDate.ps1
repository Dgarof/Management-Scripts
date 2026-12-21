param(
    [int]$DaysInactive = 730,
    [int]$GracePeriodDays = 30,
    [switch]$Delete
)

# -------------------------------------------------------------------
# Connexion Graph
# -------------------------------------------------------------------

Connect-MgGraph `
    -Scopes `
    "DeviceManagementManagedDevices.Read.All",
    "Directory.Read.All",
    "User.Read.All"

# -------------------------------------------------------------------
# Paramètres
# -------------------------------------------------------------------

$Today = Get-Date
$ThresholdDate = $Today.AddDays(-$DaysInactive)

$PendingFile = ".\PendingDeletion.csv"
$ExcludedUsersFile = ".\ExcludedUsers.csv"

# -------------------------------------------------------------------
# Chargement des exclusions
# -------------------------------------------------------------------

if (!(Test-Path $ExcludedUsersFile))
{
    throw "Le fichier $ExcludedUsersFile est obligatoire."
}

$ExcludedUsersData = Import-Csv $ExcludedUsersFile
$ExcludedUsers = $ExcludedUsersData.UserPrincipalName

Write-Host ""
Write-Host "$($ExcludedUsers.Count) utilisateurs exclus chargés."
Write-Host ""

# -------------------------------------------------------------------
# Récupération des appareils Intune
# -------------------------------------------------------------------

Write-Host "Récupération des appareils Intune..."

$Devices = Get-MgDeviceManagementManagedDevice -All

$Candidates = @()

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

    # ---------------------------------------------------------------
    # Gestion des exclusions
    # ---------------------------------------------------------------

    if ($UPN)
    {
        $ExcludedEntry = $ExcludedUsersData |
            Where-Object {
                $_.UserPrincipalName -eq $UPN
            }

        if ($ExcludedEntry)
        {
            Write-Host `
                "Exclusion : $UPN - $($ExcludedEntry.Reason)" `
                -ForegroundColor Yellow

            continue
        }
    }

    # ---------------------------------------------------------------
    # Vérification du compte utilisateur
    # ---------------------------------------------------------------

    $Status = "A vérifier"

    try
    {
        if ($UPN)
        {
            $User = Get-MgUser `
                -UserId $UPN `
                -Property AccountEnabled

            if ($User.AccountEnabled -eq $false)
            {
                $Status = "A supprimer"
            }
        }
        else
        {
            $Status = "A supprimer"
        }
    }
    catch
    {
        $Status = "A supprimer"
    }

    $Candidates += [PSCustomObject]@{
        DeviceId      = $Device.Id
        DeviceName    = $Device.DeviceName
        UserPrincipal = $UPN
        LastSync      = $Device.LastSyncDateTime
        Status        = $Status
        DetectionDate = $Today
    }
}

# -------------------------------------------------------------------
# Première exécution
# -------------------------------------------------------------------

if (!(Test-Path $PendingFile))
{
    $Candidates |
        Export-Csv `
            -Path $PendingFile `
            -NoTypeInformation `
            -Encoding UTF8

    Write-Host ""
    Write-Host "Premier audit effectué."
    Write-Host "Aucune suppression."
    Write-Host "Fichier créé : $PendingFile"

    return
}

# -------------------------------------------------------------------
# Chargement des candidats historiques
# -------------------------------------------------------------------

$PendingDevices = Import-Csv $PendingFile

$ToDelete = @()

foreach ($OldDevice in $PendingDevices)
{
    $Age = ((Get-Date) - [datetime]$OldDevice.DetectionDate).Days

    if ($Age -lt $GracePeriodDays)
    {
        continue
    }

    $CurrentDevice = $Candidates |
        Where-Object {
            $_.DeviceId -eq $OldDevice.DeviceId
        }

    if (!$CurrentDevice)
    {
        continue
    }

    if ($CurrentDevice.Status -ne "A supprimer")
    {
        continue
    }

    $ToDelete += $CurrentDevice
}

# -------------------------------------------------------------------
# Affichage du résumé
# -------------------------------------------------------------------

Write-Host ""
Write-Host "==============================="
Write-Host "Résumé"
Write-Host "==============================="
Write-Host ""

Write-Host "Appareils candidats  :" $Candidates.Count
Write-Host "Suppression possible :" $ToDelete.Count
Write-Host ""

if ($ToDelete.Count -gt 0)
{
    $ToDelete |
        Sort-Object LastSync |
        Format-Table `
            DeviceName,
            UserPrincipal,
            LastSync,
            Status -AutoSize
}

# -------------------------------------------------------------------
# Mise à jour du PendingDeletion.csv
# -------------------------------------------------------------------

$Candidates |
    Export-Csv `
        -Path $PendingFile `
        -NoTypeInformation `
        -Encoding UTF8

Write-Host ""
Write-Host "Fichier de suivi mis à jour : $PendingFile"

# -------------------------------------------------------------------
# Mode simulation (par défaut)
# -------------------------------------------------------------------

if (!$Delete)
{
    Write-Host ""
    Write-Host "MODE SIMULATION"
    Write-Host "Aucune suppression effectuée."
    return
}

# -------------------------------------------------------------------
# Contrôles avant suppression
# -------------------------------------------------------------------

if ($ToDelete.Count -eq 0)
{
    Write-Host ""
    Write-Host "Aucun appareil à supprimer."
    return
}

Write-Host ""
Write-Host "ATTENTION : suppression définitive des objets Intune."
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
    Write-Host "Confirmation incorrecte."
    Write-Host "Opération annulée."
    return
}

# -------------------------------------------------------------------
# Sauvegarde avant suppression
# -------------------------------------------------------------------

$BackupFile = ".\DeletedDevices-$($Today.ToString('yyyyMMdd-HHmmss')).csv"

$ToDelete |
    Export-Csv `
        -Path $BackupFile `
        -NoTypeInformation `
        -Encoding UTF8

Write-Host ""
Write-Host "Sauvegarde créée : $BackupFile"

# -------------------------------------------------------------------
# Suppression Intune
# -------------------------------------------------------------------

foreach ($Device in $ToDelete)
{
    try
    {
        Remove-MgDeviceManagementManagedDevice `
            -ManagedDeviceId $Device.DeviceId

        Write-Host `
            "[OK] $($Device.DeviceName)" `
            -ForegroundColor Green
    }
    catch
    {
        Write-Warning `
            "Erreur lors de la suppression de $($Device.DeviceName)"
    }
}

Write-Host ""
Write-Host "Traitement terminé."