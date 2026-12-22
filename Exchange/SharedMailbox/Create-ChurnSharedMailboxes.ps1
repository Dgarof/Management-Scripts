<#
.SYNOPSIS
    Cree les boites partagees Churn demandees et configure leurs permissions.

.DESCRIPTION
    Cree les boites partagees, attribue les proprietaires, donne l'acces complet
    a l'utilisateur courant ou a celui indique par -MyIdentity, puis limite la
    reception aux expediteurs authentifies (utilisateurs internes).

.EXAMPLE
    .\Create-ChurnSharedMailboxes.ps1 -MyIdentity "prenom.nom@lectra.com"

.EXAMPLE
    .\Create-ChurnSharedMailboxes.ps1 -MyIdentity "prenom.nom@lectra.com" -WhatIf
#>

[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = "Medium")]
param(
    [Parameter()]
    [string]$MyIdentity,

    [Parameter()]
    [string]$OwnerOne = "Jean-Michel Benito",

    [Parameter()]
    [string]$OwnerTwo = "Jérôme Chartagnat",

    [Parameter()]
    [string]$OwnerThree = "Mathieu Guilbault"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if (-not (Get-Module -ListAvailable -Name ExchangeOnlineManagement)) {
    throw "Le module ExchangeOnlineManagement n'est pas installe. Installez-le avec: Install-Module ExchangeOnlineManagement -Scope CurrentUser"
}

Import-Module ExchangeOnlineManagement

if (-not (Get-ConnectionInformation -ErrorAction SilentlyContinue)) {
    Connect-ExchangeOnline
}

if ([string]::IsNullOrWhiteSpace($MyIdentity)) {
    $MyIdentity = [Environment]::GetEnvironmentVariable("USERPRINCIPALNAME")
}

if ([string]::IsNullOrWhiteSpace($MyIdentity)) {
    throw "Impossible de determiner votre identite. Executez le script avec -MyIdentity ""prenom.nom@lectra.com""."
}

function Resolve-RecipientIdentity {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Identity,

        [Parameter(Mandatory = $true)]
        [string]$Description
    )

    $recipient = Get-Recipient -Identity $Identity -ErrorAction SilentlyContinue |
        Select-Object -First 1

    if (-not $recipient) {
        throw "Impossible de resoudre $Description ""$Identity""."
    }

    return $recipient
}

$ownerRecipients = @(
    Resolve-RecipientIdentity -Identity $OwnerOne -Description "le proprietaire"
    Resolve-RecipientIdentity -Identity $OwnerTwo -Description "le proprietaire"
    Resolve-RecipientIdentity -Identity $OwnerThree -Description "le proprietaire"
)
$myRecipient = Resolve-RecipientIdentity -Identity $MyIdentity -Description "votre identite"

$mailboxes = @(
    [PSCustomObject]@{ Name = "Churn Vietnam"; Alias = "churn.vietnam"; SmtpAddress = "churn.vietnam@lectra.com" }
    [PSCustomObject]@{ Name = "Churn Japan"; Alias = "churn.japan"; SmtpAddress = "churn.japan@lectra.com" }
    [PSCustomObject]@{ Name = "Churn China"; Alias = "churn.china"; SmtpAddress = "churn.china@lectra.com" }
    [PSCustomObject]@{ Name = "Churn Korea"; Alias = "churn.korea"; SmtpAddress = "churn.korea@lectra.com" }
    [PSCustomObject]@{ Name = "Churn India"; Alias = "churn.india"; SmtpAddress = "churn.india@lectra.com" }
    [PSCustomObject]@{ Name = "Churn APAC"; Alias = "churn.apac"; SmtpAddress = "churn.apac@lectra.com" }
    [PSCustomObject]@{ Name = "Churn Italy"; Alias = "churn.italy"; SmtpAddress = "churn.italy@lectra.com" }
    [PSCustomObject]@{ Name = "Churn United Kingdom"; Alias = "churn.unitedkingdom"; SmtpAddress = "churn.unitedkingdom@lectra.com" }
    [PSCustomObject]@{ Name = "Churn France"; Alias = "churn.france"; SmtpAddress = "churn.france@lectra.com" }
    [PSCustomObject]@{ Name = "Churn Germany & Eastern Europe"; Alias = "churn.germany-easterneurope"; SmtpAddress = "churn.germany-easterneurope@lectra.com" }
    [PSCustomObject]@{ Name = "Churn Northern Europe"; Alias = "churn.northerneurope"; SmtpAddress = "churn.northerneurope@lectra.com" }
    [PSCustomObject]@{ Name = "Churn Iberia"; Alias = "churn.iberia"; SmtpAddress = "churn.iberia@lectra.com" }
    [PSCustomObject]@{ Name = "Churn EMEA"; Alias = "churn.emea"; SmtpAddress = "churn.emea@lectra.com" }
)

$results = foreach ($mailboxInfo in $mailboxes) {
    $mailbox = Get-Mailbox -Identity $mailboxInfo.SmtpAddress -ErrorAction SilentlyContinue |
        Select-Object -First 1

    if (-not $mailbox) {
        if ($PSCmdlet.ShouldProcess($mailboxInfo.SmtpAddress, "Creer la boite partagee")) {
            New-Mailbox `
                -Shared `
                -Name $mailboxInfo.Name `
                -DisplayName $mailboxInfo.Name `
                -Alias $mailboxInfo.Alias `
                -PrimarySmtpAddress $mailboxInfo.SmtpAddress `
                -ErrorAction Stop | Out-Null

            $retryCount = 0
            do {
                Start-Sleep -Seconds 5
                $mailbox = Get-Mailbox -Identity $mailboxInfo.SmtpAddress -ErrorAction SilentlyContinue |
                    Select-Object -First 1
                $retryCount++
            } while (-not $mailbox -and $retryCount -lt 24)
        }
    }

    if (-not $mailbox) {
        [PSCustomObject]@{
            Mailbox = $mailboxInfo.SmtpAddress
            Status = "NOT_CREATED"
            Details = "Boite inexistante ou non encore repliquee"
        }
        continue
    }

    foreach ($recipient in @($ownerRecipients + $myRecipient)) {
        if ($PSCmdlet.ShouldProcess("$($mailboxInfo.SmtpAddress) -> $($recipient.PrimarySmtpAddress)", "Attribuer FullAccess")) {
            $permission = Get-MailboxPermission `
                -Identity $mailbox.ExternalDirectoryObjectId `
                -User $recipient.ExternalDirectoryObjectId `
                -ErrorAction SilentlyContinue

            if (-not $permission -or $permission.AccessRights -notcontains "FullAccess") {
                Add-MailboxPermission `
                    -Identity $mailbox.ExternalDirectoryObjectId `
                    -User $recipient.ExternalDirectoryObjectId `
                    -AccessRights FullAccess `
                    -InheritanceType All `
                    -AutoMapping $true `
                    -ErrorAction Stop | Out-Null
            }
        }
    }

    foreach ($owner in $ownerRecipients) {
        if ($PSCmdlet.ShouldProcess("$($mailboxInfo.SmtpAddress) -> $($owner.PrimarySmtpAddress)", "Attribuer SendAs et SendOnBehalf")) {
            $sendAsPermission = Get-RecipientPermission `
                -Identity $mailbox.ExternalDirectoryObjectId `
                -Trustee $owner.PrimarySmtpAddress `
                -ErrorAction SilentlyContinue

            if (-not $sendAsPermission -or $sendAsPermission.AccessRights -notcontains "SendAs") {
                Add-RecipientPermission `
                    -Identity $mailbox.ExternalDirectoryObjectId `
                    -Trustee $owner.PrimarySmtpAddress `
                    -AccessRights SendAs `
                    -Confirm:$false `
                    -ErrorAction Stop | Out-Null
            }

            Set-Mailbox `
                -Identity $mailbox.ExternalDirectoryObjectId `
                -GrantSendOnBehalfTo @{ Add = $owner.PrimarySmtpAddress } `
                -ErrorAction Stop
        }
    }

    if ($PSCmdlet.ShouldProcess($mailboxInfo.SmtpAddress, "Limiter la reception aux expediteurs authentifies (internes)")) {
        Set-Mailbox `
            -Identity $mailbox.ExternalDirectoryObjectId `
            -RequireSenderAuthenticationEnabled $true `
            -ErrorAction Stop
    }

    [PSCustomObject]@{
        Mailbox = $mailboxInfo.SmtpAddress
        Status = "OK"
        Details = "Proprietaires: 3; acces complet: 1; reception interne authentifiee"
    }
}

$results | Format-Table -AutoSize
