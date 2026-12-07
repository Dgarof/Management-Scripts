<#
.SYNOPSIS
Detache les boites partagees approuvees lorsque leur echeance est atteinte.

.DESCRIPTION
Lit EmployeeLeaverState.json et ne traite que les entrees ApprovedForDeletion
dont la sauvegarde est verifiee et dont la date de suppression est atteinte.
Disable-Mailbox detache la boite tout en conservant le compte utilisateur.
L'operation reste en simulation sauf si -Execute est fourni.

.PARAMETER StateFile
Fichier JSON d'etat produit par Start-EmployeeLeaverMailbox.ps1.

.PARAMETER Execute
Autorise l'execution de Disable-Mailbox apres les controles et ShouldProcess.

.PARAMETER Organization
Domaine Exchange Organisation necessaire pour la connexion app-only.

.PARAMETER AppId
Application ID Microsoft Entra pour une connexion automatisee.

.PARAMETER CertificateThumbprint
Empreinte du certificat utilise pour la connexion app-only.

.EXAMPLE
.\Remove-EmployeeLeaverMailbox.ps1 -StateFile ".\EmployeeLeaverState.json"

.EXAMPLE
.\Remove-EmployeeLeaverMailbox.ps1 `
    -StateFile ".\EmployeeLeaverState.json" `
    -Execute

.NOTES
La commande conserve le compte utilisateur Entra. Elle ne purge pas
immediatement les donnees de boite conservees par la retention Exchange.
#>

[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = "High")]
param(
    [string]$StateFile = ".\EmployeeLeaverState.json",

    [switch]$Execute,

    [string]$Organization,

    [string]$AppId,

    [string]$CertificateThumbprint
)

$ErrorActionPreference = "Stop"

if (!(Test-Path -LiteralPath $StateFile -PathType Leaf))
{
    throw "State file not found: $StateFile"
}

$StateFile = (Resolve-Path -LiteralPath $StateFile).Path
$StateJson = Get-Content -LiteralPath $StateFile -Raw
if ([string]::IsNullOrWhiteSpace($StateJson))
{
    throw "State file is empty: $StateFile"
}

try
{
    $States = @($StateJson | ConvertFrom-Json -ErrorAction Stop)
}
catch
{
    throw "Unable to parse state file '$StateFile': $($_.Exception.Message)"
}

if ($States.Count -eq 0)
{
    throw "State file contains no records: $StateFile"
}

$hasAppId = ![string]::IsNullOrWhiteSpace($AppId)
$hasCertificate = ![string]::IsNullOrWhiteSpace($CertificateThumbprint)
$hasOrganization = ![string]::IsNullOrWhiteSpace($Organization)

if (($hasAppId -or $hasCertificate -or $hasOrganization) -and
    !($hasAppId -and $hasCertificate -and $hasOrganization))
{
    throw "App-only: -Organization, -AppId and -CertificateThumbprint must be supplied together."
}

$Today = (Get-Date).Date
$Candidates = @()
$SeenMailboxGuids = @{}

for ($Index = 0; $Index -lt $States.Count; $Index++)
{
    $State = $States[$Index]
    if ($State.Status -ne "ApprovedForDeletion")
    {
        continue
    }

    $RowNumber = $Index + 1
    $DeletionDate = [datetime]::MinValue
    $IsValidDeletionDate = [datetime]::TryParseExact(
        [string]$State.DeletionDate,
        "yyyy-MM-dd",
        [Globalization.CultureInfo]::InvariantCulture,
        [Globalization.DateTimeStyles]::None,
        [ref]$DeletionDate
    )
    if (!$IsValidDeletionDate)
    {
        throw "Invalid DeletionDate in state record $RowNumber. Use yyyy-MM-dd."
    }

    if ($DeletionDate.Date -gt $Today)
    {
        continue
    }

    if ($State.BackupStatus -ne "Verified")
    {
        throw "State record $RowNumber is due but BackupStatus is not Verified."
    }

    $BackupVerifiedDate = [datetime]::MinValue
    $IsValidBackupDate = [datetime]::TryParseExact(
        [string]$State.BackupVerifiedDate,
        "yyyy-MM-dd",
        [Globalization.CultureInfo]::InvariantCulture,
        [Globalization.DateTimeStyles]::None,
        [ref]$BackupVerifiedDate
    )
    if (!$IsValidBackupDate -or $BackupVerifiedDate.Date -gt $Today)
    {
        throw "Invalid or future BackupVerifiedDate in state record $RowNumber."
    }

    if ([string]::IsNullOrWhiteSpace([string]$State.Identity) -or
        [string]::IsNullOrWhiteSpace([string]$State.MailboxGuid) -or
        [string]::IsNullOrWhiteSpace([string]$State.ApprovalReference))
    {
        throw "State record $RowNumber is missing Identity, MailboxGuid or ApprovalReference."
    }

    $MailboxGuid = [guid]::Empty
    if (![guid]::TryParse([string]$State.MailboxGuid, [ref]$MailboxGuid))
    {
        throw "Invalid MailboxGuid in state record $RowNumber."
    }

    $MailboxGuidKey = $MailboxGuid.ToString()
    if ($SeenMailboxGuids.ContainsKey($MailboxGuidKey))
    {
        throw "Duplicate MailboxGuid in eligible state records: $MailboxGuidKey"
    }

    $SeenMailboxGuids[$MailboxGuidKey] = $true
    $Candidates += [PSCustomObject]@{
        State = $State
        Identity = [string]$State.Identity
        MailboxGuid = $MailboxGuidKey
    }
}

if ($Candidates.Count -eq 0)
{
    Write-Host "Aucune boite approuvee et echeante a traiter."
    return
}

if (!(Get-Module -ListAvailable -Name ExchangeOnlineManagement))
{
    throw "The ExchangeOnlineManagement module is required. Install-Module ExchangeOnlineManagement"
}

Import-Module ExchangeOnlineManagement

$Connected = $false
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
    $Connected = $true

    $ValidatedCandidates = @()
    foreach ($Candidate in $Candidates)
    {
        $Mailbox = Get-Mailbox `
            -Identity $Candidate.MailboxGuid `
            -ErrorAction Stop

        if ([string]$Mailbox.ExternalDirectoryObjectId -ne $Candidate.MailboxGuid)
        {
            throw "MailboxGuid mismatch for '$($Candidate.Identity)'. No action was taken."
        }

        if ($Mailbox.UserPrincipalName -ne $Candidate.Identity)
        {
            throw "UserPrincipalName mismatch for '$($Candidate.Identity)'. No action was taken."
        }

        if ($Mailbox.RecipientTypeDetails -ne "SharedMailbox")
        {
            throw "Mailbox '$($Candidate.Identity)' is not a SharedMailbox. No action was taken."
        }

        $ValidatedCandidates += [PSCustomObject]@{
            Candidate = $Candidate
            Mailbox = $Mailbox
        }
    }

    foreach ($Validated in $ValidatedCandidates)
    {
        $Candidate = $Validated.Candidate
        $Mailbox = $Validated.Mailbox

        if (!$Execute)
        {
            Write-Host "Eligible (simulation): $($Candidate.Identity)"
            continue
        }

        if ($PSCmdlet.ShouldProcess(
            $Candidate.Identity,
            "Detacher la boite Exchange et conserver le compte utilisateur"
        ))
        {
            Disable-Mailbox `
                -Identity $Candidate.MailboxGuid `
                -Confirm:$false `
                -ErrorAction Stop

            $Candidate.State.Status = "MailboxDisabled"
            $DisabledAt = (Get-Date).ToString("yyyy-MM-ddTHH:mm:ss")
            $Candidate.State | Add-Member `
                -NotePropertyName DisabledAt `
                -NotePropertyValue $DisabledAt `
                -Force
            $Candidate.State.UpdatedAt = $DisabledAt

            $TemporaryFile = "$StateFile.$([guid]::NewGuid().ToString()).tmp"
            try
            {
                $UpdatedJson = ConvertTo-Json -InputObject $States -Depth 10
                Set-Content -LiteralPath $TemporaryFile -Value $UpdatedJson -Encoding UTF8
                Move-Item -LiteralPath $TemporaryFile -Destination $StateFile -Force
            }
            finally
            {
                if (Test-Path -LiteralPath $TemporaryFile)
                {
                    Remove-Item -LiteralPath $TemporaryFile -ErrorAction Stop
                }
            }

            Write-Host "Boite detachee; compte utilisateur conserve : $($Candidate.Identity)"
        }
    }

    if (!$Execute)
    {
        Write-Host "Simulation terminee. Ajouter -Execute pour effectuer les actions approuvees."
    }
}
finally
{
    if ($Connected)
    {
        try
        {
            Disconnect-ExchangeOnline -Confirm:$false -ErrorAction Stop
        }
        catch
        {
            Write-Warning "Unable to disconnect from Exchange Online: $($_.Exception.Message)"
        }
    }
}
