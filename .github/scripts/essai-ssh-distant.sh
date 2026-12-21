#!/usr/bin/env bash
# Essai de .github/actions/ssh-distant contre un vrai serveur SSH lancé ici,
# sur 127.0.0.1, sans droits root. Vérifie :
#   - les variables arrivent telles quelles (apostrophes, $, `, guillemets,
#     retours à la ligne), noms en majuscules, absentes ignorées ;
#   - le code de sortie du script devient celui de l'étape ;
#   - un serveur dont la clé n'est pas connue est refusé, sans rien exécuter ;
#   - sans clé connue, rien ne part ;
#   - l'entrée standard est fermée, les blancs autour du script sont retirés ;
#   - la durée maximale coupe le script.
set -uo pipefail

racine=$(cd "$(dirname "$0")/../.." && pwd)
action="$racine/.github/actions/ssh-distant"
[ -f "$action/executer.sh" ] || {
  echo "Action introuvable : $action" >&2
  exit 1
}

sshd_bin=$(command -v sshd || true)
[ -n "$sshd_bin" ] || sshd_bin=/usr/sbin/sshd
if [ ! -x "$sshd_bin" ]; then
  sudo apt-get update -qq && sudo apt-get install -y -qq openssh-server > /dev/null
  sshd_bin=/usr/sbin/sshd
fi

tmp=$(mktemp -d)
pid=""
nettoyer() {
  [ -n "$pid" ] && kill "$pid" 2> /dev/null
  rm -rf "$tmp"
}
trap nettoyer EXIT

ssh-keygen -q -t ed25519 -N '' -f "$tmp/hote" -C essai
ssh-keygen -q -t ed25519 -N '' -f "$tmp/autre_hote" -C autre
ssh-keygen -q -t ed25519 -N '' -f "$tmp/client" -C client
cp "$tmp/client.pub" "$tmp/authorized_keys"
chmod 600 "$tmp/authorized_keys"
port=$((20000 + RANDOM % 20000))
cat > "$tmp/sshd_config" << EOF
Port $port
ListenAddress 127.0.0.1
HostKey $tmp/hote
AuthorizedKeysFile $tmp/authorized_keys
PidFile $tmp/sshd.pid
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
StrictModes no
UsePAM no
EOF
"$sshd_bin" -D -e -f "$tmp/sshd_config" 2> "$tmp/sshd.log" &
pid=$!
for _ in $(seq 1 50); do
  (exec 3<> "/dev/tcp/127.0.0.1/$port") 2> /dev/null && break
  sleep 0.1
done

preparer() { # $1 = dossier, $2 = clé publique du serveur attendue (ou vide)
  mkdir -p "$1"
  cp "$action/executer.sh" "$1/"
  if [ -n "$2" ]; then awk '{print $1" "$2}' "$2" > "$1/cles-du-serveur"; else : > "$1/cles-du-serveur"; fi
}
preparer "$tmp/bon" "$tmp/hote.pub"
preparer "$tmp/mauvais" "$tmp/autre_hote.pub"
preparer "$tmp/vide" ""

lancer() { # $1 = dossier de l'action ; le reste vient de l'environnement
  GITHUB_ACTION_PATH="$1" RUNNER_TEMP="$tmp" \
    ENTREE_HOTE=127.0.0.1 ENTREE_UTILISATEUR="$(id -un)" ENTREE_PORT="$port" \
    ENTREE_CLE="$(cat "$tmp/client")" ENTREE_DELAI_CONNEXION=10s \
    bash "$1/executer.sh"
}

echecs=0
verifier() { # $1 = nom, $2 = attendu, $3 = obtenu
  if [ "$2" == "$3" ]; then
    echo "ok  - $1"
  else
    echo "ÉCHEC - $1"
    printf '      attendu : %q\n      obtenu  : %q\n' "$2" "$3"
    echecs=$((echecs + 1))
  fi
}

# 1. Variables transmises telles quelles
valeur_piege="l'a \$HOME \`id\` \"g\" ; echo injecte \$(id)
deuxieme ligne"
sortie=$(PIEGE="$valeur_piege" VIDE_VOLONTAIRE="" ENTREE_VARIABLES="piege, vide_volontaire,ABSENTE" \
  ENTREE_SCRIPT='printf "%s|" "$PIEGE"; printf "%s|" "${VIDE_VOLONTAIRE-non}"; printf "%s" "${ABSENTE-absente}"' \
  lancer "$tmp/bon" 2> "$tmp/err1")
verifier "variables transmises sans interprétation" "$valeur_piege||absente" "$sortie"

# 2. Code de sortie
ENTREE_SCRIPT='echo avant; exit 7' lancer "$tmp/bon" > /dev/null 2>&1
verifier "code de sortie du script" 7 "$?"

# 3. Serveur inconnu : refusé, rien d'exécuté
marque="$tmp/marque-serveur-inconnu"
ENTREE_SCRIPT="touch $marque" lancer "$tmp/mauvais" > /dev/null 2> "$tmp/err3"
code=$?
verifier "serveur à la clé inattendue refusé (code 255)" 255 "$code"
verifier "rien exécuté sur un serveur inconnu" absent "$([ -e "$marque" ] && echo present || echo absent)"
verifier "message de refus SSH" oui "$(grep -q 'Host key verification failed' "$tmp/err3" && echo oui || echo non)"

# 4. Sans clé connue : rien ne part
ENTREE_SCRIPT="touch $marque" lancer "$tmp/vide" > /dev/null 2> "$tmp/err4"
verifier "sans clé connue, refus avant connexion" 1 "$?"
verifier "message sans clé connue" oui "$(grep -q 'Aucune clé de serveur connue' "$tmp/err4" && echo oui || echo non)"

# 5. Entrée standard fermée (même si l'étape en reçoit une), blancs retirés, script de plusieurs lignes
sortie=$(ENTREE_SCRIPT='

   if read -r ligne; then echo "lu:$ligne"; else echo stdin-vide; fi
   echo fin
   ' lancer "$tmp/bon" 2> /dev/null <<< 'fuite')
verifier "entrée fermée et script multiligne" "stdin-vide
fin" "$sortie"

# 6. Nom de variable invalide
ENTREE_VARIABLES='A-B' ENTREE_SCRIPT='true' lancer "$tmp/bon" > /dev/null 2>&1
verifier "nom de variable invalide refusé" 1 "$?"

# 7. Durée maximale
debut=$(date +%s)
ENTREE_DUREE_MAX=2s ENTREE_SCRIPT='sleep 20' lancer "$tmp/bon" > /dev/null 2>&1
code=$?
fin=$(date +%s)
verifier "durée maximale : code 124" 124 "$code"
verifier "durée maximale : coupé avant 15 s" oui "$([ $((fin - debut)) -lt 15 ] && echo oui || echo non)"

# 8. La clé privée ne reste pas sur le disque
verifier "dossier temporaire effacé" 0 "$(find "$tmp" -maxdepth 1 -name 'ssh-distant.*' | wc -l | tr -d ' ')"

if [ "$echecs" -ne 0 ]; then
  echo "$echecs essai(s) en échec."
  echo "--- journal sshd"
  tail -20 "$tmp/sshd.log"
  exit 1
fi
echo "Tous les essais passent."
