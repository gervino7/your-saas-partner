# Sauvegarde hebdomadaire de Mission-DGC

Ce dispositif fait chaque semaine une copie de la base et des fichiers **hors de Lovable**. Il répond au constat M-06 du rapport d'audit de sécurité. Il complète les sauvegardes quotidiennes de Lovable, qui sont conservées environ deux semaines chez le même fournisseur que la base. Cette copie servira aussi de point de départ à la migration vers votre propre serveur Supabase.

## Ce que contient une sauvegarde

Une archive chiffrée, `mission-dgc-AAAA-MM-JJ.tar.gz.gpg`, contient :

| Élément | Contenu |
|---|---|
| `manifeste.json` | Date, nombre de lignes et empreinte de chaque table, liste des fichiers avec leur empreinte, écarts éventuels |
| `tables/public.*.jsonl` | Toutes les tables de l'application, avec un enregistrement JSON par ligne |
| `tables/auth.users.jsonl`, `tables/auth.identities.jsonl` | Les comptes de connexion, **avec l'empreinte des mots de passe**. C'est ce qui permet de migrer sans faire redéfinir les mots de passe. |
| `fichiers/<compartiment>/…` | Les fichiers déposés : documents, pièces jointes, comptes rendus… |

La structure de la base (tables, colonnes) n'est pas dans l'archive. Elle se trouve dans `supabase/migrations`, et la couche de sécurité dans `supabase/securite`.

## Le mot de passe de chiffrement

L'archive est chiffrée en AES-256 avec le secret GitHub `SAUVEGARDE_PHRASE`. **Gardez ce mot de passe aussi hors de GitHub**, par exemple dans un gestionnaire de mots de passe ou sur papier dans un coffre. Sans lui, aucune sauvegarde n'est lisible. Et si le compte GitHub était perdu, c'est par lui que vous rouvririez une archive copiée ailleurs.

## Récupérer et ouvrir une sauvegarde

1. Dans GitHub, onglet **Actions** → **Sauvegarde hebdomadaire**, choisissez une exécution réussie, puis téléchargez l'archive en bas de la page, rubrique *Artifacts*.
2. Décompressez le zip téléchargé, puis déchiffrez l'archive :
   ```bash
   gpg --decrypt mission-dgc-AAAA-MM-JJ.tar.gz.gpg | tar -xzf -
   ```
   (gpg demande le mot de passe.) Sous Windows, utilisez Gpg4win ou WSL.
3. Ouvrez `manifeste.json`. La rubrique `ecarts` doit être vide.

Les archives sont gardées **28 jours**, soit les 4 dernières sauvegardes. Pour en conserver une plus longtemps, téléchargez-la et rangez-la ailleurs, par exemple sur un disque externe ou dans votre propre stockage.

## Restaurer

Pour une restauration sur une base neuve, Supabase hébergé ou votre propre serveur :

1. Appliquez les migrations de `supabase/migrations`, qui créent les tables.
2. Lancez `restaurer.py` (Python 3 et `psql` suffisent) :
   ```bash
   python3 outils/sauvegarde/restaurer.py <dossier déchiffré> --base "postgresql://supabase_admin:…@localhost:5432/postgres" --verifier-seulement
   SUPABASE_SERVICE_ROLE_KEY=… python3 outils/sauvegarde/restaurer.py <dossier déchiffré> --base "…" --stockage-url https://api…
   ```
   Le programme fait cinq choses :
   - il vérifie l'empreinte de chaque table de l'archive ;
   - il refuse une base qui n'est pas vide ;
   - il charge les comptes de connexion, mots de passe compris, puis toutes les tables, **en une seule transaction** : si une ligne échoue, rien n'est gardé ;
   - il recale les compteurs et compare chaque table au manifeste ;
   - il renvoie les fichiers dans le stockage, puis vérifie leur empreinte en les relisant.
3. Exécutez `supabase/securite/etat-de-reference-*.sql` (le plus récent), puis vérifiez avec `supabase/securite/outils/verifier-l-etat-des-scripts.sql`.

Faites un essai de lecture une fois par trimestre : téléchargez, déchiffrez, puis lancez `restaurer.py --verifier-seulement` sur une base vide. C'est ce qui garantit que la sauvegarde est utilisable le jour où il le faut.

## Mise en place (une seule fois)

1. **Dans Lovable**, ajoutez le secret `CLE_EXPORT_SAUVEGARDE` (Cloud → Secrets), avec une valeur aléatoire d'au moins 32 caractères.
2. **Dans GitHub**, allez dans Settings → Secrets and variables → Actions → *New repository secret*, et créez :
   - `SAUVEGARDE_URL` : l'adresse de la fonction `export-sauvegarde` ;
   - `SAUVEGARDE_CLE` : la même valeur que `CLE_EXPORT_SAUVEGARDE` ;
   - `SAUVEGARDE_PHRASE` : le mot de passe de chiffrement, d'au moins 20 caractères.
3. Dans l'onglet **Actions** → **Sauvegarde hebdomadaire**, cliquez sur **Run workflow** pour une première sauvegarde, et vérifiez qu'elle se termine en vert.

## Sécurité du dispositif

- La fonction `export-sauvegarde` lit tout, comptes compris. Elle n'accepte que la clé `CLE_EXPORT_SAUVEGARDE`, comparée en temps constant, et n'écrit rien. Si la clé fuit, changez-la dans Lovable et dans GitHub.
- Les fonctions SQL appelées (script 55) sont réservées au serveur.
- L'archive est chiffrée avant de quitter la machine de GitHub. Les secrets GitHub ne sont lisibles que par les tâches du dépôt.
