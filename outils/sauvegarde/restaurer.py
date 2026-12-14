#!/usr/bin/env python3
"""Restauration d'une sauvegarde hebdomadaire de Mission-DGC dans un Supabase neuf.

À lancer sur une base dont la structure est déjà en place (migrations de
supabase/migrations appliquées) et VIDE. Le programme :

  1. vérifie l'archive (manifeste sans écart, empreinte de chaque table) ;
  2. vérifie la base (toutes les tables existent et sont vides) ;
  3. charge, en UNE transaction, les comptes de connexion (auth.users,
     auth.identities, empreintes des mots de passe comprises) puis toutes les
     tables public.*, déclencheurs et contrôles de clés suspendus pendant le
     chargement ; rien n'est gardé si une seule ligne échoue ;
  4. recale les compteurs (séquences) ;
  5. compare le nombre de lignes de chaque table au manifeste ;
  6. renvoie les fichiers dans le stockage (API Storage, clé de service) et
     vérifie leur empreinte.

Il ne fait PAS : la couche de sécurité (exécuter ensuite
supabase/securite/etat-de-reference-*.sql, puis l'outil de contrôle).

Utilisation :
    python3 restaurer.py <dossier-dechiffre> --base "postgresql://..." \
        [--stockage-url https://api.exemple.com --sans-fichiers --verifier-seulement]
    La clé de service du stockage se lit dans la variable SUPABASE_SERVICE_ROLE_KEY.

Prérequis : Python 3.9+, psql (paquet postgresql-client). Bibliothèque standard seulement.
Le compte de --base doit pouvoir suspendre les déclencheurs
(session_replication_role) : sur Supabase auto-hébergé, supabase_admin.
"""
import argparse
import hashlib
import json
import os
import subprocess
import sys
import tempfile
import urllib.parse
import urllib.request

SCHEMAS_CHARGES = ("auth", "public")


def dire(msg):
    print(msg, flush=True)


def arreter(msg):
    print(f"ARRÊT : {msg}", file=sys.stderr, flush=True)
    sys.exit(1)


def psql(base, sql, fichier=None):
    """Exécute du SQL (ou un fichier) ; renvoie la sortie brute, arrête au premier échec."""
    cmd = ["psql", base, "-X", "-q", "-At", "-v", "ON_ERROR_STOP=1"]
    cmd += ["-f", fichier] if fichier else ["-c", sql]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        arreter(f"psql a échoué :\n{r.stderr.strip()[-2000:]}")
    return r.stdout


def sha_fichier(chemin):
    h = hashlib.sha256()
    with open(chemin, "rb") as f:
        for bloc in iter(lambda: f.read(1 << 20), b""):
            h.update(bloc)
    return h.hexdigest()


def lire_archive(dossier, forcer):
    try:
        with open(os.path.join(dossier, "manifeste.json"), encoding="utf-8") as f:
            m = json.load(f)
    except FileNotFoundError:
        arreter("manifeste.json introuvable : le dossier est-il bien l'archive déchiffrée ?")
    if m.get("ecarts") and not forcer:
        arreter("le manifeste signale des écarts ; relisez-les, puis relancez avec --forcer si vous les acceptez :\n  "
                + "\n  ".join(m["ecarts"]))
    tables = []
    for t in m["tables"]:
        nom = t["nom"]
        schema = nom.split(".", 1)[0]
        if schema not in SCHEMAS_CHARGES:
            continue
        chemin = os.path.join(dossier, "tables", f"{nom}.jsonl")
        if not os.path.isfile(chemin):
            arreter(f"fichier manquant : tables/{nom}.jsonl")
        if sha_fichier(chemin) != t["sha256"]:
            arreter(f"empreinte différente pour {nom} : l'archive est abîmée")
        with open(chemin, "rb") as f:
            contenu = f.read()
        if b"\x01" in contenu or b"\x02" in contenu:
            arreter(f"{nom} contient un caractère de contrôle inattendu (\\x01 ou \\x02)")
        tables.append({"nom": nom, "lignes": int(t["lignes"]), "chemin": chemin})
    # Les comptes d'abord, puis le reste dans l'ordre du manifeste.
    tables.sort(key=lambda t: (0 if t["nom"] == "auth.users" else 1 if t["nom"].startswith("auth.") else 2))
    dire(f"Archive du {m.get('produit_le', '?')} : {len(tables)} tables, "
         f"{sum(t['lignes'] for t in tables)} lignes, {len(m.get('fichiers', []))} fichiers ; empreintes vérifiées.")
    return m, tables


def verifier_base(base, tables):
    noms = [t["nom"] for t in tables]
    liste = ",".join("'" + n.replace("'", "''") + "'" for n in noms)
    absentes = psql(base, f"SELECT n FROM unnest(ARRAY[{liste}]) n WHERE to_regclass(n) IS NULL").split()
    if absentes:
        arreter("tables absentes de la base (migrations non appliquées ?) : " + ", ".join(absentes))
    requete = " UNION ALL ".join(
        f"SELECT '{n}' WHERE EXISTS (SELECT 1 FROM {n})" for n in noms if not n.startswith("auth.")
    )
    pleines = psql(base, requete).split() if requete else []
    if pleines:
        arreter("la base n'est pas vide ; ces tables contiennent déjà des lignes : " + ", ".join(pleines)
                + "\nLa restauration se fait sur une base neuve.")
    comptes = psql(base, "SELECT count(*) FROM auth.users").strip()
    if comptes != "0":
        arreter(f"auth.users contient déjà {comptes} compte(s) ; la restauration se fait sur une base neuve.")


SQL_AIDE = r"""
CREATE OR REPLACE FUNCTION pg_temp.charger(_table regclass) RETURNS bigint
LANGUAGE plpgsql AS $f$
DECLARE _cols text; _n bigint;
BEGIN
  SELECT string_agg(quote_ident(a.attname), ', ' ORDER BY a.attnum) INTO _cols
  FROM pg_attribute a
  WHERE a.attrelid = _table AND a.attnum > 0 AND NOT a.attisdropped AND a.attgenerated = '';
  EXECUTE format('INSERT INTO %s (%s) OVERRIDING SYSTEM VALUE SELECT %s FROM _arrivee s, '
                 'LATERAL jsonb_populate_record(NULL::%s, s.j) r',
                 _table, _cols,
                 (SELECT string_agg('r.' || quote_ident(a.attname), ', ' ORDER BY a.attnum)
                    FROM pg_attribute a WHERE a.attrelid = _table AND a.attnum > 0
                     AND NOT a.attisdropped AND a.attgenerated = ''),
                 _table);
  GET DIAGNOSTICS _n = ROW_COUNT;
  TRUNCATE _arrivee;
  RETURN _n;
END $f$;
"""

SQL_SEQUENCES = r"""
DO $s$
DECLARE r record; _max bigint;
BEGIN
  FOR r IN
    SELECT s.oid::regclass AS seq, t.oid::regclass AS tab, a.attname AS col
    FROM pg_class s
    JOIN pg_depend d ON d.objid = s.oid AND d.deptype IN ('a', 'i')
    JOIN pg_class t ON t.oid = d.refobjid
    JOIN pg_attribute a ON a.attrelid = t.oid AND a.attnum = d.refobjsubid
    JOIN pg_namespace n ON n.oid = t.relnamespace
    WHERE s.relkind = 'S' AND n.nspname IN ('public', 'auth')
  LOOP
    EXECUTE format('SELECT max(%I)::bigint FROM %s', r.col, r.tab) INTO _max;
    IF _max IS NOT NULL THEN PERFORM setval(r.seq, _max, true); END IF;
  END LOOP;
END $s$;
"""


def charger(base, tables):
    with tempfile.NamedTemporaryFile("w", suffix=".sql", delete=False, encoding="utf-8") as f:
        f.write("\\set ON_ERROR_STOP on\nBEGIN;\nSET LOCAL session_replication_role = replica;\n")
        f.write("CREATE TEMP TABLE _arrivee (j jsonb) ON COMMIT DROP;\n")
        f.write(SQL_AIDE)
        for t in tables:
            chemin = t["chemin"].replace("'", "''")
            # Une ligne JSON par enregistrement, lue telle quelle (ni séparateur ni guillemet possibles).
            f.write(f"\\copy _arrivee (j) FROM '{chemin}' WITH (FORMAT csv, QUOTE E'\\x01', DELIMITER E'\\x02')\n")
            f.write(f"SELECT '{t['nom']}', pg_temp.charger('{t['nom']}');\n")
        f.write(SQL_SEQUENCES)
        f.write("COMMIT;\n")
        script = f.name
    try:
        dire("Chargement des tables (une seule transaction)…")
        sortie = psql(base, None, fichier=script)
    finally:
        os.unlink(script)
    charges = dict(l.split("|", 1) for l in sortie.splitlines() if "|" in l)
    return {k: int(v) for k, v in charges.items()}


def compter(base, tables):
    requete = " UNION ALL ".join(f"SELECT '{t['nom']}', count(*) FROM {t['nom']}" for t in tables)
    return {k: int(v) for k, v in (l.split("|", 1) for l in psql(base, requete).splitlines())}


def envoyer_fichiers(dossier, manifeste, url, cle):
    base_url = url.rstrip("/") + "/storage/v1"
    entetes = {"Authorization": f"Bearer {cle}", "apikey": cle}

    def appel(methode, chemin, corps=None, extra=None):
        req = urllib.request.Request(base_url + chemin, data=corps, method=methode,
                                     headers={**entetes, **(extra or {})})
        try:
            with urllib.request.urlopen(req, timeout=300) as r:
                return r.status, r.read()
        except urllib.error.HTTPError as e:
            return e.code, e.read()

    comps = sorted({f["compartiment"] for f in manifeste.get("fichiers", [])})
    for c in comps:  # compartiments privés, créés s'ils manquent
        code, _ = appel("GET", f"/bucket/{urllib.parse.quote(c)}")
        if code == 200:
            continue
        code, rep = appel("POST", "/bucket", json.dumps({"id": c, "name": c, "public": False}).encode(),
                          {"Content-Type": "application/json"})
        if code not in (200, 201):
            arreter(f"impossible de créer le compartiment {c} : {code} {rep[:200]!r}")
        dire(f"compartiment {c} créé (privé)")
    ecarts = 0
    for i, fic in enumerate(manifeste.get("fichiers", []), 1):
        local = os.path.join(dossier, "fichiers", fic["compartiment"], fic["chemin"])
        if sha_fichier(local) != fic["sha256"]:
            dire(f"ÉCART empreinte locale : {fic['compartiment']}/{fic['chemin']}")
            ecarts += 1
            continue
        with open(local, "rb") as f:
            contenu = f.read()
        chemin = "/object/" + urllib.parse.quote(fic["compartiment"]) + "/" + urllib.parse.quote(fic["chemin"])
        code, rep = appel("POST", chemin, contenu,
                          {"Content-Type": "application/octet-stream", "x-upsert": "true"})
        if code not in (200, 201):
            dire(f"ÉCART envoi {fic['compartiment']}/{fic['chemin']} : {code} {rep[:200]!r}")
            ecarts += 1
            continue
        code, retour = appel("GET", chemin.replace("/object/", "/object/authenticated/", 1))
        if code != 200 or hashlib.sha256(retour).hexdigest() != fic["sha256"]:
            dire(f"ÉCART relecture {fic['compartiment']}/{fic['chemin']}")
            ecarts += 1
        if i % 25 == 0:
            dire(f"  {i} fichiers envoyés…")
    return ecarts


def main():
    p = argparse.ArgumentParser(description="Restaure une sauvegarde Mission-DGC dans un Supabase neuf.")
    p.add_argument("dossier", help="dossier de l'archive déchiffrée (contient manifeste.json)")
    p.add_argument("--base", required=True, help="chaîne de connexion PostgreSQL (supabase_admin)")
    p.add_argument("--stockage-url", help="adresse du Supabase (https://api…) pour renvoyer les fichiers")
    p.add_argument("--sans-fichiers", action="store_true", help="ne pas renvoyer les fichiers")
    p.add_argument("--verifier-seulement", action="store_true", help="vérifier l'archive et la base, ne rien charger")
    p.add_argument("--forcer", action="store_true", help="accepter un manifeste qui signale des écarts")
    a = p.parse_args()

    manifeste, tables = lire_archive(a.dossier, a.forcer)
    verifier_base(a.base, tables)
    dire("Base vérifiée : toutes les tables existent et sont vides.")
    if a.verifier_seulement:
        dire("Vérification seule : rien n'a été chargé.")
        return

    charges = charger(a.base, tables)
    comptes = compter(a.base, tables)
    ecarts = 0
    for t in tables:
        n = comptes.get(t["nom"], -1)
        etat = "OK" if n == t["lignes"] == charges.get(t["nom"], -1) else "ÉCART"
        if etat != "OK":
            ecarts += 1
        dire(f"{etat:6} {t['nom']:45} {n:>8} / {t['lignes']}")

    if not a.sans_fichiers and manifeste.get("fichiers"):
        cle = os.environ.get("SUPABASE_SERVICE_ROLE_KEY")
        if not a.stockage_url or not cle:
            arreter("pour les fichiers : --stockage-url et la variable SUPABASE_SERVICE_ROLE_KEY "
                    "(ou --sans-fichiers)")
        ecarts += envoyer_fichiers(a.dossier, manifeste, a.stockage_url, cle)

    dire(f"Terminé : {len(tables)} tables, {sum(comptes.values())} lignes, "
         f"{len(manifeste.get('fichiers', [])) if not a.sans_fichiers else 0} fichiers ; {ecarts} écart(s).")
    dire("Ensuite : exécuter supabase/securite/etat-de-reference-<le plus récent>.sql, "
         "puis supabase/securite/outils/verifier-l-etat-des-scripts.sql.")
    sys.exit(1 if ecarts else 0)


if __name__ == "__main__":
    main()
