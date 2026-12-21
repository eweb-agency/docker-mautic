"""Vérifie les workflows du dépôt. Refuse :
  1. toute action tierce qui n'est pas figée sur un commit (40 caractères
     hexadécimaux) ou une image docker:// sans empreinte sha256 ;
  2. appleboy/ssh-action, remplacée par .github/actions/ssh-distant ;
  3. une tâche qui appelle l'outil de connexion sans l'avoir récupéré avant
     (actions/checkout) ;
  4. un outil de connexion sans clé de serveur connue ;
  5. une valeur venue de l'extérieur collée dans un script : texte libre
     d'un formulaire de lancement (inputs de type string), contenu d'un
     événement (github.event.*, client_payload), nom de branche d'une PR.
     Dans les scripts envoyés au serveur, les sorties d'étapes (steps.*,
     needs.*) sont refusées aussi. Ces valeurs passent par env:, et le script
     contrôle leur format.

Usage : python3 .github/scripts/verifier-workflows.py [racine du dépôt]
"""
import glob
import os
import re
import sys

import yaml

racine = sys.argv[1] if len(sys.argv) > 1 else "."
OUTIL = "./.github/actions/ssh-distant"
FIGEE = re.compile(r"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(/[A-Za-z0-9_./-]+)?@[0-9a-f]{40}$")
DOCKER = re.compile(r"^docker://[^@\s]+@sha256:[0-9a-f]{64}$")
EXPRESSION = re.compile(r"\$\{\{(.*?)\}\}", re.S)
SURS = {"choice", "boolean", "number"}

erreurs = []


def erreur(fichier, message):
    erreurs.append(f"{os.path.relpath(fichier, racine)} : {message}")


def verifier_uses(fichier, ref):
    ref = str(ref).strip()
    if ref.startswith("./"):
        return
    if ref.startswith("appleboy/"):
        erreur(fichier, f"{ref} interdite : utiliser {OUTIL}")
    elif ref.startswith("docker://"):
        if not DOCKER.match(ref):
            erreur(fichier, f"image non figée par empreinte : {ref}")
    elif not FIGEE.match(ref):
        erreur(fichier, f"action non figée sur un commit : {ref}")


def types_entrees(doc):
    on = doc.get(True, doc.get("on")) or {}
    types = {}
    if isinstance(on, dict):
        for evenement in ("workflow_dispatch", "workflow_call"):
            entrees = ((on.get(evenement) or {}).get("inputs")) or {}
            for nom, definition in entrees.items():
                types[nom] = (definition or {}).get("type", "string")
    return types


def interdites(texte, types, distant):
    trouvees = []
    for expr in EXPRESSION.findall(str(texte)):
        for m in re.finditer(r"(?:github\.event\.)?inputs\.([A-Za-z0-9_-]+)", expr):
            if types.get(m.group(1), "string") not in SURS:
                trouvees.append(m.group(0))
        if re.search(r"github\.event\.(?!inputs\.)", expr):
            trouvees.append("github.event.*")
        if "github.head_ref" in expr:
            trouvees.append("github.head_ref")
        if distant and re.search(r"\b(steps|needs)\.[A-Za-z0-9_-]+\.outputs", expr):
            trouvees.append("sortie d'étape")
    return trouvees


fichiers = sorted(glob.glob(os.path.join(racine, ".github/workflows/*.y*ml")))
for fichier in fichiers:
    doc = yaml.safe_load(open(fichier, encoding="utf-8")) or {}
    types = types_entrees(doc)
    for nom, tache in (doc.get("jobs") or {}).items():
        if "uses" in tache:
            verifier_uses(fichier, tache["uses"])
        recupere = False
        for etape in tache.get("steps") or []:
            ref = str(etape.get("uses", ""))
            if ref:
                verifier_uses(fichier, ref)
                if ref.startswith("actions/checkout@"):
                    recupere = True
                if ref == OUTIL and not recupere:
                    erreur(fichier, f"tâche {nom} : outil de connexion appelé sans actions/checkout avant")
            if "run" in etape:
                for t in interdites(etape["run"], types, distant=False):
                    erreur(fichier, f"tâche {nom}, étape « {etape.get('name', '?')} » : {t} collé dans le script (passer par env:)")
            if ref == OUTIL:
                for t in interdites((etape.get("with") or {}).get("script", ""), types, distant=True):
                    erreur(fichier, f"tâche {nom}, étape « {etape.get('name', '?')} » : {t} collé dans le script du serveur (passer par env: et envs:)")

for fichier in glob.glob(os.path.join(racine, ".github/actions/**/action.y*ml"), recursive=True):
    doc = yaml.safe_load(open(fichier, encoding="utf-8")) or {}
    for etape in ((doc.get("runs") or {}).get("steps")) or []:
        if "uses" in etape:
            verifier_uses(fichier, etape["uses"])

for fichier in glob.glob(os.path.join(racine, ".github/**/*.y*ml"), recursive=True):
    if re.search(r"^\s*(-\s+)?uses:\s*[\"']?appleboy/", open(fichier, encoding="utf-8").read(), re.M):
        erreur(fichier, "appleboy/ssh-action interdite")

cles = os.path.join(racine, ".github/actions/ssh-distant/cles-du-serveur")
if os.path.exists(os.path.join(racine, ".github/actions/ssh-distant/action.yml")):
    lignes = [l for l in open(cles, encoding="utf-8") if re.match(r"^(ssh-ed25519|ecdsa-sha2-nistp(256|384|521)|ssh-rsa) [A-Za-z0-9+/]+=*\s*$", l)]
    if not lignes:
        erreur(cles, "aucune clé de serveur connue")

if erreurs:
    print(f"{len(erreurs)} problème(s) :")
    for e in erreurs:
        print("  -", e)
    sys.exit(1)
print(f"{len(fichiers)} workflow(s) vérifié(s) : actions figées, valeurs extérieures hors des scripts.")
