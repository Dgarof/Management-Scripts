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
    [string]$OwnerThree = "Mathieu Guilbault",

    [Parameter()]
    [string]$GroupIdentity = "g.exch.CHURN-RedirectionToSalesForce"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if (-not (Get-Module -ListAvailable -Name ExchangeOnlineManagement)) {
    throw "Le module ExchangeOnlineManagement n'est pas installe. Installez-le avec: Install-Module ExchangeOnlineManagement -Scope CurrentUser"
}

Import-Module ExchangeOnlineManagement

 $connection = Get-ConnectionInformation -ErrorAction SilentlyContinue

if (-not $connection) {
    Connect-ExchangeOnline
    $connection = Get-ConnectionInformation -ErrorAction SilentlyContinue
}

if ([string]::IsNullOrWhiteSpace($MyIdentity)) {
    $MyIdentity = [Environment]::GetEnvironmentVariable("USERPRINCIPALNAME")
}

if ([string]::IsNullOrWhiteSpace($MyIdentity) -and $connection) {
    $activeConnection = @($connection)[0]

    foreach ($propertyName in @("UserPrincipalName", "Account", "UserIdentity", "Identity", "UPN")) {
        $property = $activeConnection.PSObject.Properties[$propertyName]
        if ($property -and -not [string]::IsNullOrWhiteSpace([string]$property.Value)) {
            $MyIdentity = [string]$property.Value
            break
        }
    }

    if ([string]::IsNullOrWhiteSpace($MyIdentity)) {
        foreach ($property in $activeConnection.PSObject.Properties) {
            $value = [string]$property.Value
            if ($property.Name -match "User|Account|Principal|Identity" -and
                $value -match "^[^@]+@[^@]+$") {
                $MyIdentity = $value
                break
            }
        }
    }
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

    if (-not $recipient -and $Identity -match '^([^@]+)@lectra33\.onmicrosoft\.com$') {
        $lectraIdentity = "$($Matches[1])@lectra.com"
        $recipient = Get-Recipient -Identity $lectraIdentity -ErrorAction SilentlyContinue |
            Select-Object -First 1
    }

    if (-not $recipient -and $Identity -notmatch '@') {
        $escapedIdentity = $Identity.Replace("'", "''")
        $recipient = Get-Recipient `
            -Filter "DisplayName -eq '$escapedIdentity'" `
            -ErrorAction SilentlyContinue |
            Select-Object -First 1
    }

    if (-not $recipient -and $Identity -notmatch '@') {
        $recipient = Get-Recipient `
            -Anr $Identity `
            -ErrorAction SilentlyContinue |
            Where-Object { $_.RecipientType -match "UserMailbox|MailUser" } |
            Select-Object -First 1
    }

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

$unifiedGroup = Get-UnifiedGroup -Identity $GroupIdentity -ErrorAction SilentlyContinue |
    Select-Object -First 1

if (-not $unifiedGroup) {
    $distributionGroup = Get-DistributionGroup -Identity $GroupIdentity -ErrorAction SilentlyContinue |
        Select-Object -First 1
}

if (-not $unifiedGroup -and -not $distributionGroup) {
    throw "Impossible de resoudre le groupe ""$GroupIdentity""."
}

$mailboxes = @(
    [PSCustomObject]@{ Name = "Churn Vietnam"; Alias = "churn.vietnam"; SmtpAddress = "churn.vietnam@lectra.com" }
<#
 # {    [PSCustomObject]@{ Name = "Churn Japan"; Alias = "churn.japan"; SmtpAddress = "churn.japan@lectra.com" }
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
    [PSCustomObject]@{ Name = "Churn EMEA"; Alias = "churn.emea"; SmtpAddress = "churn.emea@lectra.com" }:Enter a comment or description}
#>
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

    if ($PSCmdlet.ShouldProcess("$($mailboxInfo.SmtpAddress)", "Ajouter au groupe $GroupIdentity")) {
        if ($unifiedGroup) {
            $members = Get-UnifiedGroupLinks `
                -Identity $unifiedGroup.ExternalDirectoryObjectId `
                -LinkType Members `
                -ErrorAction SilentlyContinue

            $isMember = $members |
                Where-Object {
                    $_.ExternalDirectoryObjectId -eq $mailbox.ExternalDirectoryObjectId -or
                    $_.PrimarySmtpAddress -eq $mailboxInfo.SmtpAddress
                } |
                Select-Object -First 1

            if (-not $isMember) {
                Add-UnifiedGroupLinks `
                    -Identity $unifiedGroup.ExternalDirectoryObjectId `
                    -LinkType Members `
                    -Links $mailbox.ExternalDirectoryObjectId `
                    -ErrorAction Stop
            }
        }
        else {
            $members = Get-DistributionGroupMember `
                -Identity $distributionGroup.ExternalDirectoryObjectId `
                -ErrorAction SilentlyContinue

            $isMember = $members |
                Where-Object {
                    $_.ExternalDirectoryObjectId -eq $mailbox.ExternalDirectoryObjectId -or
                    $_.PrimarySmtpAddress -eq $mailboxInfo.SmtpAddress
                } |
                Select-Object -First 1

            if (-not $isMember) {
                Add-DistributionGroupMember `
                    -Identity $distributionGroup.ExternalDirectoryObjectId `
                    -Member $mailbox.ExternalDirectoryObjectId `
                    -ErrorAction Stop
            }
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
        Details = "Proprietaires: 3; acces complet: 1; groupe: $GroupIdentity; reception interne authentifiee"
    }
}

$results | Format-Table -AutoSize
