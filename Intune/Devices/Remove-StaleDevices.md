# Remove-StaleDevices.ps1

`Remove-StaleDevices.ps1` revalide les candidats présents dans
`PendingDeletion.csv`, applique une période de grâce, puis supprime les
appareils Microsoft Intune et Windows Autopilot éligibles après confirmation.

Le script est destructif. Il doit être utilisé uniquement après examen du
rapport produit par `Audit-StaleDevices.ps1`.

## Prérequis

- PowerShell avec le module Microsoft.Graph installé.
- Une connexion Microsoft Entra autorisée à modifier les appareils.
- [PendingDeletion.csv](./PendingDeletion.csv) présent dans le dossier courant.

Les autorisations demandées à Microsoft Graph sont :

- `DeviceManagementManagedDevices.ReadWrite.All`
- `DeviceManagementServiceConfig.ReadWrite.All`
- `Directory.Read.All`
- `User.Read.All`

Si Microsoft Graph n'est pas installé :

```powershell
Install-Module Microsoft.Graph -Scope CurrentUser
```

## Utilisation

Depuis le dossier `Intune`, exécutez :

```powershell
.\Remove-StaleDevices.ps1
```

La période de grâce par défaut est de 30 jours.

Pour utiliser une autre période :

```powershell
.\Remove-StaleDevices.ps1 -GracePeriodDays 60
```

Afficher l'aide intégrée :

```powershell
Get-Help .\Remove-StaleDevices.ps1 -Full
```

## Paramètres

| Paramètre | Type | Défaut | Description |
|---|---:|---:|---|
| `GracePeriodDays` | Entier | `30` | Nombre minimum de jours depuis `DetectionDate` avant la suppression |

## Fonctionnement

1. Le script vérifie que `PendingDeletion.csv` existe.
2. Il ouvre une connexion Microsoft Graph avec les droits de lecture-écriture.
3. Il charge toutes les identités Windows Autopilot.
4. Il parcourt uniquement les lignes dont `Status` vaut `A supprimer`.
5. Il calcule l'âge de la détection :
   date du jour moins `DetectionDate`.
6. Il ignore les appareils encore dans la période de grâce.
7. Il vérifie que l'appareil Intune ou Autopilot existe toujours.
8. Il revalide l'utilisateur associé :
   compte désactivé, utilisateur absent ou utilisateur introuvable.
9. Il affiche la liste des appareils encore éligibles.
10. Il demande une première confirmation puis la saisie exacte de `DELETE`.
11. Il crée un fichier de sauvegarde daté.
12. Il supprime les identités Autopilot associées puis l'appareil Intune.

## Critères d'éligibilité

Une ligne du rapport est étudiée seulement si toutes les conditions suivantes
sont vraies :

- `Status` vaut exactement `A supprimer`.
- `DetectionDate` a au moins `GracePeriodDays` jours.
- L'appareil Intune ou Autopilot existe encore.
- L'utilisateur n'a pas été trouvé, n'a pas d'UPN ou son compte est désactivé.

Dans le contexte actuel du script, une erreur lors de la lecture du compte
utilisateur est également considérée comme admissible.

## Confirmations

Avant toute modification, le script affiche les appareils éligibles puis
demande :

```text
Continuer ? (O/N)
```

Une réponse autre que `O`, `o`, `Oui` ou `oui` annule l'opération.

Puis il demande :

```text
Tapez DELETE pour confirmer
```

Seule la valeur exacte `DELETE` autorise la suppression.

## Fichiers utilisés

### PendingDeletion.csv

Ce fichier doit être généré par `Audit-StaleDevices.ps1` et contient les
candidats à supprimer.

Les colonnes importantes sont :

| Colonne | Description |
|---|---|
| `DeviceType` | `Intune` ou `Autopilot` |
| `DeviceId` | Identifiant Graph de l'appareil |
| `DeviceName` | Nom d'affichage |
| `UserPrincipal` | UPN associé au moment de l'audit |
| `Status` | Statut initial calculé par l'audit |
| `DetectionDate` | Date à laquelle le candidat a été détecté |
| `AutopilotDeviceIds` | Identifiants Autopilot associés |

Les lignes `Exclure` et `A vérifier` sont ignorées.

### DeletedDevices-AAAAMMJJ-HHMMSS.csv

Avant les suppressions, le script crée une sauvegarde dans le dossier courant.

Format du nom :

```text
DeletedDevices-20261203-171118.csv
```

Cette sauvegarde contient :

- `DeviceType`
- `DeviceId`
- `ManagedDeviceId`
- `DeviceName`
- `UserPrincipal`
- `LastSync`
- `AutopilotDeviceIds`

Elle sert de trace opérationnelle, mais ne permet pas à elle seule de
restaurer automatiquement les appareils.

## Correspondance Intune / Autopilot

Pour un appareil Intune, le script cherche les identités Autopilot associées
avec les identifiants suivants :

1. `ManagedDeviceId`
2. `AzureAdDeviceId`
3. `SerialNumber`

Tous les identifiants Autopilot associés peuvent être supprimés avant
l'appareil Intune.

Pour une ligne de type `Autopilot`, le script recherche directement
l'identité dont l'ID correspond à `DeviceId`.

## Résultats console

Chaque appareil supprimé avec succès affiche :

```text
[OK] NOM_APPAREIL (Intune)
```

Les erreurs individuelles ne bloquent pas nécessairement les autres appareils.
Le script affiche des avertissements distincts pour :

- une identité Autopilot introuvable ;
- une erreur lors de la suppression Autopilot ;
- un appareil Intune introuvable ;
- une erreur lors de la suppression Intune.

Après le traitement, il affiche :

```text
Suppression terminée.
```

## Sortie en cas d'annulation

Si aucune ligne n'est éligible, le script affiche :

```text
Aucun appareil éligible à la suppression.
```

Si la première confirmation ou la saisie finale est refusée, il affiche
`Opération annulée.` sans créer de sauvegarde ni supprimer d'appareil.

## Gestion des erreurs

- Les appareils absents du tenant sont ignorés avec un avertissement.
- Une erreur de suppression Autopilot empêche l'affichage `[OK]` pour
  l'appareil concerné, même si la suppression Intune est ensuite tentée.
- Une erreur de suppression Intune est affichée puis le traitement continue
  avec l'appareil suivant.
- Il n'existe aucune procédure de rollback automatique.

## Limites

- Le script ne vérifie pas que l'appareil est resté inactif depuis l'audit :
  cette vérification est basée sur les données déjà présentes et sur l'état
  du compte utilisateur.
- Le script ne vérifie pas séparément l'ID de chaque appareil Intune après
  la suppression des identités Autopilot.
- Le rapport `PendingDeletion.csv` n'est pas modifié après la suppression ;
  il peut donc encore contenir les appareils supprimés lors d'une prochaine
  exécution.
- Le script peut considérer un compte comme éligible lorsqu'une requête
  Microsoft Graph échoue, notamment pour une erreur d'accès ou de résolution.
- Les suppressions et le fichier de sauvegarde utilisent les chemins relatifs
  du dossier courant.

## Séquence opérationnelle recommandée

1. Exécutez `Audit-StaleDevices.ps1`.
2. Vérifiez le contenu de `PendingDeletion.csv`.
3. Retirez ou corrigez les lignes qui ne doivent pas être supprimées.
4. Conservez une copie du rapport.
5. Exécutez `Remove-StaleDevices.ps1`.
6. Examinez la liste avant les confirmations.
7. Vérifiez le fichier `DeletedDevices-...csv`.
8. Contrôlez Microsoft Intune et Windows Autopilot après l'exécution.

## Script associé

- [Audit-StaleDevices.ps1](./Audit-StaleDevices.ps1) : produit le rapport
  `PendingDeletion.csv`.
