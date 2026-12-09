# Couche de sécurité de Mission-DGC

Ce dossier garde la **couche de sécurité de la base de données** : qui voit quoi, qui peut écrire quoi, et selon quelles règles. Il s'agit des fonctions, des règles d'accès (RLS), des déclencheurs et des droits.

Pourquoi ce dossier existe : entre septembre et novembre 2026, cette couche a été durcie par une cinquantaine de scripts appliqués directement en production, depuis l'éditeur SQL de Supabase. Ces scripts ne figuraient pas dans `supabase/migrations`. Une restauration depuis une sauvegarde ancienne, ou un nouveau projet monté à partir des migrations, serait donc reparti **sans aucune de ces protections**. C'est le constat E-03 du rapport d'audit de sécurité du 24 novembre 2026.

> **Ne déplacez rien de ce dossier dans `supabase/migrations`.** Les fichiers de `migrations` sont exécutés automatiquement. Ceux-ci doivent être appliqués à la main, au bon moment.

---

## Contenu

| Fichier | Rôle |
|---|---|
| `etat-de-reference-2026-12-09.sql` | **La photographie en vigueur** de la production au 9 décembre 2026, après les scripts 09 à 65 : 281 fonctions, 92 tables sous RLS, 274 règles d'accès, 101 déclencheurs, les droits sur 98 tables et 281 fonctions, 134 contraintes, 12 index uniques, le contrôle de double authentification hors du schéma public (section 10) et les objets retirés depuis le 2 décembre (section 11 : règles du portail client, lecture directe des documents, enquêtes). Rejouable sans dégât. |
| `etat-de-reference-2026-12-03.sql` | La photographie du 3 décembre 2026 (scripts 09 à 62), gardée pour comparaison. |
| `etat-de-reference-2026-12-02.sql` | La photographie du 2 décembre 2026 (scripts 09 à 57), gardée pour comparaison. |
| `etat-de-reference-2026-11-26.sql` | La photographie du 26 novembre 2026, gardée pour comparaison. |
| `scripts/` | Les scripts récents, avec leurs essais, pour savoir **pourquoi** une règle existe. |
| `outils/exporter-la-couche-de-securite.sql` | Produit une nouvelle photographie (lecture seule). |
| `outils/verifier-l-etat-des-scripts.sql` | Vérifie, script par script, ce qui est en place. |

### Les scripts récents

| Script | Ce qu'il pose | Statut |
|---|---|---|
| 50 — Fermer les invitations | Seuls le DA (tout grade) et le DM (MGR et en dessous) de son cabinet, ou l'administrateur de la plateforme, invitent. L'invitation ne vaut que pour l'adresse invitée, et une seule fois. | Appliqué, contrôles OK |
| 51 — Vous seul créez les cabinets | Seul l'administrateur de la plateforme crée un cabinet et invite son premier DA. Les quotas viennent de l'offre. | Appliqué, contrôles OK |
| 52 — Ajouter un membre directement | Le DA et l'administrateur de la plateforme créent un compte avec un mot de passe provisoire, à changer à la première connexion. | Appliqué, contrôles OK |
| 53 — Supprimer un compte sans perdre les traces | Journal des suppressions inaltérable, colonnes supprime_le / supprime_par, règle peut_supprimer_compte. Sa fonction de suppression est remplacée par le script 60. | Bloc 1 appliqué le 26/11/2026 |
| 54 — Fermer le portail COPIL | Codes et jetons tirés par le serveur et gardés en empreinte, 5 essais par code, 1 code par minute et 5 par heure, adresse comparée exactement, accès coupé dès qu'un membre est retiré ou que la mission se termine. Va avec la nouvelle fonction `copil-portal-auth`. | Appliqué le 27/11/2026, contrôles OK, essai réel validé |
| 55 — L'export de sauvegarde | Inventaire et lecture page par page des tables (comptes de connexion compris) et liste des fichiers, réservés au serveur. Utilisé par la fonction `export-sauvegarde` et la tâche GitHub de sauvegarde hebdomadaire (voir `outils/sauvegarde`). | Appliqué le 29/11/2026, première sauvegarde réussie |
| 56 — La double authentification | Fonctions du second facteur : qui le doit (DA, administrateurs de la plateforme), contrôle `verifier_second_facteur` exécuté avant chaque requête. Sans effet tant que 56b n'est pas exécuté. | Appliqué le 29/11/2026, contrôles OK |
| 56b — Activer la double authentification | Branche le contrôle avant chaque requête (`pgrst.db_pre_request`) et l'exige aussi sur le stockage. Marche arrière écrite en tête du script. | Appliqué le 01/12/2026 : le second facteur est obligatoire |
| 57 — Le second facteur par courriel | Remplace l'application d'authentification (décision du 01/12/2026) : code à 6 chiffres envoyé à l'adresse du compte, 10 min, 5 essais, 1 par minute ; valide la session de connexion 24 h. Le contrôle avant chaque requête et le stockage acceptent une session ainsi validée. | Appliqué le 01/12/2026, contrôles OK |
| 58 — Les journaux écrits par la base | Le fil d'activité est écrit par des déclencheurs sur 9 tables (missions, équipes, documents, invitations, budgets et taux sans montants, grades, validations de temps, administrateurs), plus aucune écriture directe ; le journal d'accès aux documents n'accepte que view/download sur un document visible, à l'heure du serveur. | Appliqué le 02/12/2026, contrôles OK |
| 59 — Les limites de requêtes | limite_depassee(clé, maximum, fenêtre), réservée au serveur et atomique ; utilisée par « mot de passe oublié » (3/h par adresse, 10/h par IP) et l'inscription sur invitation (10/h par IP, 5/h par invitation). | Appliqué le 03/12/2026, contrôles OK |
| 60 — Supprimer un compte, la fiche va à l'archive | La fiche supprimée part au cabinet d'archive « Comptes supprimés » (une fiche doit avoir un cabinet) : elle quitte toutes les listes, son historique reste. DA sur grade inférieur dans son cabinet ; administrateur de la plateforme partout ; propriétaire seul pour un administrateur. | Appliqué le 03/12/2026, contrôles OK, essai réel validé |
| 61 — Fermer le portail client | Plus aucun compte client reconnu (le compte restant est désactivé, gardé) ; règles côté client, règles des jetons (lisibles d'un cabinet à l'autre) et règles du stockage côté client retirées ; les 5 tables et les fonctions du portail fermées aux comptes ; get_client_shared_documents supprimée (ancien script 32). Les pièces déposées restent lisibles dans « Dépôts ». Remplace les anciens scripts 28 et 29. | Appliqué le 03/12/2026, contrôles OK |
| 62 — Fiche cabinet et recherche d'utilisateurs | super_admin_org_detail et super_admin_search_users passent de STABLE à VOLATILE : elles écrivent au journal d'audit, ce que l'API refuse dans une fonction déclarée en lecture seule (la page restait vide). Rien d'autre ne change. | Appliqué le 04/12/2026, contrôles OK |
| 63 — Téléchargements par le serveur | Retire la lecture directe des fichiers « documents » (documents_matrice_select) : tout passe par la fonction fichiers-documents, qui vérifie le droit au nom de l'appelant, inscrit l'accès au journal et signe un lien d'une minute. Le journal des accès n'est plus écrit que par le serveur ; le DA voit les accès aux documents de son cabinet. Fin du constat E-08. | Appliqué le 04/12/2026, contrôles OK (fin d'E-08) |
| 64 — Fermer les enquêtes de satisfaction | Retire les règles qui laissaient n'importe qui lire toutes les enquêtes et modifier celles sans réponse ; plus aucun droit d'écriture, même pour la clé serveur (la fonction send-satisfaction-survey ne peut plus envoyer de courriel). Les réponses reçues restent en base. Constat C-01. | Appliqué le 08/12/2026, contrôles OK (0 enquête en base) |
| 65 — Disponibilités et compétences : son cabinet seulement | availability_write ne laisse plus un manager d'un cabinet écrire les disponibilités d'une personne d'un autre cabinet (ce qui faussait la charge lue par get_workload) ; plus aucun droit pour les visiteurs sur user_availability et user_skills, gardées car get_workload et supprimer_compte les utilisent. Constat M-11. | Appliqué le 09/12/2026, contrôles OK |

---

## Remettre la sécurité en place

Cela peut servir après une restauration depuis une sauvegarde antérieure au 26/11/2026, ou sur un nouveau projet.

1. Appliquez les migrations de `supabase/migrations` : ce sont les tables.
2. Dans l'éditeur SQL de Supabase, exécutez **le fichier `etat-de-reference-*.sql` le plus récent, en entier**.
   - Il remplace les fonctions, recrée les règles d'accès et les déclencheurs, remet les droits à plat, puis ajoute les contraintes et index qui manquent.
   - Une erreur « relation does not exist » signale une table absente : la migration correspondante manque.
3. Exécutez `outils/verifier-l-etat-des-scripts.sql` et vérifiez que chaque script, de 28 à 60, est « pose » (28 et 29 sont remplacés par 61).
4. Faites un essai à la main : connectez-vous avec un compte de chaque grade et vérifiez ce qu'il voit.

Si la sauvegarde restaurée est **postérieure** à la date du fichier de référence le plus récent, elle contient déjà la couche de sécurité. Ne rejouez pas ce fichier, qui pourrait écraser des règles plus récentes.

---

## Tenir ce dossier à jour

À chaque nouveau script de sécurité appliqué en production :

1. Ajoutez le script dans `scripts/` et mettez à jour le tableau ci-dessus.
2. Refaites la photographie : exécutez `outils/exporter-la-couche-de-securite.sql` en changeant la ligne `WHERE n.partie = 1` en 2, 3, etc. La colonne « sur » donne le nombre de parties. Téléchargez chaque partie en CSV, **sans l'ouvrir dans Excel**, puis faites-en un nouveau fichier `etat-de-reference-AAAA-MM-JJ.sql`.
3. Comparez avec la photographie précédente. Ce qui a **disparu** en production (une règle retirée, une fonction supprimée) doit être effacé explicitement dans une section « Objets retirés » en fin de fichier : les autres sections remplacent et ajoutent, elles n'effacent rien.
4. Gardez l'ancien fichier de référence tant que le nouveau n'a pas été vérifié.
