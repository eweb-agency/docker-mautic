#!/usr/bin/env bash
# Exécute un script sur le serveur par SSH, en vérifiant la clé du serveur.
#
# Remplace appleboy/ssh-action, avec le même comportement pour ce qui sert ici :
#   - chaque nom de « envs » présent dans l'environnement devient une ligne
#     export NOM='valeur' (nom en majuscules, valeur entre apostrophes :
#     rien n'y est interprété) ;
#   - viennent ensuite les lignes du script, sans les blancs de début et de fin ;
#   - le tout est exécuté par le shell du compte distant, sans terminal ;
#   - le code de sortie du script devient celui de l'étape.
# Deux différences, voulues :
#   - le client SSH est celui du système : aucun programme n'est téléchargé,
#     la clé privée ne passe par aucun code tiers ;
#   - un serveur dont la clé n'est pas dans « cles-du-serveur » est refusé.
set -euo pipefail

erreur() {
  echo "::error::$1" >&2
  exit 1
}

command -v ssh > /dev/null || erreur "Client SSH absent du système."
command -v timeout > /dev/null || erreur "Commande timeout absente du système."

hote=${ENTREE_HOTE:-}
utilisateur=${ENTREE_UTILISATEUR:-}
port=${ENTREE_PORT:-22}
duree=${ENTREE_DUREE_MAX:-10m}
delai=${ENTREE_DELAI_CONNEXION:-30s}

[ -n "$hote" ] || erreur "Adresse du serveur manquante (host)."
[ -n "$utilisateur" ] || erreur "Compte manquant (username)."
[ -n "${ENTREE_CLE:-}" ] || erreur "Clé SSH manquante (key)."
case "$hote" in -* | *[[:space:]@]*) erreur "Adresse du serveur invalide." ;; esac
case "$utilisateur" in -* | *[!A-Za-z0-9._-]*) erreur "Compte invalide." ;; esac
case "$port" in '' | *[!0-9]*) erreur "Port invalide : $port" ;; esac
case "$duree" in '' | *[!0-9smh]* | [!0-9]*) erreur "Durée maximale invalide : $duree" ;; esac
case "$delai" in
  *s) secondes=${delai%s} ;;
  *m) secondes=$((${delai%m} * 60)) ;;
  *) secondes=$delai ;;
esac
case "$secondes" in '' | *[!0-9]*) erreur "Délai de connexion invalide : $delai" ;; esac

# Clés connues du serveur : sans elles, aucune connexion.
cles_connues=$(grep -E '^(ssh-ed25519|ecdsa-sha2-nistp(256|384|521)|ssh-rsa) [A-Za-z0-9+/]+=*$' \
  "$GITHUB_ACTION_PATH/cles-du-serveur" || true)
[ -n "$cles_connues" ] || erreur "Aucune clé de serveur connue : connexion refusée."

dossier=$(mktemp -d "${RUNNER_TEMP:-/tmp}/ssh-distant.XXXXXX")
trap 'rm -rf "$dossier"' EXIT
umask 077

printf '%s\n' "$ENTREE_CLE" | tr -d '\r' > "$dossier/cle"

if [ "$port" = 22 ]; then
  nom_connu=$hote
else
  nom_connu="[$hote]:$port"
fi
printf '%s\n' "$cles_connues" | while read -r type cle; do
  printf '%s %s %s\n' "$nom_connu" "$type" "$cle"
done > "$dossier/known_hosts"

# Variables transmises au serveur, comme l'action d'origine.
commande=""
apostrophe="'"
IFS=',' read -r -a noms <<< "${ENTREE_VARIABLES:-}"
for brut in ${noms[@]+"${noms[@]}"}; do
  nom=$(printf '%s' "$brut" | tr -d '[:space:]' | tr '[:lower:]' '[:upper:]')
  [ -n "$nom" ] || continue
  case "$nom" in [!A-Z_]* | *[!A-Z0-9_]*) erreur "Nom de variable invalide : $nom" ;; esac
  if printenv "$nom" > /dev/null; then
    valeur=${!nom}
    commande+="export $nom='${valeur//$apostrophe/$apostrophe\\$apostrophe$apostrophe}'"$'\n'
  fi
done

script=${ENTREE_SCRIPT:-}
script="${script#"${script%%[![:space:]]*}"}"
script="${script%"${script##*[![:space:]]}"}"
commande+=$script

set +e
timeout --kill-after=15s "$duree" \
  ssh -F /dev/null -n -T \
  -p "$port" \
  -i "$dossier/cle" \
  -o BatchMode=yes \
  -o IdentitiesOnly=yes \
  -o IdentityAgent=none \
  -o StrictHostKeyChecking=yes \
  -o UserKnownHostsFile="$dossier/known_hosts" \
  -o GlobalKnownHostsFile=/dev/null \
  -o UpdateHostKeys=no \
  -o ConnectTimeout="$secondes" \
  -o ServerAliveInterval=30 \
  -o ServerAliveCountMax=6 \
  -o LogLevel=ERROR \
  -- "$utilisateur@$hote" "$commande"
code=$?
set -e

case "$code" in
  0) ;;
  124 | 137) echo "::error::Durée maximale dépassée ($duree) : commande interrompue." >&2 ;;
  255) echo "::error::Connexion refusée (clé du serveur inattendue, accès refusé ou serveur injoignable), ou script terminé avec le code 255." >&2 ;;
  *) echo "::error::Le script s'est terminé avec le code $code." >&2 ;;
esac
exit "$code"
