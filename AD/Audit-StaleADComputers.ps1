<#
.SYNOPSIS
Audite les ordinateurs AD inactifs et rapproche leurs identités avec Entra ID.

.DESCRIPTION
Le script lit les objets ordinateur Active Directory et les appareils Entra ID.
Il génère un CSV d'audit sans modifier ni supprimer aucun objet.
Le rapport ne conserve que les paires Entra Join / Hybrid Join ayant un
utilisateur associé dans registeredOwners ou registeredUsers. Le rapprochement
Hybrid Join se fait par SID AD et celui d'Entra Join par nom d'affichage.

.PARAMETER DaysInactive
Nombre de jours d'inactivité requis. Valeur par défaut : 180 jours.

.PARAMETER SearchBase
DN de l'OU AD à auditer. Par défaut : OU=Subsidiaries,DC=eu,DC=lectra,DC=com.

.PARAMETER ADCredential
Identifiants utilisés pour se connecter à Active Directory. Si ce paramètre
n'est pas fourni, le script demande les identifiants avec le compte de service
prérempli.

.PARAMETER ADServer
Nom DNS du contrôleur de domaine à interroger.

.PARAMETER OutputPath
Chemin facultatif du rapport CSV.

.EXAMPLE
.\Audit-StaleADComputers.ps1

.EXAMPLE
.\Audit-StaleADComputers.ps1 -DaysInactive 180 -SearchBase "OU=Workstations,DC=contoso,DC=com"

.EXAMPLE
$Credential = Get-Credential
.\Audit-StaleADComputers.ps1 -ADServer "dc01.contoso.com" -ADCredential $Credential

.NOTES
Prérequis : module ActiveDirectory (RSAT), module Microsoft.Graph,
permissions Microsoft Graph Device.Read.All et Directory.Read.All,
et accès en lecture aux objets AD.
#>

[CmdletBinding()]
param(
    [ValidateRange(1, 36500)]
    [int]$DaysInactive = 180,

    [string]$SearchBase = "OU=Subsidiaries,DC=eu,DC=lectra,DC=com",

    [PSCredential]$ADCredential,

    [string]$ADServer = "eu.lectra.com",

    [string]$OutputPath
)

$ErrorActionPreference = "Stop"

if (!(Get-Module -ListAvailable -Name ActiveDirectory))
{
    throw "Le module ActiveDirectory (RSAT) est requis."
}

if (!(Get-Module -ListAvailable -Name Microsoft.Graph.Identity.DirectoryManagement))
{
    throw "Le module Microsoft.Graph.Identity.DirectoryManagement est requis."
}

Import-Module ActiveDirectory
Import-Module Microsoft.Graph.Identity.DirectoryManagement

if ($null -eq $ADCredential)
{
    $ADCredential = Get-Credential `
        -UserName "d.garofoli@lectra.com" `
        -Message "Saisissez le mot de passe du compte Active Directory."

    if ($null -eq $ADCredential)
    {
        throw "Les identifiants Active Directory sont requis."
    }
}

Connect-MgGraph -Scopes "Device.Read.All", "Directory.Read.All" -NoWelcome -ErrorAction Stop

$Today = Get-Date
$ThresholdDate = $Today.AddDays(-$DaysInactive)
$ThresholdFileTime = $ThresholdDate.ToFileTimeUtc()

$ADComputerParams = @{
    LDAPFilter  = "(&(cn=W*)(|(lastLogonTimestamp<=$ThresholdFileTime)(!(lastLogonTimestamp=*))))"
    Properties  = @(
        "LastLogonTimestamp",
        "OperatingSystem",
        "Enabled",
        "ObjectSid"
    )
    ErrorAction = "Stop"
}

$ADComputerParams.Credential = $ADCredential

if (![string]::IsNullOrWhiteSpace($ADServer))
{
    $ADComputerParams.Server = $ADServer
}

if (![string]::IsNullOrWhiteSpace($SearchBase))
{
    $ADComputerParams.SearchBase = $SearchBase
}

Write-Host "Récupération des ordinateurs Active Directory..."
$ADComputers = @(Get-ADComputer @ADComputerParams)

Write-Host "Récupération des appareils Entra ID..."
$EntraDevices = @(
    Get-MgDevice `
        -All `
        -Property "id,displayName,deviceId,trustType,onPremisesSyncEnabled,onPremisesSecurityIdentifier,approximateLastSignInDateTime,accountEnabled" `
        -ErrorAction Stop
)

$AssignedUsersByDeviceId = @{}

function Get-EntraAssignedUsers
{
    param(
        [Parameter(Mandatory)]
        [string]$DeviceObjectId
    )

    $DirectoryObjects = @(
        Get-MgDeviceRegisteredOwner `
            -DeviceId $DeviceObjectId `
            -All `
            -Property "id,displayName,userPrincipalName" `
            -ErrorAction Stop
        Get-MgDeviceRegisteredUser `
            -DeviceId $DeviceObjectId `
            -All `
            -Property "id,displayName,userPrincipalName" `
            -ErrorAction Stop
    )

    $UserPrincipalNames = foreach ($DirectoryObject in $DirectoryObjects)
    {
        $UserPrincipalName = $DirectoryObject.UserPrincipalName

        if (
            [string]::IsNullOrWhiteSpace($UserPrincipalName) -and
            $null -ne $DirectoryObject.AdditionalProperties
        )
        {
            $UserPrincipalName = $DirectoryObject.AdditionalProperties["userPrincipalName"]
        }

        if (![string]::IsNullOrWhiteSpace($UserPrincipalName))
        {
            $UserPrincipalName.Trim()
        }
    }

    @($UserPrincipalNames | Sort-Object -Unique)
}

$Results = foreach ($Computer in $ADComputers)
{
    $LastLogonDate = $null

    if (
        $null -ne $Computer.LastLogonTimestamp -and
        [long]$Computer.LastLogonTimestamp -gt 0
    )
    {
        $LastLogonDate = [DateTime]::FromFileTimeUtc(
            [long]$Computer.LastLogonTimestamp
        ).ToLocalTime()
    }

    if ($null -eq $LastLogonDate)
    {
        $AuditStatus = "A vérifier - aucune date de dernière connexion"
        $DaysSinceLastLogon = $null
    }
    else
    {
        $DaysSinceLastLogon = [math]::Floor(
            ($Today - $LastLogonDate).TotalDays
        )

        if ($LastLogonDate -le $ThresholdDate)
        {
            $AuditStatus = "Inactif"
        }
        else
        {
            $AuditStatus = "Actif"
        }
    }

    $ComputerSid = $Computer.SID.Value
    $ComputerName = $Computer.Name

    $SidMatches = @(
        $EntraDevices | Where-Object {
            ![string]::IsNullOrWhiteSpace($_.OnPremisesSecurityIdentifier) -and
            [string]::Equals(
                $_.OnPremisesSecurityIdentifier,
                $ComputerSid,
                [StringComparison]::OrdinalIgnoreCase
            )
        }
    )

    $NameMatches = @(
        $EntraDevices | Where-Object {
            ![string]::IsNullOrWhiteSpace($_.DisplayName) -and
            [string]::Equals(
                $_.DisplayName.Trim(),
                $ComputerName.Trim(),
                [StringComparison]::OrdinalIgnoreCase
            )
        }
    )

    $MatchedEntraDevices = @(
        $SidMatches + $NameMatches |
            Sort-Object -Property Id -Unique
    )
    $HybridMatches = @(
        $SidMatches | Where-Object { $_.TrustType -eq "ServerAd" }
    )
    $PotentialEntraDuplicates = @(
        $NameMatches | Where-Object {
            $_.TrustType -eq "AzureAd" -and
            $_.Id -notin $SidMatches.Id
        }
    )

    if ($HybridMatches.Count -eq 0 -or $PotentialEntraDuplicates.Count -eq 0)
    {
        continue
    }

    $DuplicateEntraDevices = @(
        $HybridMatches + $PotentialEntraDuplicates |
            Sort-Object -Property Id -Unique
    )
    $AssignedEntraUsers = @(
        foreach ($Device in $DuplicateEntraDevices)
        {
            if (!$AssignedUsersByDeviceId.ContainsKey($Device.Id))
            {
                $AssignedUsersByDeviceId[$Device.Id] = @(
                    Get-EntraAssignedUsers -DeviceObjectId $Device.Id
                )
            }

            foreach ($UserPrincipalName in $AssignedUsersByDeviceId[$Device.Id])
            {
                "{0}: {1}" -f $Device.TrustType, $UserPrincipalName
            }
        }
    )

    if ($AssignedEntraUsers.Count -eq 0)
    {
        continue
    }

    if ($HybridMatches.Count -gt 0)
    {
        $EntraStatus = "Hybrid Join trouvé par SID"

        if ($PotentialEntraDuplicates.Count -gt 0)
        {
            $EntraStatus += " - possible doublon Entra Join par nom"
        }
    }
    elseif ($SidMatches.Count -gt 0)
    {
        $EntraStatus = "Correspondance par SID - type à vérifier"
    }
    elseif ($NameMatches.Count -gt 0)
    {
        $EntraStatus = "Correspondance par nom uniquement - à vérifier"
    }
    else
    {
        $EntraStatus = "AD seul présumé - aucune correspondance Entra"
    }

    [PSCustomObject]@{
        AuditStatus                  = $AuditStatus
        ADComputerName               = $ComputerName
        ADDistinguishedName          = $Computer.DistinguishedName
        ADObjectGuid                 = $Computer.ObjectGUID
        ADObjectSid                  = $ComputerSid
        ADEnabled                    = $Computer.Enabled
        ADOperatingSystem            = $Computer.OperatingSystem
        ADLastLogonDate              = $LastLogonDate
        ADDaysSinceLastLogon         = $DaysSinceLastLogon
        EntraStatus                  = $EntraStatus
        EntraPotentialJoinDuplicate  = if ($PotentialEntraDuplicates.Count -gt 0) { "Oui" } else { "Non" }
        EntraMatchMethod             = if ($SidMatches.Count -gt 0) { "SID" } elseif ($NameMatches.Count -gt 0) { "Nom uniquement" } else { "Aucune" }
        EntraAssignedUsers           = $AssignedEntraUsers -join ";"
        EntraDeviceIds               = @($MatchedEntraDevices | ForEach-Object { $_.DeviceId } | Where-Object { $_ } | Sort-Object -Unique) -join ";"
        EntraObjectIds               = @($MatchedEntraDevices | ForEach-Object { $_.Id } | Where-Object { $_ } | Sort-Object -Unique) -join ";"
        EntraTrustTypes              = @($MatchedEntraDevices | ForEach-Object { $_.TrustType } | Where-Object { $_ } | Sort-Object -Unique) -join ";"
        EntraLastSignInDates         = @($MatchedEntraDevices | ForEach-Object { $_.ApproximateLastSignInDateTime } | Where-Object { $_ } | Sort-Object -Unique) -join ";"
        DetectionDate                = $Today
    }
}

if ([string]::IsNullOrWhiteSpace($OutputPath))
{
    $OutputPath = Join-Path $PSScriptRoot (
        "StaleADComputers-{0}.csv" -f $Today.ToString("yyyyMMdd-HHmmss")
    )
}

if ($Results)
{
    $Results |
        Export-Csv -Path $OutputPath -NoTypeInformation -Encoding UTF8 -Delimiter ';'
}
else
{
    throw "Aucune paire Entra Join / Hybrid Join avec un utilisateur assigné n'a été trouvée dans le périmètre. Aucun rapport n'a été généré."
}

Write-Host ""
Write-Host "Rapport généré : $OutputPath"
Write-Host "Seuil d'inactivité : $DaysInactive jours"
Write-Host "Aucune modification AD ou Entra ID n'a été effectuée."
Write-Host ""
$Results |
    Group-Object AuditStatus |
    Select-Object Name, Count |
    Format-Table -AutoSize
