# Installer Supabase sur le serveur du bureau

Le serveur est sous Windows Server 2019, relié à Internet par Starlink (sans adresse publique, aucune connexion entrante possible). On y crée :

- une machine virtuelle **Ubuntu Server 24.04** (Hyper-V), où tournent Supabase et Docker ;
- un **tunnel sortant Cloudflare** (`cloudflared`), qui publie `https://api.mamission.abodje.com` sans ouvrir de port ni avoir d'adresse fixe.

Le site reste sur Vercel, à `https://mamission.abodje.com`.

> Avant de commencer : le DNS d'abodje.com doit être géré par Cloudflare (serveurs de noms changés chez LWS, enregistrements de courriel vérifiés), ou bien l'API doit utiliser un domaine séparé géré par Cloudflare. Remplacez `api.mamission.abodje.com` partout si vous choisissez un autre nom.

## 1. La machine virtuelle (sur Windows Server, PowerShell en administrateur)

```powershell
# Hyper-V (redémarrage nécessaire)
Install-WindowsFeature -Name Hyper-V -IncludeManagementTools -Restart

# Commutateur relié à la carte réseau câblée (nom de la carte : Get-NetAdapter)
New-VMSwitch -Name "Externe" -NetAdapterName "Ethernet" -AllowManagementOS $true

# Machine virtuelle : 8 Go de mémoire fixe, 4 processeurs, disque de 200 Go
New-VM -Name "mission-dgc" -Generation 2 -MemoryStartupBytes 8GB -SwitchName "Externe" `
       -NewVHDPath "D:\VM\mission-dgc.vhdx" -NewVHDSizeBytes 200GB
Set-VMMemory -VMName "mission-dgc" -DynamicMemoryEnabled $false
Set-VMProcessor -VMName "mission-dgc" -Count 4
Set-VMFirmware -VMName "mission-dgc" -SecureBootTemplate "MicrosoftUEFICertificateAuthority"
Add-VMDvdDrive -VMName "mission-dgc" -Path "D:\ISO\ubuntu-24.04-live-server-amd64.iso"
Set-VM -Name "mission-dgc" -AutomaticStartAction Start -AutomaticStopAction ShutDown
Start-VM -Name "mission-dgc"
```

Pendant l'installation d'Ubuntu, cochez **Install OpenSSH server**. Créez un utilisateur administrateur avec un mot de passe long. Le démarrage automatique relance la machine virtuelle quand Windows redémarre, par exemple après une coupure de courant ou des mises à jour.

## 2. Ubuntu : mises à jour, pare-feu, Docker

```bash
sudo apt update && sudo apt -y full-upgrade
sudo apt -y install unattended-upgrades git postgresql-client gnupg python3
sudo dpkg-reconfigure -plow unattended-upgrades      # mises à jour de sécurité automatiques

# Pare-feu : rien n'entre, sauf SSH depuis le réseau du bureau
sudo ufw default deny incoming && sudo ufw default allow outgoing
sudo ufw allow from 192.168.0.0/16 to any port 22 proto tcp
sudo ufw enable

# Docker (dépôt officiel)
curl -fsSL https://get.docker.com | sudo sh
sudo usermod -aG docker $USER    # puis se reconnecter
```

## 3. Supabase

Suivez la page officielle *Self-Hosting with Docker* (supabase.com/docs/guides/self-hosting/docker), avec ces valeurs :

```bash
git clone --depth 1 https://github.com/supabase/supabase
mkdir -p ~/supabase && cp -rf supabase/docker/* supabase/docker/.env.example ~/supabase/
cd ~/supabase && cp .env.example .env
```

Dans `.env` :

| Variable | Valeur |
| --- | --- |
| `POSTGRES_PASSWORD`, `JWT_SECRET`, `ANON_KEY`, `SERVICE_ROLE_KEY`, `DASHBOARD_PASSWORD`, `SECRET_KEY_BASE`, `VAULT_ENC_KEY` | Générés comme l'indique la page officielle. **Ne jamais garder les valeurs d'exemple.** Rangez-les dans le coffre de mots de passe |
| `SITE_URL` | `https://mamission.abodje.com` |
| `API_EXTERNAL_URL`, `SUPABASE_PUBLIC_URL` | `https://api.mamission.abodje.com` |
| `ADDITIONAL_REDIRECT_URLS` | `https://mamission.abodje.com/**` |
| `ENABLE_EMAIL_SIGNUP` | `false` : les comptes ne se créent que par invitation (fonction `send-signup-confirmation`) |
| `SMTP_*` | Le SMTP de Resend (`smtp.resend.com`, port 465, utilisateur `resend`, mot de passe = clé Resend) |
| `GOTRUE_PASSWORD_MIN_LENGTH` | `12` (constat M-01) |
| `GOTRUE_PASSWORD_REQUIRED_CHARACTERS` | `abcdefghijklmnopqrstuvwxyz:ABCDEFGHIJKLMNOPQRSTUVWXYZ:0123456789:!@#$%^&*()_+-=[]{};'\\:"|<>?,./`~` |

Ces deux dernières variables se passent au service `auth`. Ajoutez-les dans `docker-compose.override.yml` (voir le fichier `docker-compose.override.yml` de ce dossier).

```bash
docker compose pull && docker compose up -d
docker compose ps        # tous les services « healthy »
```

Les ports de Supabase (8000, 5432) ne doivent **jamais** être ouverts sur Internet : seul le tunnel les atteint, depuis la machine elle-même.

## 4. Le tunnel Cloudflare

1. Dans Cloudflare : **Zero Trust → Networks → Tunnels → Create a tunnel** (type *Cloudflared*), nommé `mission-dgc`. Copiez le jeton.
2. Ajoutez deux routes publiques (*Published application*) :
   - `api.mamission.abodje.com` → `http://kong:8000` (l'API Supabase) ;
   - `studio.mamission.abodje.com` → `http://studio:3000` (le tableau de bord).
3. **Protégez le tableau de bord.** Dans Zero Trust → Access → Applications, ajoutez `studio.mamission.abodje.com` avec une règle *Emails* qui ne liste que vos administrateurs. Cloudflare leur enverra un code avant d'afficher la page.
4. Mettez le jeton dans `~/supabase/.env` sous `CLOUDFLARE_TUNNEL_TOKEN=…`, puis :

```bash
docker compose up -d cloudflared
```

Le service `cloudflared` est déclaré dans `docker-compose.override.yml`.

## 5. Les données : structure, restauration, sécurité

Depuis une copie du dépôt sur la machine virtuelle (`git clone https://github.com/gervino7/your-saas-partner`) :

```bash
export BASE="postgresql://supabase_admin:<POSTGRES_PASSWORD>@localhost:5432/postgres"

# 5.1 Structure : les migrations, dans l'ordre
for f in supabase/migrations/*.sql; do psql "$BASE" -v ON_ERROR_STOP=1 -q -f "$f" || break; done

# 5.2 Données : la dernière sauvegarde hebdomadaire (GitHub → Actions → Sauvegarde hebdomadaire)
gpg --decrypt mission-dgc-AAAA-MM-JJ.tar.gz.gpg | tar -xzf - -C ~/restauration
python3 outils/sauvegarde/restaurer.py ~/restauration --base "$BASE" --verifier-seulement
SUPABASE_SERVICE_ROLE_KEY=<SERVICE_ROLE_KEY> \
python3 outils/sauvegarde/restaurer.py ~/restauration --base "$BASE" \
        --stockage-url https://api.mamission.abodje.com

# 5.3 Sécurité : la photographie la plus récente, puis le contrôle
psql "$BASE" -v ON_ERROR_STOP=1 -f supabase/securite/etat-de-reference-<la plus récente>.sql
psql "$BASE" -f supabase/securite/outils/verifier-l-etat-des-scripts.sql   # tout doit sortir « pose »
```

`restaurer.py` refuse une archive abîmée ou une base non vide. Il charge tout en une seule transaction : si une seule ligne échoue, rien n'est gardé. Les comptes gardent leurs mots de passe.

## 6. Les fonctions serveur

```bash
rm -rf ~/supabase/volumes/functions/* && cp -r supabase/functions/* ~/supabase/volumes/functions/
```

Ajoutez les secrets au service `functions`, dans `docker-compose.override.yml` :
- `RESEND_API_KEY` ;
- `CRON_SECRET` : une valeur nouvelle ;
- `CLE_EXPORT_SAUVEGARDE` : une valeur nouvelle, à reporter dans le secret GitHub `SAUVEGARDE_CLE` ;
- `ORIGINES_AUTORISEES=https://mamission.abodje.com`.

Puis relancez : `docker compose up -d functions`.

Réglez la vérification du jeton fonction par fonction, selon `supabase/config.toml`. Une fonction en `verify_jwt = false` doit être accessible sans jeton.

## 7. Les tâches planifiées

Relevez d'abord les horaires actuels, dans l'éditeur SQL de Lovable : `SELECT jobname, schedule, command FROM cron.job;`. Recopiez-les ensuite dans `crontab -e` sur la machine virtuelle (modèle : `planification.crontab` de ce dossier).

## 8. Le site sur Vercel

1. Importez le dépôt GitHub dans Vercel (*Framework : Vite*).
2. Variables d'environnement :
   - `VITE_SUPABASE_URL=https://api.mamission.abodje.com` ;
   - `VITE_SUPABASE_PUBLISHABLE_KEY=<ANON_KEY>` ;
   - `VITE_SUPABASE_PROJECT_ID=mission-dgc`.

   La politique de sécurité du contenu suit `VITE_SUPABASE_URL` à la construction.
3. Ajoutez le domaine `mamission.abodje.com` dans Vercel, puis l'enregistrement DNS que Vercel indique, chez Cloudflare, en mode *DNS only* (nuage gris).

## 9. Sauvegardes

- Mettez à jour les secrets GitHub `SAUVEGARDE_URL` (`https://api.mamission.abodje.com/functions/v1/export-sauvegarde`) et `SAUVEGARDE_CLE`. La sauvegarde hebdomadaire continue comme avant.
- Ajoutez une copie quotidienne locale de la base (modèle dans `planification.crontab`), et copiez-la hors du bureau : disque externe tournant, ou stockage en ligne.

## 10. Bascule

1. Faites un essai complet sur des adresses de test, par exemple `api-test.mamission.abodje.com` et un domaine Vercel de prévisualisation.
2. Le soir de la bascule :
   - prévenez les cabinets ;
   - dans Lovable, cessez toute modification ;
   - lancez la sauvegarde GitHub à la main (*Run workflow*) ;
   - restaurez cette dernière archive (étape 5) ;
   - basculez le domaine `mamission.abodje.com` vers Vercel.
3. Vérifiez la connexion avec le second facteur, l'ouverture d'un document, l'envoi d'une invitation et la sauvegarde. Gardez Lovable intact une semaine avant de le fermer.
