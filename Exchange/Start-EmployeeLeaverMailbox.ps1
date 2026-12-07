<#
.SYNOPSIS
Prepare une boite de depart de collaborateur dans Exchange Online.
Peut traiter un utilisateur ou une liste CSV de departs.

.DESCRIPTION
Ce script :
- se connecte a Exchange Online;
- convertit une boite utilisateur en shared mailbox;
- bloque optionnellement la connexion Microsoft Entra;
- configure un message OOO en anglais;
- ajoute optionnellement des delegues;
- planifie la date de suppression;
- ajoute l'etat du traitement dans un fichier JSON.

Le script ne supprime aucune boite et ne declenche pas directement Veeam.
Veeam doit etre declenche et valide apres cette execution.

.PARAMETER Identity
UPN ou identite de la boite a traiter.

.PARAMETER InputFile
Fichier CSV a separateur point-virgule contenant Nom, Prenom, Email et
DateDesactivation (format yyyy-MM-dd). Chaque ligne est traitee au lancement.

.PARAMETER DepartureDate
Date du depart du collaborateur. Utilisee pour programmer l'OOO et la suppression.

.PARAMETER RetentionMonths
Nombre de mois avant la suppression. Trois mois par defaut.

.PARAMETER Delegates
Liste des UPN autorises a lire la boite ou a envoyer au nom de celle-ci.

.PARAMETER OOOText
Texte personnalise du message d'absence. Un texte generique Lectra est utilise
par defaut.

.PARAMETER BlockSignIn
Bloque egalement la connexion Microsoft Entra. Necessite Microsoft Graph.

.PARAMETER StateFile
Fichier JSON conservant l'etat des demandes.

.PARAMETER Organization
Domaine Exchange Organisation necessaire pour la connexion app-only.

.PARAMETER AppId
Application ID Microsoft Entra pour une connexion automatisée.

.PARAMETER CertificateThumbprint
Empreinte du certificat utilise pour la connexion app-only.

.EXAMPLE
.\Start-EmployeeLeaverMailbox.ps1 `
    -Identity "firstname.lastname@lectra.com" `
    -DepartureDate (Get-Date) `
    -Delegates @("manager@lectra.com") `
    -BlockSignIn

.EXAMPLE
.\Start-EmployeeLeaverMailbox.ps1 `
    -Identity "firstname.lastname@lectra.com" `
    -WhatIf

.NOTES
Modules requis :
- ExchangeOnlineManagement
- Microsoft.Graph.Users, uniquement avec -BlockSignIn

Prérequis Exchange :
- Exchange.ManageAsApp ou une connexion interactive autorisee
- role Recipient Management ou role RBAC dedie

Apres execution, verifier la sauvegarde Veeam avant toute suppression.
#>

[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = "High")]
param(
    [string]$Identity,

    [string]$InputFile,

    [datetime]$DepartureDate = (Get-Date),

    [ValidateRange(1, 120)]
    [int]$RetentionMonths = 3,

    [string[]]$Delegates = @(),

    [string]$OOOText,

    [switch]$BlockSignIn,

    [string]$StateFile = ".\EmployeeLeaverState.json",

    [string]$Organization,

    [string]$AppId,

    [string]$CertificateThumbprint,

    [string]$TenantId
)

$ErrorActionPreference = "Stop"

if ([string]::IsNullOrWhiteSpace($Identity) -eq
    [string]::IsNullOrWhiteSpace($InputFile))
{
    throw "Supply exactly one of -Identity or -InputFile."
}

$Requests = @()
if (![string]::IsNullOrWhiteSpace($InputFile))
{
    if (!$BlockSignIn)
    {
        throw "-BlockSignIn is required when processing -InputFile."
    }

    if (!(Test-Path -LiteralPath $InputFile -PathType Leaf))
    {
        throw "Input file not found: $InputFile"
    }

    $Rows = @(Import-Csv -LiteralPath $InputFile -Delimiter ';' -Encoding UTF8)
    if ($Rows.Count -eq 0)
    {
        throw "Input file contains no users: $InputFile"
    }

    $RequiredColumns = @("Nom", "Prenom", "Email", "DateDesactivation")
    $AvailableColumns = @($Rows[0].PSObject.Properties.Name)
    foreach ($Column in $RequiredColumns)
    {
        if ($AvailableColumns -notcontains $Column)
        {
            throw "Input file is missing required column '$Column'. Expected: $($RequiredColumns -join ';')."
        }
    }

    $SeenEmails = @{}
    for ($Index = 0; $Index -lt $Rows.Count; $Index++)
    {
        $Row = $Rows[$Index]
        $RowNumber = $Index + 2
        $LastName = ([string]$Row.Nom).Trim()
        $FirstName = ([string]$Row.Prenom).Trim()
        $Email = ([string]$Row.Email).Trim()
        $DateText = ([string]$Row.DateDesactivation).Trim()

        if ([string]::IsNullOrWhiteSpace($LastName) -or
            [string]::IsNullOrWhiteSpace($FirstName) -or
            [string]::IsNullOrWhiteSpace($Email) -or
            [string]::IsNullOrWhiteSpace($DateText))
        {
            throw "Input file row $RowNumber contains an empty required value."
        }

        $ParsedDate = [datetime]::MinValue
        $IsValidDate = [datetime]::TryParseExact(
            $DateText,
            "yyyy-MM-dd",
            [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::None,
            [ref]$ParsedDate
        )
        if (!$IsValidDate)
        {
            throw "Invalid DateDesactivation on input file row $RowNumber. Use yyyy-MM-dd."
        }

        $EmailKey = $Email.ToLowerInvariant()
        if ($SeenEmails.ContainsKey($EmailKey))
        {
            throw "Duplicate email '$Email' in input file row $RowNumber."
        }

        $SeenEmails[$EmailKey] = $true
        $Requests += [PSCustomObject]@{
            Identity = $Email
            DepartureDate = $ParsedDate
            LastName = $LastName
            FirstName = $FirstName
        }
    }
}
else
{
    $Requests = @([PSCustomObject]@{
        Identity = $Identity
        DepartureDate = $DepartureDate
        LastName = $null
        FirstName = $null
    })
}

if ([string]::IsNullOrWhiteSpace($OOOText))
{
    $OOOText = @"
Thank you for your message.

This mailbox is no longer actively monitored. Please visit https://www.lectra.com/
for information or to contact the appropriate Lectra department.

Regards,
Lectra
"@
}

$hasAppId = ![string]::IsNullOrWhiteSpace($AppId)
$hasCertificate = ![string]::IsNullOrWhiteSpace($CertificateThumbprint)
$hasOrganization = ![string]::IsNullOrWhiteSpace($Organization)

if (($hasAppId -or $hasCertificate -or $hasOrganization) -and
    !($hasAppId -and $hasCertificate -and $hasOrganization))
{
    throw "App-only: -Organization, -AppId and -CertificateThumbprint must be supplied together."
}

if ($BlockSignIn)
{
    if (!(Get-Module -ListAvailable -Name Microsoft.Graph.Users))
    {
        throw "The Microsoft.Graph.Users module is required with -BlockSignIn."
    }

    if ($hasAppId -and [string]::IsNullOrWhiteSpace($TenantId))
    {
        throw "-TenantId is required with app-only Graph access."
    }
}

if (!(Get-Module -ListAvailable -Name ExchangeOnlineManagement))
{
    throw "The ExchangeOnlineManagement module is required. Install-Module ExchangeOnlineManagement"
}

Import-Module ExchangeOnlineManagement

try
{
    if ($hasAppId)
    {
        Connect-ExchangeOnline `
            -AppId $AppId `
            -CertificateThumbprint $CertificateThumbprint `
            -Organization $Organization `
            -DisableNameChecking `
            -ShowBanner:$false `
            -ErrorAction Stop
    }
    else
    {
        Connect-ExchangeOnline `
            -DisableNameChecking `
            -ShowBanner:$false `
            -ErrorAction Stop
    }

    foreach ($Request in $Requests)
    {
        $Identity = $Request.Identity
        $DepartureDate = $Request.DepartureDate

        if ($PSCmdlet.ShouldProcess($Identity, "Convertir la boite en shared mailbox"))
        {
            $Mailbox = Get-Mailbox `
                -Identity $Identity `
                -ErrorAction Stop

            if ($Mailbox.RecipientTypeDetails -ne "SharedMailbox")
            {
                Set-Mailbox `
                    -Identity $Mailbox.ExternalDirectoryObjectId `
                    -Type Shared `
                    -ErrorAction Stop
            }
            else
            {
                Write-Host "La boite est deja une shared mailbox : $Identity"
            }

            $Mailbox = Get-Mailbox `
                -Identity $Mailbox.ExternalDirectoryObjectId `
                -ErrorAction Stop
        }
        else
        {
            $Mailbox = Get-Mailbox -Identity $Identity -ErrorAction Stop
        }

        $DeletionDate = $DepartureDate.Date.AddMonths($RetentionMonths)
        $OOOStart = if ($DepartureDate.Date -gt (Get-Date).Date)
        {
            $DepartureDate.Date
        }
        else
        {
            (Get-Date)
        }

        if ($PSCmdlet.ShouldProcess($Identity, "Configurer le message OOO jusqu'au $($DeletionDate.ToString('yyyy-MM-dd'))"))
        {
            Set-MailboxAutoReplyConfiguration `
                -Identity $Mailbox.ExternalDirectoryObjectId `
                -AutoReplyState Scheduled `
                -StartTime $OOOStart `
                -EndTime $DeletionDate `
                -InternalMessage $OOOText `
                -ExternalMessage $OOOText `
                -ExternalAudience All `
                -ErrorAction Stop
        }

        foreach ($Delegate in $Delegates)
        {
            $Delegate = $Delegate.Trim()
            if ([string]::IsNullOrWhiteSpace($Delegate))
            {
                continue
            }

            if ($PSCmdlet.ShouldProcess($Identity, "Ajouter l'acces delegue pour $Delegate"))
            {
                $ExistingPermission = Get-MailboxPermission `
                    -Identity $Mailbox.ExternalDirectoryObjectId `
                    -User $Delegate `
                    -ErrorAction SilentlyContinue

                if (!$ExistingPermission -or
                    $ExistingPermission.AccessRights -notcontains "FullAccess")
                {
                    Add-MailboxPermission `
                        -Identity $Mailbox.ExternalDirectoryObjectId `
                        -User $Delegate `
                        -AccessRights FullAccess `
                        -InheritanceType All `
                        -ErrorAction Stop
                }

                Set-Mailbox `
                    -Identity $Mailbox.ExternalDirectoryObjectId `
                    -GrantSendOnBehalfTo @{add=$Delegate} `
                    -ErrorAction Stop
            }
        }

        $SignInBlocked = $false

        if ($BlockSignIn)
        {
            Import-Module Microsoft.Graph.Users

            if ($hasAppId)
            {
                Connect-MgGraph `
                    -TenantId $TenantId `
                    -ClientId $AppId `
                    -CertificateThumbprint $CertificateThumbprint `
                    -NoWelcome `
                    -ErrorAction Stop
            }
            else
            {
                Connect-MgGraph `
                    -Scopes "User.ReadWrite.All" `
                    -NoWelcome `
                    -ErrorAction Stop
            }

            if ($PSCmdlet.ShouldProcess($Mailbox.UserPrincipalName, "Bloquer la connexion Microsoft Entra"))
            {
                Set-MgUser `
                    -UserId $Mailbox.UserPrincipalName `
                    -AccountEnabled:$false `
                    -ErrorAction Stop

                $SignInBlocked = $true
            }

            Disconnect-MgGraph | Out-Null
        }

        if (!$WhatIfPreference)
        {
            $State = [ordered]@{
                Identity = $Mailbox.UserPrincipalName
                MailboxGuid = $Mailbox.ExternalDirectoryObjectId
                DepartureDate = $DepartureDate.Date.ToString("yyyy-MM-dd")
                DeletionDate = $DeletionDate.ToString("yyyy-MM-dd")
                Status = "SharedMailboxPrepared"
                OOOStart = $OOOStart.ToString("yyyy-MM-ddTHH:mm:ss")
                OOOEnd = $DeletionDate.ToString("yyyy-MM-ddTHH:mm:ss")
                SignInBlocked = $SignInBlocked
                BackupStatus = "PendingVeeamValidation"
                BackupVerifiedDate = $null
                Delegates = @($Delegates)
                UpdatedAt = (Get-Date).ToString("yyyy-MM-ddTHH:mm:ss")
            }
            if (![string]::IsNullOrWhiteSpace($InputFile))
            {
                $State["LastName"] = $Request.LastName
                $State["FirstName"] = $Request.FirstName
            }

            $StateDirectory = Split-Path -Parent $StateFile
            if (![string]::IsNullOrWhiteSpace($StateDirectory) -and !(Test-Path $StateDirectory))
            {
                New-Item -ItemType Directory -Path $StateDirectory -Force | Out-Null
            }

            $States = @()
            if (Test-Path $StateFile)
            {
                $ExistingData = Get-Content -Path $StateFile -Raw
                if (![string]::IsNullOrWhiteSpace($ExistingData))
                {
                    $States = @($ExistingData | ConvertFrom-Json)
                }
            }

            $States = @($States | Where-Object {
                $_.MailboxGuid -ne $Mailbox.ExternalDirectoryObjectId
            })
            $States += [PSCustomObject]$State

            $States |
            ConvertTo-Json -Depth 5 |
            Set-Content -Path $StateFile -Encoding UTF8

            Write-Host ""
            Write-Host "Boite preparee : $($Mailbox.UserPrincipalName)"
            Write-Host "Suppression prevue : $($DeletionDate.ToString('yyyy-MM-dd'))"
            Write-Host "Etat enregistre : $StateFile"
            Write-Host "Sauvegarde Veeam : a declencher puis a verifier"
            Write-Host ""
        }
    }
}
finally
{
    try
    {
        Disconnect-ExchangeOnline -Confirm:$false -ErrorAction SilentlyContinue
    }
    catch
    {
    }
}
