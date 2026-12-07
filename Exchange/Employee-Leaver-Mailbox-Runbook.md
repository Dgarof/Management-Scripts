# Automatisation du depart d'un collaborateur

Ce processus gere la conversion de la boite utilisateur en boite partagee,
son archivage par Veeam et sa suppression trois mois apres le depart.

Il doit etre relie au workflow RH de sortie afin de demarrer uniquement
avec une approbation validee.

## Vue d'ensemble

| Etape | Action | Delai |
|---|---|---:|
| Depart | Bloquer la connexion, convertir en shared mailbox, configurer l'OOO | Jour 0 |
| Archivage | Declencher la sauvegarde Veeam et verifier sa restitution | Jour 0 |
| Verification | Replanifier la suppression | A J+90 |
| Suppression | Detacher la shared mailbox, conserver le compte utilisateur | A J+90 |

## Informations de traitement

Le workflow doit conserver au moins les informations suivantes :

| Champ | Exemple | Utilite |
|---|---|---|
| `UserPrincipalName` | `firstname.lastname@lectra.com` | Identite Exchange |
| `DepartureDate` | `2026-12-03` | Base du calendrier |
| `DeletionDate` | `2027-03-03` | Date planifiee |
| `Status` | `SharedMailboxPrepared` / `MailboxDisabled` | Suivi; passer a `ApprovedForDeletion` apres validation |
| `BackupStatus` | `Verified` | Sauvegarde validee avant approbation |
| `BackupVerifiedDate` | `2027-03-03` | Date de validation Veeam |
| `BackupJob` | `Lectra-Exchange-Production` | Job Veeam |
| `ApprovalReference` | `CHG-12345` | Trace d'approbation |

Un champ `MailboxGuid` doit etre ajoute apres la premiere execution afin
d'eviter de traiter une adresse reutilisee ou modifiee.

## Architecture recommandee

1. Microsoft Power Automate ou une Logic App recoit l'evenement RH.
2. Le workflow cree un enregistrement d'audit dans SharePoint ou Dataverse.
3. Azure Automation execute le script PowerShell avec une identite gerant les
   droits Exchange.
4. Une base ou une liste persistante conserve les dates et l'etat.
5. Azure Automation execute quotidiennement une verification des suppressions
   echeantes.
6. Veeam effectue sa sauvegarde avant toute suppression.
7. Un rapport est envoye aux administrateurs Exchange et RH.

Pour une installation locale, un serveur planificateur peut remplacer Azure
Automation. Il doit disposer d'un compte d'application non interactif,
certificat ou secret gere securisement.

## Autorisations requises

### Exchange Online

- Application avec permission app-only `Exchange.ManageAsApp`.
- Attribution du role Exchange approprié, par exemple
  `Recipient Management` ou un role RBAC dedie.
- Installation du module `ExchangeOnlineManagement`.

### Microsoft Entra

Si le script utilise Microsoft Graph pour bloquer ou desactiver le compte :

- `User.ReadWrite.All`
- Eventuellement `Directory.ReadWrite.All`

La gestion des comptes doit etre limitee par une approche du moindre privilege.

### Veeam

Des privileges Veeam sont necessaires pour :

- declencher le job de sauvegarde ;
- consulter le resultat ;
- verifier la presence du backup ;
- lancer un test de restauration ;
- interroger la retention.

## Etape 1 : au depart

### 1. Bloquer le compte utilisateur

Apres confirmation RH, desactiver la connexion au compte Microsoft Entra.
Cette operation ne doit pas supprimer l'utilisateur avant la periode
de conservation.

### 2. Supprimer les licences inutiles

Retirer les licences affectees au compte sauf celles necessaires a la boite
partagee ou aux operations requises. Une boite partagee sous 50 Go ne necessite
generaleement pas de licence Microsoft 365, sous reserve des conditions du
tenant et des besoins locaux.

### 3. Convertir en shared mailbox

Commande principale :

```powershell
Set-Mailbox `
    -Identity "firstname.lastname@lectra.com" `
    -Type Shared
```

Verifier ensuite :

```powershell
Get-Mailbox `
    -Identity "firstname.lastname@lectra.com" `
    -Property RecipientTypeDetails
```

La conversion doit etre completee avant la configuration de l'OOO.

### 4. Configurer le message OOO

Message genere pour 3 mois. Exemple :

```text
Thank you for your message.

This mailbox is no longer actively monitored. Please visit
https://www.lectra.com/ for information or to contact the appropriate
Lectra department.

Regards,
Lectra
```

La mise en place peut être commandee ainsi :

```powershell
$End = (Get-Date).AddMonths(3)

Set-MailboxAutoReplyConfiguration `
    -Identity "firstname.lastname@lectra.com" `
    -AutoReplyState Scheduled `
    -StartTime (Get-Date) `
    -EndTime $End `
    -InternalMessage $OoOText `
    -ExternalMessage $OoOText `
    -ExternalAudience All
```

Pour garantir exactement trois mois calendaires, prendre le temps UTC du tenant
en compte. La date doit etre ecrite dans l'enregistrement du workflow afin
d'etre auditable.

### 5. Delivrer les droits

Ajouter les delegues autorises avec une duree ou une validation determinee :

```powershell
Add-MailboxPermission `
    -Identity "firstname.lastname@lectra.com" `
    -User "management-team@lectra.com" `
    -AccessRights FullAccess `
    -InheritanceType All

Set-Mailbox `
    -Identity "firstname.lastname@lectra.com" `
    -GrantSendOnBehalfTo "management-team@lectra.com"
```

Les demandes environnementales doivent aussi preciser la redirection de
conservation des nouveaux messages, au lieu de les supprimer automatiquement.

### 6. Sauvegarder immediatement

Declencher une sauvegarde complete ou differente de l'intervalle habituel.
Attendre la fin du job puis verifier :

- l'etat du job ;
- le nombre d'elements sauvegardes ;
- la date de dernier point de restauration ;
- l'espace de retention ;
- un acces de restauration en environnement de test.

La suppression ne doit jamais etre lancee si cette validation echoue.

## Etape 2 : apres trois mois

Le job quotidien lance
[Remove-EmployeeLeaverMailbox.ps1](./Remove-EmployeeLeaverMailbox.ps1). Il ne
traite que les enregistrements dont `DeletionDate <= aujourd'hui`, le statut
est `ApprovedForDeletion` et la sauvegarde est `Verified` avec une date de
verification valide. Apres verification du backup et approbation RH/IT, mettre
`BackupStatus` a `Verified`, renseigner `BackupVerifiedDate`, puis passer
`Status` a `ApprovedForDeletion` et renseigner `ApprovalReference` dans
`EmployeeLeaverState.json`.

Avant suppression :

1. Relire l'enregistrement RH.
2. Verifier que l'adresse n'a pas ete reutilisee.
3. Comparer le `MailboxGuid` a l'objet Exchange actuel.
4. Verifier que le backup Veeam est disponible.
5. Verifier que le compte peut toujours être restaure.
6. Exiger une double validation pour toute sortie hors processus.

Le script verifie egalement que le GUID correspond toujours a une shared
mailbox et que son UPN n'a pas change. Il fonctionne en simulation par defaut.
Verifier d'abord les boites eligibles :

```powershell
.\Remove-EmployeeLeaverMailbox.ps1 `
    -StateFile ".\EmployeeLeaverState.json"
```

Pour executer apres validation, utiliser `-Execute`. L'action appelle
`Disable-Mailbox` : la boite est detachee du compte et entre dans la retention
Exchange, mais le compte utilisateur Entra est conserve. Une suppression
immediate et permanente des donnees n'est pas lancee.

```powershell
.\Remove-EmployeeLeaverMailbox.ps1 `
    -StateFile ".\EmployeeLeaverState.json" `
    -Execute
```

`-Execute` conserve la confirmation PowerShell par boite. Pour une execution
automatisee sans invite, `-Confirm:$false` ne doit etre utilise qu'apres
validation du processus d'approbation et du fichier d'etat.

La suppression eventuelle du compte Entra n'est pas automatisee par ce script.
Elle exige un processus distinct, une validation juridique et technique, et la
confirmation de la retention applicable.

### Comportement des messages apres suppression

Lorsqu'une adresse est supprimee d'Exchange Online :

- un expediteur peut recevoir une notification d'echec de remise;
- Exchange Online ne fournit pas un modele personnalise simple pour modifier
  tous les NDR;
- les redirections, contacts, alias ou objets distants peuvent maintenir
  l'adresse active;
- les regles et les carnets d'adresses peuvent contenir des informations
  obsoletes.

Avant la suppression, rechercher tous les alias et proxyAddresses associes :

```powershell
Get-Mailbox `
    -Identity "firstname.lastname@lectra.com" `
    -Property EmailAddresses
```

Les tests doivent inclure un envoi depuis une adresse interne et externe.

## Archive Veeam sur cinq ans

Veeam doit etre configure avec une politique couvrant :

- tous les nouveaux utilisateurs ;
- les boites partagees converties ;
- les boites avant suppression ;
- une retention minimum de cinq ans ;
- des sauvegardes dechiffrees et protegees ;
- des tests de restauration periodiques ;
- une imbrication avec les politiques de suppression Exchange.

Avant la suppression, le point de sauvegarde doit etre fige ou inclus dans
une politique qui interdit sa suppression pendant cinq ans.

### Dimensionnement

Le volume de depart indique est `15,58 To`.

Ce nombre ne suffit pas a estimer le stockage Veeam :

- les sauvegardes incrémentales consomment moins que des copies completes ;
- la deduplication depend du contenu ;
- les nouvelles sorties ajoutent du volume ;
- les boites supprimées peuvent etre retenues dans les sauvegardes existantes ;
- les objectifs de RPO/RTO influencent le nombre de points de restauration ;
- les licences peuvent varier selon les utilisateurs, les charges ou les offres.

Les données nécessaires au dimensionnement sont :

- volume moyen par boite ;
- nombre de departements ;
- taux de croissance ;
- nombre de boites conservées ;
- niveau de deduplication observe ;
- nombre de points de restauration ;
- nombre de jobs et copies ;
- politique de retention ;
- cout du stockage primaire et secondaire ;
- licences Veeam Microsoft 365 ou offres equivalentes.

Une estimation annuelle peut être calculee ainsi :

```text
Stockage = donnees_mailbox + duplication + croissance
          + overhead Veeam + marge technique
```

Une marge minimale de 20 a 30 pour cent est recommandee pour un premier
dimensionnement. Veeam doit confirmer le calcul avec son outil de sizing.

## State machine recommandee

```text
DemandeRH
  -> EnAttenteValidation
  -> ConnexionBloquee
  -> SharedMailboxCreee
  -> OOOConfigure
  -> BackupVerifie
  -> SuppressionPlanifiee
  -> EnAttenteSuppression
  -> SuppressionApprouvee
  -> MailboxDisabled (compte utilisateur conserve)
```

Les actions doivent etre idempotentes :

- si une boite est deja partagee, ne pas la convertir encore ;
- si l'OOO est deja configure, mettre a jour uniquement les dates/messages ;
- si le backup est deja valide, ne pas relancer inutilement ;
- si l'identite a ete supprimee, enregistrer le succes sans reessayer ;
- si une date de suppression est deja presente, ne pas la recalculer.

## Journalisation

Chaque execution doit enregistrer :

- horodatage ;
- demandeur RH ;
- operateur ;
- UPN ;
- identifiant de boite ;
- action executee ;
- identifiant de backup ;
- resultat ;
- erreurs ;
- reference d'approbation ;
- date de suppression.

## Alertes

Envoyer une alerte en cas de :

- echec de conversion ;
- impossible de configurer l'OOO ;
- backup en erreur ;
- backup incomplet ;
- boite introuvable ;
- objet non identique au GUID attendu ;
- suppression annulee ;
- erreurs NDR ;
- expiration de certificat ou secret ;
- droit Exchange manquant.

## Tests obligatoires

Avant mise en production :

1. Tester sur une boite d'essai.
2. Verifier la conversion vers une shared mailbox.
3. Verifier le blocage de connexion.
4. Verifier le message OOO interne et externe.
5. Verifier la redirection et les droits delgues.
6. Declencher une sauvegarde Veeam.
7. Restaurer un element test.
8. Verifier le detachement de la boite dans un tenant de test.
9. Envoyer un message interne apres detachement.
10. Envoyer un message externe apres detachement.

## Implémentation recommandee

La meilleure mise en oeuvre est un workflow en deux scripts distincts :

- [Start-EmployeeLeaverMailbox.ps1](./Start-EmployeeLeaverMailbox.ps1) :
  conversion, OOO, délégation, blocage Entra optionnel et planification.
- [Remove-EmployeeLeaverMailbox.ps1](./Remove-EmployeeLeaverMailbox.ps1) :
  verification des approbations, de la date, de la sauvegarde et du GUID,
  puis detachement de la boite en conservant le compte utilisateur.

Les deux scripts doivent recevoir une demande structurée plutôt que des
paramètres interactifs, afin de pouvoir être executes par Azure Automation.

### Fichier d'entree en lot

Le fichier [UsersToDisable.csv](./UsersToDisable.csv) contient une ligne par
collaborateur, avec les colonnes suivantes :

```csv
Nom;Prenom;Email;DateDesactivation
Martin;Jean;jean.martin@example.com;2026-12-03
```

La date doit respecter le format `yyyy-MM-dd`. Le script valide toutes les
lignes avant de se connecter et refuse les champs vides ou les emails en
double. Chaque ligne est traitée au lancement du script : la date est utilisée
comme date de départ pour planifier l'OOO et la suppression, elle ne retarde pas
le traitement jusqu'à ce jour. Le mode fichier exige `-BlockSignIn` et bloque
la connexion Microsoft Entra pour chaque utilisateur.

Exemple de lancement du lot :

```powershell
.\Start-EmployeeLeaverMailbox.ps1 `
    -InputFile ".\UsersToDisable.csv" `
    -BlockSignIn
```

Le fichier doit être approuvé et revu avant exécution. Pour traiter à la date
de départ, planifier l'exécution du script en conséquence.

### Exemple du script de départ

```powershell
.\Start-EmployeeLeaverMailbox.ps1 `
    -Identity "firstname.lastname@lectra.com" `
    -DepartureDate "2026-12-03" `
    -RetentionMonths 3 `
    -Delegates @("manager@lectra.com") `
    -BlockSignIn
```

Ce script n'envoie pas directement une commande à Veeam. Après son
exécution, le job Veeam doit être lancé puis `BackupStatus` de
`EmployeeLeaverState.json` doit être mis à `Verified` avec sa date. Apres
approbation RH/IT, passer ensuite le statut a `ApprovedForDeletion`; le script
de fin de retention peut alors etre lance quotidiennement en simulation ou
avec `-Execute` apres validation.
