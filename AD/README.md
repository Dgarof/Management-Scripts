# Cleanup des ordinateurs Active Directory inactifs

Ces scripts traitent les comptes ordinateur **Active Directory local** qui
n'ont pas de `LastLogonTimestamp` récent. Le seuil par défaut est de 180 jours.
Ils ne modifient pas les scripts Intune existants.

## Prérequis

- Windows PowerShell avec le module **ActiveDirectory** (RSAT).
- Module `Microsoft.Graph.Identity.DirectoryManagement` pour l'audit.
- Droit de lecture sur AD et permissions Microsoft Graph déléguées
  `Device.Read.All` et `Directory.Read.All` pour l'audit Entra.
- Depuis une machine hors domaine, accès réseau/DNS à un contrôleur de domaine
  et compte AD autorisé en lecture. Passez ses identifiants avec `-ADCredential`
  et indiquez le contrôleur avec `-ADServer`.
- Droit de suppression des comptes ordinateur concernés pour le script de
  suppression.

## 1. Auditer

Depuis le dossier `AD` :

```powershell
.\Audit-StaleADComputers.ps1
```

Le rapport est créé dans le dossier `AD`. Le seuil et le périmètre AD sont
paramétrables :

```powershell
.\Audit-StaleADComputers.ps1 -DaysInactive 180
.\Audit-StaleADComputers.ps1 -SearchBase "OU=Workstations,DC=contoso,DC=com"
.\Audit-StaleADComputers.ps1 -OutputPath "C:\Reports\StaleADComputers.csv"
```

Le CSV est délimité par des points-virgules pour s'afficher correctement dans
Excel avec les paramètres régionaux français. Le script de suppression détecte
également les anciens rapports délimités par des virgules.

Depuis une machine qui n'est pas jointe au domaine, fournissez un compte AD et
le nom DNS d'un contrôleur de domaine :

```powershell
$ADCredential = Get-Credential
.\Audit-StaleADComputers.ps1 `
    -ADServer "dc01.contoso.com" `
    -ADCredential $ADCredential
```

À l'invite, saisissez par exemple `CONTOSO\compte` ou
`compte@contoso.com`. Sans `-ADCredential`, le script conserve l'identité
Windows courante. La connexion Microsoft Graph reste distincte et demande
également un compte disposant de la permission déléguée `Device.Read.All`.
Les relations `registeredOwners` et `registeredUsers` nécessitent aussi
`Directory.Read.All`.

L'audit ne réalise aucune modification. Le filtre LDAP limite déjà les
résultats aux ordinateurs anciens ou sans date connue ; ceux-ci sont classés
comme `Inactif` ou `A vérifier - aucune date de dernière connexion`.
Seules les lignes `Inactif` sont éligibles au script de suppression.

### Rapprochement Entra

- Le SID de l'ordinateur AD est comparé à
  `onPremisesSecurityIdentifier` : c'est la correspondance forte utilisée pour
  repérer un appareil Hybrid Join.
- Le nom d'affichage Entra est comparé au nom de l'ordinateur AD pour repérer
  un appareil `AzureAd` en plus de l'appareil Hybrid Join rapproché par SID.
- Le rapport ne conserve que les paires **Entra Join (`AzureAd`) / Hybrid Join
  (`ServerAd`)** pour lesquelles un utilisateur est présent dans
  `registeredOwners` ou `registeredUsers` d'au moins un des deux appareils.
  La colonne `EntraAssignedUsers` précise le type de jointure et l'UPN trouvé.
- La recherche AD est effectuée côté contrôleur de domaine via un filtre LDAP
  sur `lastLogonTimestamp`. Seuls les ordinateurs `W*` plus anciens que le seuil
  ou dépourvus de date de connexion sont rapatriés.
- Cette détection reste indicative : des noms identiques ou des utilisateurs
  associés ne prouvent pas que les deux objets représentent le même appareil
  physique.
- L'absence de correspondance Entra n'empêche pas la présence du compte dans
  AD ; le statut `AD seul présumé` reste à confirmer et ne justifie pas à lui
  seul la suppression d'un objet cloud.

## 2. Examiner le rapport

Avant toute suppression, vérifiez les noms, SID, OU, dernière activité et
colonnes `EntraStatus`, `EntraPotentialJoinDuplicate` et `EntraMatchMethod`.
Les colonnes issues d'Active Directory portent le préfixe `AD` et celles
issues d'Entra ID le préfixe `Entra`.
Vérifiez également les objets signalés par nom seul dans le portail Entra.

`LastLogonTimestamp` est répliqué entre contrôleurs de domaine et peut être
retardé de plusieurs jours. Il est donc adapté à une présélection à 180 jours,
pas à une preuve d'activité à la minute. Les objets sans date connue sont
conservés pour vérification manuelle.

## 3. Supprimer des comptes ordinateur AD

Le script de suppression est en aperçu par défaut :

```powershell
.\Remove-StaleADComputers.ps1 -AuditFile .\StaleADComputers-AAAAMMJJ-HHMMSS.csv
```

Pour autoriser les suppressions, ajoutez `-Execute`. Chaque objet est revalidé
par son GUID, son SID et sa dernière activité actuelle. `-WhatIf` permet de
vérifier le résultat sans modification :

```powershell
.\Remove-StaleADComputers.ps1 `
    -AuditFile .\StaleADComputers-AAAAMMJJ-HHMMSS.csv `
    -Execute `
    -WhatIf
```

Exécution réelle :

```powershell
.\Remove-StaleADComputers.ps1 `
    -AuditFile .\StaleADComputers-AAAAMMJJ-HHMMSS.csv `
    -Execute
```

Le script demande confirmation pour chaque suppression (sauf utilisation
explicite de `-Confirm:$false`). Il ne supprime **aucun appareil Entra**.
Supprimer un compte AD synchronisé peut entraîner des changements ultérieurs
dans Entra via Entra Connect ; contrôlez les règles et la corbeille Entra de
votre organisation avant l'opération.

## Limites

- Les correspondances par nom sont indicatives : les noms peuvent être
  réutilisés ou dupliqués.
- La suppression par ce script porte uniquement sur les objets ordinateur AD.
- Les objets Hybrid Join et Entra Join doivent être examinés et, si nécessaire,
  traités séparément selon les règles de synchronisation et de rétention.
- Conservez le CSV d'audit pour la traçabilité avant d'exécuter une suppression.
