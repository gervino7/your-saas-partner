# Sortie de Lovable — architecture cible

Mission-DGC quitte Lovable et Lovable Cloud :

| Partie | Où | Adresse |
| --- | --- | --- |
| Site (React, construit par Vite) | Vercel | `https://mamission.abodje.com` |
| Base, connexion, API, stockage, fonctions serveur (Supabase auto-hébergé) | Serveur Windows Server 2019 du bureau, dans une machine virtuelle Hyper-V **Ubuntu Server** (Docker ne fait pas tourner de conteneurs Linux directement sur Windows Server 2019) | `https://api.mamission.abodje.com` |
| Courriels | Resend | — |
| Code, contrôle automatique, sauvegarde hebdomadaire | GitHub | `gervino7/your-saas-partner` |

## Étapes

1. **Préparer le code** (cette étape) :
   - les origines autorisées des fonctions se règlent par la variable `ORIGINES_AUTORISEES` ;
   - plus aucune fonction n'accepte une origine `*.lovable.app` quelconque ;
   - la documentation technique n'est plus publiée sur le site ;
   - l'image de partage n'est plus hébergée chez Lovable.
2. **Restauration** : `outils/sauvegarde/restaurer.py` recharge la sauvegarde hebdomadaire (tables, comptes de connexion avec leurs mots de passe, fichiers) dans un Supabase neuf. Il a été essayé sur une copie : données identiques, refus d'une archive abîmée ou d'une base non vide, retour arrière complet si une ligne échoue.
3. **Serveur** : machine virtuelle Ubuntu (8 Go de mémoire, 4 processeurs virtuels, 200 Go), Docker, Supabase et un tunnel sortant Cloudflare. Starlink n'accepte aucune connexion entrante, et le tunnel n'en a pas besoin. Le tableau de bord Supabase est protégé par Cloudflare Access. Marche à suivre : [serveur.md](serveur.md).
4. **Vercel** : relier le dépôt et renseigner `VITE_SUPABASE_URL` et `VITE_SUPABASE_PUBLISHABLE_KEY` du nouveau Supabase. Les en-têtes de sécurité sont déjà dans `vercel.json`, et la politique de sécurité du contenu suit `VITE_SUPABASE_URL` à la construction.
5. **Essai complet** sur une adresse de test, puis bascule du DNS un soir, avec une coupure courte annoncée aux cabinets.
6. **Fermer Lovable** une fois tout vérifié ; retirer alors les modules de développement Lovable (`lovable-tagger`, `@lovable.dev/*`) et l'origine d'aperçu Lovable.

## Réglages à faire sur le nouveau Supabase (reportés pendant l'audit)

- **Politique de mot de passe** (M-01) : 12 caractères au moins, avec minuscules, majuscules, chiffres et symboles.
- **Secrets des fonctions** : `RESEND_API_KEY`, `CRON_SECRET`, `CLE_EXPORT_SAUVEGARDE`, `ORIGINES_AUTORISEES=https://mamission.abodje.com`.
- **Tâches planifiées** : rappels de temps et de réunions, surveillance des budgets, automatisations, purges.
- **Après restauration** : exécuter `supabase/securite/etat-de-reference-*.sql` (le plus récent), puis `supabase/securite/outils/verifier-l-etat-des-scripts.sql`. Chaque script doit sortir « pose ».
