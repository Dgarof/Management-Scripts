# Audit-StaleDevices.ps1

`Audit-StaleDevices.ps1` identifie les appareils Intune et Windows Autopilot
qui n'ont pas communiqué depuis une période donnée. Le script effectue un
audit seul : il ne supprime, ne retire et ne désactive aucun appareil.

Le rapport est écrit dans `PendingDeletion.csv` et peut ensuite être vérifié
avant toute action de suppression.

## Prérequis

- PowerShell avec le module Microsoft.Graph installé.
- Une connexion Microsoft Entra autorisée à interroger Microsoft Intune.
- Dossiers et fichiers accessibles en écriture depuis le dossier courant.

Les autorisations demandées à Microsoft Graph sont :

- `DeviceManagementManagedDevices.Read.All`
- `DeviceManagementServiceConfig.Read.All`
- `Directory.Read.All`
- `User.Read.All`

Si Microsoft Graph n'est pas installé :

```powershell
Install-Module Microsoft.Graph -Scope CurrentUser
```

## Utilisation

Depuis le dossier `Intune`, exécutez :

```powershell
.\Audit-StaleDevices.ps1
```

Le seuil par défaut est de 730 jours d'inactivité.

Pour utiliser un autre seuil :

```powershell
.\Audit-StaleDevices.ps1 -DaysInactive 365
```

Afficher l'aide intégrée :

```powershell
Get-Help .\Audit-StaleDevices.ps1 -Full
```

## Fonctionnement

1. Le script demande une connexion Microsoft Graph avec les autorisations
   nécessaires.
2. Il charge les exclusions depuis `ExcludedUsers.csv`.
3. Il récupère tous les appareils Intune enregistrés.
4. Il récupère tous les identités Windows Autopilot.
5. Il calcule la date limite : date du jour moins `-DaysInactive`.
6. Il ajoute au rapport les appareils Intune dont
   `LastSyncDateTime` est antérieur à la date limite.
7. Il ajoute les appareils Autopilot non liés à un appareil géré dont
   `LastContactedDateTime` est antérieur à la date limite.
8. Il vérifie le compte Microsoft Entra associé à chaque appareil.
9. Il exporte le résultat dans `PendingDeletion.csv`.

## Paramètres

| Paramètre | Type | Défaut | Description |
|---|---:|---:|---|
| `DaysInactive` | Entier | `730` | Nombre de jours sans communication requis pour être considéré inactif |

Exemple :

```powershell
.\Audit-StaleDevices.ps1 -DaysInactive 180
```

## Fichiers utilisés

### ExcludedUsers.csv

Ce fichier doit exister dans le dossier depuis lequel le script est lancé.
Il contient les utilisateurs dont les appareils ne doivent pas être proposés
comme candidats.

Format attendu :

```csv
UserPrincipalName,Reason,EndDate
jane.doe@contoso.com,Appareil temporaire,31/12/2026
```

| Colonne | Obligatoire | Description |
|---|---:|---|
| `UserPrincipalName` | Oui | UPN exact de l'utilisateur à exclure |
| `Reason` | Oui | Motif enregistré dans le rapport |
| `EndDate` | Non | Informatif uniquement ; cette colonne est actuellement ignorée par le script |

Le script effectue une comparaison exacte de l'UPN. Les espaces et les
majuscules/minuscules peuvent empêcher une correspondance.

### PendingDeletion.csv

Ce fichier est remplacé à chaque exécution et contient le dernier rapport
d'audit.

| Colonne | Description |
|---|---|
| `DeviceType` | `Intune` ou `Autopilot` |
| `DeviceId` | Identifiant Graph de l'appareil |
| `DeviceName` | Nom Intune ou nom de l'enregistrement Autopilot |
| `UserPrincipal` | UPN affecté à l'appareil |
| `LastSync` | Dernière synchronisation Intune ou dernier contact Autopilot |
| `Status` | Résultat de l'audit |
| `Reason` | Motif associé au statut |
| `DetectionDate` | Date et heure de l'audit |
| `AutopilotDeviceIds` | Identifiants Autopilot associés, séparés par des points-virgules |

## Statuts

| Statut | Signification |
|---|---|
| `Exclure` | L'UPN figure dans `ExcludedUsers.csv` |
| `A supprimer` | Aucun utilisateur affecté, utilisateur introuvable ou compte désactivé |
| `A vérifier` | Un compte actif est associé à l'appareil |

## Correspondance des appareils

Pour associer un appareil Intune à son identité Autopilot, le script vérifie
dans cet ordre :

1. `ManagedDeviceId`
2. `AzureAdDeviceId` / `AzureActiveDirectoryDeviceId`
3. `SerialNumber`

Un appareil Autopilot déjà relié à un appareil Intune est ignoré lors de la
section dédiée aux appareils Autopilot non gérés afin d'éviter les doublons.

## Sortie console

À la fin de l'exécution, le script affiche :

- le nombre d'utilisateurs exclus chargés ;
- le chemin du rapport généré ;
- un tableau du nombre d'appareils par statut ;
- un avertissement indiquant qu'aucune suppression n'a été effectuée.

## Exécution recommandée

1. Placez-vous dans le dossier `Intune`.
2. Vérifiez ou mettez à jour `ExcludedUsers.csv`.
3. Exécutez l'audit avec le seuil adapté à la politique interne.
4. Examinez `PendingDeletion.csv`.
5. Vérifiez manuellement les appareils `A vérifier`.
6. Utilisez uniquement les processus autorisés pour toute action ultérieure,
   par exemple le script `Remove-StaleDevices.ps1`.

## Comportements et limites

- Les appareils sans date de synchronisation ou de dernier contact sont ignorés.
- Les appareils ayant communiqué après la date limite sont ignorés.
- Une erreur de résolution d'utilisateur est actuellement considérée comme
  une raison de suppression potentielle, avec le motif
  `Utilisateur introuvable`.
- Le script ne conserve pas automatiquement l'historique des précédents
  rapports : chaque exécution remplace `PendingDeletion.csv`.
- Le script ne planifie pas seul le lancement périodique de l'audit.

## Script associé

- [Remove-StaleDevices.ps1](./Remove-StaleDevices.ps1) : utilise
  `PendingDeletion.csv` pour préparer puis effectuer une suppression avec
  confirmations.
