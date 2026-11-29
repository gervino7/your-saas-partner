#!/usr/bin/env python3
"""Sauvegarde hebdomadaire de Mission-DGC, hors de Lovable.

Appelle la fonction Edge export-sauvegarde (script SQL 55) et écrit dans un
dossier :

    manifeste.json              inventaire, nombres de lignes, empreintes
    tables/<schema.table>.jsonl une ligne JSON par enregistrement
    fichiers/<compartiment>/... les fichiers déposés (documents, pièces jointes...)

Le chiffrement et la conservation sont faits par la tâche GitHub.

Variables d'environnement :
    SAUVEGARDE_URL  adresse de la fonction export-sauvegarde
    SAUVEGARDE_CLE  la clé CLE_EXPORT_SAUVEGARDE
Argument : le dossier de sortie.

Bibliothèque standard seulement.
"""

import hashlib
import json
import os
import sys
import time
import urllib.error
import urllib.request

URL = os.environ["SAUVEGARDE_URL"]
CLE = os.environ["SAUVEGARDE_CLE"]
PAGE = 1000


def appeler(corps, essais=4):
    donnees = json.dumps(corps).encode()
    for n in range(essais):
        req = urllib.request.Request(
            URL, data=donnees, method="POST",
            headers={"Content-Type": "application/json", "x-cle-export": CLE},
        )
        try:
            with urllib.request.urlopen(req, timeout=120) as r:
                return json.loads(r.read())
        except urllib.error.HTTPError as e:
            if e.code in (400, 401, 404, 405):
                raise SystemExit(f"Refus de la fonction ({e.code}) pour {corps.get('action')} "
                                 f"{corps.get('nom') or corps.get('chemin') or ''}")
            if n == essais - 1:
                raise
        except urllib.error.URLError:
            if n == essais - 1:
                raise
        time.sleep(2 ** n)


def telecharger(url, cible, essais=4):
    for n in range(essais):
        try:
            with urllib.request.urlopen(url, timeout=300) as r, open(cible, "wb") as f:
                h = hashlib.sha256()
                while True:
                    bloc = r.read(1 << 20)
                    if not bloc:
                        break
                    h.update(bloc)
                    f.write(bloc)
                return h.hexdigest()
        except (urllib.error.URLError, TimeoutError):
            if n == essais - 1:
                raise
            time.sleep(2 ** n)


def main():
    sortie = sys.argv[1]
    os.makedirs(os.path.join(sortie, "tables"), exist_ok=True)
    os.makedirs(os.path.join(sortie, "fichiers"), exist_ok=True)

    inventaire = appeler({"action": "inventaire"})
    manifeste = {"produit_le": inventaire["produit_le"], "tables": [], "fichiers": [],
                 "ecarts": []}

    # Les tables
    for t in inventaire["tables"]:
        nom, attendues = t["nom"], int(t["lignes"])
        chemin = os.path.join(sortie, "tables", f"{nom}.jsonl")
        h, n, depuis = hashlib.sha256(), 0, 0
        with open(chemin, "w", encoding="utf-8") as f:
            while True:
                lignes = appeler({"action": "table", "nom": nom,
                                  "depuis": depuis, "combien": PAGE})["lignes"]
                for ligne in lignes:
                    s = json.dumps(ligne, ensure_ascii=False, sort_keys=True) + "\n"
                    f.write(s)
                    h.update(s.encode())
                n += len(lignes)
                depuis += PAGE
                if len(lignes) < PAGE:
                    break
        manifeste["tables"].append({"nom": nom, "lignes": n, "sha256": h.hexdigest()})
        if n != attendues:
            manifeste["ecarts"].append(f"{nom} : {n} lignes copiées, {attendues} à l'inventaire")
        print(f"table {nom:45} {n:>8} lignes")

    # Les fichiers
    total = 0
    for fic in inventaire["fichiers"]:
        comp, chemin = fic["compartiment"], fic["chemin"]
        cible = os.path.join(sortie, "fichiers", comp, chemin)
        if not os.path.abspath(cible).startswith(os.path.abspath(os.path.join(sortie, "fichiers"))):
            manifeste["ecarts"].append(f"chemin refusé : {comp}/{chemin}")
            continue
        os.makedirs(os.path.dirname(cible), exist_ok=True)
        try:
            url = appeler({"action": "fichier", "compartiment": comp, "chemin": chemin})["url"]
            empreinte = telecharger(url, cible)
            taille = os.path.getsize(cible)
            total += taille
            manifeste["fichiers"].append({"compartiment": comp, "chemin": chemin,
                                          "taille": taille, "sha256": empreinte})
        except SystemExit as e:
            manifeste["ecarts"].append(f"fichier non copié : {comp}/{chemin} ({e})")

    with open(os.path.join(sortie, "manifeste.json"), "w", encoding="utf-8") as f:
        json.dump(manifeste, f, ensure_ascii=False, indent=2)

    lignes = sum(t["lignes"] for t in manifeste["tables"])
    resume = (f"{len(manifeste['tables'])} tables, {lignes} lignes ; "
              f"{len(manifeste['fichiers'])} fichiers, {total / 1e6:.1f} Mo ; "
              f"{len(manifeste['ecarts'])} écart(s)")
    print(resume)
    for e in manifeste["ecarts"]:
        print("ÉCART :", e)
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as f:
            f.write(f"### Sauvegarde Mission-DGC\n\n{resume}\n")
            for e in manifeste["ecarts"]:
                f.write(f"- ⚠️ {e}\n")
    # Un écart ne bloque pas l'archive, mais rend la tâche visible en orange
    return 0


if __name__ == "__main__":
    sys.exit(main())
