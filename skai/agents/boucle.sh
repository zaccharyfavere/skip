#!/usr/bin/env bash
# boucle.sh : la boucle d'un agent Skai. Chaque devbox a un rôle fixe.
#
#   bash skai/agents/boucle.sh dev <voie> [--a-blanc | --une-fois]
#   bash skai/agents/boucle.sh reviewer [--a-blanc | --une-fois]
#   bash skai/agents/boucle.sh labels
#
# Le script décide (quelle tâche, quels labels, quand fusionner) ; l'agent exécute, dans une
# session vibe neuve par tâche. Tout l'état est sur GitHub. Mode d'emploi : skai/agents/README.md.
#
# gh 2.45 : tout passe par gh api (REST). Avec cette version, gh pr/issue edit, et view sans
# --json, échouent (voir le README).
set -uo pipefail

REPO=zaccharyfavere/skip
HUMAIN=zaccharyfavere
TOKEN_BOT=${SKAI_TOKEN_BOT:-$HOME/.skai-bot-token}
ETAT=${SKAI_ETAT:-$HOME/.skai}
PAUSE=${SKAI_PAUSE:-60}
MAX_PR=${SKAI_MAX_PR:-1}
DUREE=${SKAI_DUREE:-5400}
DUREE_TESTS=${SKAI_DUREE_TESTS:-3600}
PRIX=${SKAI_PRIX:-500}
SORTIE=.skai-sortie
SCRIPT=$(readlink -f "${BASH_SOURCE[0]}")

ROLE='' VOIE='' NOM='' DEPOT='' BOT='' A_BLANC=0 UNE_FOIS=0 RAISON=''

usage() {
  cat <<'EOF'
Usage :
  bash skai/agents/boucle.sh dev <voie> [--a-blanc | --une-fois]
  bash skai/agents/boucle.sh reviewer [--a-blanc | --une-fois]
  bash skai/agents/boucle.sh labels

  --a-blanc   montre la prochaine tâche et écrit son prompt dans les journaux,
              sans lancer vibe ni rien changer (ni sur GitHub, ni dans le clone)
  --une-fois  traite une seule tâche, puis s'arrête

Réglages (variables d'environnement) : voir skai/agents/README.md.
EOF
}

# --- Outils ---------------------------------------------------------------------------------

log() {
  local ligne
  ligne="$(date '+%F %T') [${NOM:-boucle}] $*"
  printf '%s\n' "$ligne" >&2
  if [ -n "$NOM" ] && [ -d "$ETAT/journaux" ]; then
    printf '%s\n' "$ligne" >>"$ETAT/journaux/$NOM.log"
  fi
}

die() {
  log "ERREUR : $*"
  exit 1
}

a_label() { # <labels séparés par des virgules> <label>
  [[ ",$1," == *",$2,"* ]]
}

urlencode() { # pour un nom de label dans une URL : à-relire -> %C3%A0-relire
  local hex out='' b i
  hex=$(printf '%s' "$1" | od -An -v -tx1 | tr -d ' \n')
  for ((i = 0; i < ${#hex}; i += 2)); do
    b=${hex:i:2}
    case $b in
      2d | 2e | 5f | 7e | 3[0-9] | 4[1-9a-f] | 5[0-9a] | 6[1-9a-f] | 7[0-9a]) out+=$(printf "\\x$b") ;;
      *) out+="%${b^^}" ;;
    esac
  done
  printf '%s' "$out"
}

ecrit() { # vrai si la boucle peut écrire ; à blanc, note ce qu'elle aurait fait
  if [ "$A_BLANC" = 1 ]; then
    log "à blanc, ne fait pas : $*"
    return 1
  fi
}

# --- GitHub (REST uniquement) ------------------------------------------------------------------

ghx() { # gh, avec le token du bot pour le reviewer
  if [ -n "$BOT" ]; then
    GH_TOKEN=$BOT gh "$@"
  else
    gh "$@"
  fi
}

ajouter_labels() { # <numéro> <label>...
  local n=$1 json='' l
  shift
  ecrit "labels +$* sur #$n" || return 0
  for l in "$@"; do
    json+="${json:+,}\"$l\""
  done
  printf '{"labels":[%s]}' "$json" | ghx api "repos/$REPO/issues/$n/labels" --input - --silent ||
    log "échec : labels +$* sur #$n"
}

retirer_labels() { # <numéro> <label>... ; un label absent n'est pas une erreur
  local n=$1 l
  shift
  ecrit "labels -$* sur #$n" || return 0
  for l in "$@"; do
    ghx api -X DELETE "repos/$REPO/issues/$n/labels/$(urlencode "$l")" --silent 2>/dev/null || true
  done
}

commenter() { # <numéro> <fichier> ; le marqueur distingue la boucle de Zacchary (même compte)
  local f
  ecrit "commentaire sur #$1" || return 0
  f=$(mktemp)
  {
    printf '<!-- skai-boucle -->\n'
    cat "$2"
  } >"$f"
  ghx api "repos/$REPO/issues/$1/comments" -F body=@"$f" --silent || log "échec : commentaire sur #$1"
  rm -f "$f"
}

labels_de() { # <numéro> : ses labels, séparés par des virgules
  ghx api "repos/$REPO/issues/$1" --jq '[.labels[].name] | join(",")'
}

besoin_humain() { # <numéro> <raison> [journal] [fichier à citer]
  local n=$1 raison=$2 journal=${3:-} extrait=${4:-} f labels l
  log "#$n -> besoin-humain : $raison"
  ecrit "besoin-humain sur #$n" || return 0
  f=$(mktemp)
  {
    printf '**Besoin de toi** : %s\n' "$raison"
    if [ -n "$extrait" ] && [ -s "$extrait" ]; then
      printf '\n'
      cat "$extrait"
      printf '\n'
    fi
    printf '\nBoucle `%s`, devbox `%s`.' "$NOM" "$(hostname)"
    if [ -n "$journal" ]; then printf ' Journal : `%s`.' "$journal"; fi
    printf '\n%s\n' "Les boucles ne touchent plus à ce ticket tant que le label \`besoin-humain\` est là (voir « Le rôle de Zacchary » dans \`skai/agents/README.md\`)."
  } >"$f"
  commenter "$n" "$f"
  rm -f "$f"
  labels=$(labels_de "$n") || labels=''
  for l in à-relire à-corriger refus-1 refus-2; do
    if a_label "$labels" "$l"; then retirer_labels "$n" "$l"; fi
  done
  ajouter_labels "$n" besoin-humain
}

creer_labels() { # crée ou met à jour les labels ; code 1 si l'un d'eux a échoué
  local nom couleur description rc=0
  while IFS='|' read -r nom couleur description; do
    if gh api "repos/$REPO/labels" -f name="$nom" -f color="$couleur" -f description="$description" --silent 2>/dev/null; then
      log "label créé : $nom"
    elif gh api -X PATCH "repos/$REPO/labels/$(urlencode "$nom")" -f color="$couleur" -f description="$description" --silent; then
      log "label mis à jour : $nom"
    else
      log "label impossible : $nom"
      rc=1
    fi
  done <<'EOF'
à-relire|fbca04|PR prête pour le reviewer
à-corriger|d93f0b|Le dev de la voie doit corriger la PR
besoin-humain|b60205|Zacchary doit trancher
refus-1|e4e669|Premier refus de suite du reviewer
refus-2|e4e669|Deuxième refus de suite (le troisième appelle Zacchary)
en-cours|0e8a16|Issue prise par le dev de sa voie
voie:socle|1d76db|Phase 0 : socle (interface, conformité, connecteur de référence)
voie:core|1d76db|Phase 1 : cœur (tensor, autograd)
voie:arrayfire|1d76db|Phase 1 : connecteur ArrayFire
EOF
  return "$rc"
}

# --- Choix de la tâche ---------------------------------------------------------------------------
# Affiche « corriger <pr> <branche> », « reprendre <issue> », « nouvelle <issue> »,
# « relire <pr> <branche> <commit> », « attente <raison> », ou rien s'il n'y a rien à faire.

prs_ouvertes() { # une ligne par PR ouverte : numéro, branche, commit, labels
  ghx api "repos/$REPO/pulls?state=open&per_page=100" --paginate \
    --jq '.[] | [.number, .head.ref, .head.sha, ([.labels[].name] | join(","))] | @tsv'
}

choisir_tache_dev() {
  local prs issues n ref sha labels ouvertes=0 attente=0 reprise='' nouvelle=''
  prs=$(prs_ouvertes) || return 1
  issues=$(ghx api "repos/$REPO/issues?state=open&per_page=100&labels=$(urlencode "voie:$VOIE")" --paginate \
    --jq '.[] | select(.pull_request | not) | [.number, ([.labels[].name] | join(","))] | @tsv') || return 1
  # 1. Ses PR à corriger, la plus ancienne d'abord.
  while IFS=$'\t' read -r n ref sha labels; do
    [ -n "$n" ] || continue
    a_label "$labels" "voie:$VOIE" || continue
    ouvertes=$((ouvertes + 1))
    if a_label "$labels" à-corriger && ! a_label "$labels" besoin-humain; then
      printf 'corriger %s %s\n' "$n" "$ref"
      return 0
    fi
  done < <(sort -n <<<"$prs")
  # 2. Voie bloquée : une issue attend Zacchary, ou assez de PR ouvertes.
  while IFS=$'\t' read -r n labels; do
    [ -n "$n" ] || continue
    if a_label "$labels" besoin-humain; then attente=$((attente + 1)); fi
  done <<<"$issues"
  if [ "$attente" -gt 0 ]; then
    printf 'attente voie %s : %s issue(s) en besoin-humain\n' "$VOIE" "$attente"
    return 0
  fi
  if [ "$ouvertes" -ge "$MAX_PR" ]; then
    printf 'attente voie %s : %s PR ouverte(s), maximum %s\n' "$VOIE" "$ouvertes" "$MAX_PR"
    return 0
  fi
  # 3. Une issue commencée sans PR (session interrompue, ou relancée par Zacchary),
  # 4. sinon la plus petite issue libre.
  while IFS=$'\t' read -r n labels; do
    [ -n "$n" ] || continue
    if a_label "$labels" en-cours; then
      if ! cut -f2 <<<"$prs" | grep -qxF "tache-$n" && [ -z "$reprise" ]; then reprise=$n; fi
    elif [ -z "$nouvelle" ]; then
      nouvelle=$n
    fi
  done < <(sort -n <<<"$issues")
  if [ -n "$reprise" ]; then
    printf 'reprendre %s\n' "$reprise"
  elif [ -n "$nouvelle" ]; then
    printf 'nouvelle %s\n' "$nouvelle"
  fi
}

choisir_tache_reviewer() {
  local prs n ref sha labels
  prs=$(prs_ouvertes) || return 1
  while IFS=$'\t' read -r n ref sha labels; do
    [ -n "$n" ] || continue
    if a_label "$labels" à-relire && ! a_label "$labels" besoin-humain; then
      printf 'relire %s %s %s\n' "$n" "$ref" "$sha"
      return 0
    fi
  done < <(sort -n <<<"$prs")
}

choisir_tache() {
  if [ "$ROLE" = dev ]; then choisir_tache_dev; else choisir_tache_reviewer; fi
}

# --- Prompts -------------------------------------------------------------------------------------
# Les prompts des rôles et chemins-proteges.txt sont lus sur origin/main, jamais sur la branche
# d'une PR : une PR ne peut pas changer ses propres règles.

prompt_role() { # <dev|reviewer>
  git -C "$DEPOT" show "origin/main:skai/agents/prompts/$1.md" 2>/dev/null ||
    { log "prompt introuvable sur origin/main : skai/agents/prompts/$1.md"; return 1; }
}

texte_ticket() { # <numéro> : titre et description d'une issue ou d'une PR
  ghx api "repos/$REPO/issues/$1" --jq '"### #\(.number) : \(.title)\n\n\(.body // "(pas de description)")\n"'
}

texte_commentaires() { # <numéro> : ses commentaires, du plus ancien au plus récent
  local t
  t=$(ghx api "repos/$REPO/issues/$1/comments?per_page=100" --paginate --jq '.[]
    | (.body // "") as $b
    | ($b | startswith("<!-- skai-boucle -->")) as $auto
    | ($b | sub("^<!-- skai-boucle -->\n?"; "") | if length > 6000 then .[:6000] + "\n[…]" else . end) as $t
    | "**\(if $auto then "la boucle (message automatique)" else .user.login end)**, \(.created_at) :\n\n\($t)\n"') || return 1
  printf '%s\n' "${t:-(aucun)}"
}

texte_reviews() { # <pr>
  local t
  t=$(ghx api "repos/$REPO/pulls/$1/reviews?per_page=100" --paginate \
    --jq '.[] | select((.body // "") != "") | "**\(.user.login)**, \(.state), \(.submitted_at) :\n\n\(.body | if length > 6000 then .[:6000] + "\n[…]" else . end)\n"') || return 1
  printf '%s\n' "${t:-(aucune)}"
}

issue_de_pr() { # <pr> : l'issue citée par « Closes #N » dans la description, ou rien
  ghx api "repos/$REPO/issues/$1" --jq '.body // ""' |
    grep -oiE '(close[sd]?|fix(e[sd])?|resolve[sd]?) #[0-9]+' | head -n 1 | grep -oE '[0-9]+'
}

texte_issue_liee() { # <pr>
  local n
  n=$(issue_de_pr "$1")
  if [ -n "$n" ]; then
    printf '\n### Issue liée\n\n'
    texte_ticket "$n"
  fi
}

prompt_issue() { # <issue> <nouvelle|reprendre>
  prompt_role dev || return 1
  printf '\n---\n\n## Ta tâche : issue #%s\n\n' "$1"
  printf 'Voie : `%s`. Branche courante : `tache-%s`, partie de `origin/main`.\n' "$VOIE" "$1"
  if [ "$2" = reprendre ]; then
    printf '%s\n' "Cette issue a déjà été commencée : une session précédente n’a pas abouti, ou Zacchary l’a relancée. Tu repars de main ; tiens compte des commentaires."
  fi
  printf '\n'
  texte_ticket "$1" || return 1
  printf '\n### Commentaires de l’issue\n\n'
  texte_commentaires "$1"
}

prompt_correction() { # <pr> <branche>
  prompt_role dev || return 1
  printf '\n---\n\n## Ta tâche : corriger la PR #%s\n\n' "$1"
  printf 'Voie : `%s`. Branche courante : `%s`, à jour avec la PR. ' "$VOIE" "$2"
  printf '%s\n\n' "Applique les retours ci-dessous : les plus récents comptent. Ajoute des commits, ne réécris pas l’historique."
  texte_ticket "$1" || return 1
  texte_issue_liee "$1" || return 1
  printf '\n### Reviews\n\n'
  texte_reviews "$1" || return 1
  printf '\n### Commentaires de la PR\n\n'
  texte_commentaires "$1"
}

prompt_review() { # <pr> <branche> <commit> <fichiers> <protégés>
  prompt_role reviewer || return 1
  printf '\n---\n\n## Ta tâche : relire la PR #%s\n\n' "$1"
  printf 'Branche `%s`, commit relu `%s` (checkout détaché). `bash skai/test.sh` est vert.\n\n' "$2" "$3"
  printf 'Fichiers modifiés :\n\n%s\n\n' "$(sed 's/^/- /' <<<"$4")"
  if [ -n "$5" ]; then
    printf 'Chemins protégés touchés (si tu approuves, Zacchary fusionnera lui-même) :\n\n%s\n\n' "$(sed 's/^/- /' <<<"$5")"
  else
    printf 'Chemins protégés touchés : aucun. Si tu approuves, la boucle fusionne.\n\n'
  fi
  texte_ticket "$1" || return 1
  texte_issue_liee "$1" || return 1
  printf '\n### Reviews précédentes\n\n'
  texte_reviews "$1" || return 1
  printf '\n### Commentaires de la PR\n\n'
  texte_commentaires "$1"
}

# --- Sessions ------------------------------------------------------------------------------------

nouveau_journal() { # <étiquette>
  printf '%s/journaux/%s-%s-%s.log' "$ETAT" "$NOM" "$(date +%Y%m%d-%H%M%S)" "$1"
}

exclure_sortie() { # git ignore le dossier de sortie des sessions, sans toucher au repo
  local f
  f=$(git -C "$DEPOT" rev-parse --git-path info/exclude) || return 1
  case $f in /*) ;; *) f=$DEPOT/$f ;; esac
  mkdir -p "$(dirname "$f")"
  grep -qxF "/$SORTIE/" "$f" 2>/dev/null || printf '/%s/\n' "$SORTIE" >>"$f"
}

preparer_clone() { # <branche> <départ> | --detach <commit> : remet le clone à zéro
  (
    cd "$DEPOT" || exit 1
    if [ "$1" = --detach ]; then
      git checkout -q -f --detach "$2"
    else
      git checkout -q -f -B "$1" "$2"
    fi &&
      git clean -qfd &&
      rm -rf "$SORTIE" &&
      mkdir -p "$SORTIE"
  )
}

verifier_vibe() {
  local aide f
  command -v vibe >/dev/null || die "commande introuvable : vibe"
  aide=$(vibe --help 2>&1) || die "vibe --help a échoué : $aide"
  for f in --prompt --auto-approve --max-price --time-limit; do
    grep -q -e "$f" <<<"$aide" || die "vibe ne connaît pas $f : mets-le à jour (vibe update)"
  done
}

lancer_vibe() { # <prompt> <journal>
  local rc
  log "session vibe, journal : $2"
  printf '== %s : vibe (limite %s s, prix max indicatif %s)\n' "$(date '+%F %T')" "$DUREE" "$PRIX" >>"$2"
  (cd "$DEPOT" && timeout -k 60 $((DUREE + 600)) vibe --prompt "$(cat "$1")" --auto-approve \
    --max-price "$PRIX" --time-limit "$DUREE" </dev/null 9>&-) >>"$2" 2>&1
  rc=$?
  printf '\n== %s : code de sortie %s\n' "$(date '+%F %T')" "$rc" >>"$2"
  log "session terminée, code $rc"
  return "$rc"
}

lire_verdict() { # <verdict accepté>... : affiche le verdict de la session s'il est valide
  local v ok
  v=$(head -n 1 "$DEPOT/$SORTIE/verdict" 2>/dev/null | tr -d '[:space:]*`')
  v=${v//é/E}
  v=${v//É/E}
  v=${v^^}
  for ok in "$@"; do
    if [ "$v" = "$ok" ]; then
      printf '%s' "$v"
      return 0
    fi
  done
  return 1
}

verifier_travail() { # <branche> <commit de départ> ; en cas d'échec, RAISON dit pourquoi
  local branche
  branche=$(git -C "$DEPOT" symbolic-ref -q --short HEAD)
  if [ "$branche" != "$1" ]; then
    RAISON="l’agent a fini sur ${branche:-un HEAD détaché} au lieu de $1"
  elif [ -n "$(git -C "$DEPOT" status --porcelain --untracked-files=no)" ]; then
    RAISON="l’agent a dit OK mais a laissé des modifications non commitées"
  elif [ "$(git -C "$DEPOT" rev-list --count "$2..HEAD")" = 0 ]; then
    RAISON="l’agent a dit OK sans faire de commit"
  else
    return 0
  fi
  return 1
}

# --- Dev -----------------------------------------------------------------------------------------

traiter_issue() { # <issue> <nouvelle|reprendre>
  local n=$1 branche=tache-$1 journal prompt verdict rc
  journal=$(nouveau_journal "issue$n")
  prompt=${journal%.log}.prompt.md
  prompt_issue "$n" "$2" >"$prompt" || { log "prompt impossible pour l’issue #$n"; return 1; }
  if [ "$A_BLANC" = 1 ]; then
    log "à blanc : prendrait l’issue #$n ($2) sur la branche $branche ; prompt : $prompt"
    return 0
  fi
  ajouter_labels "$n" en-cours
  if ! preparer_clone "$branche" origin/main >>"$journal" 2>&1; then
    besoin_humain "$n" "impossible de préparer la branche $branche" "$journal"
    return 1
  fi
  lancer_vibe "$prompt" "$journal"
  rc=$?
  verdict=$(lire_verdict OK BLOQUE)
  if [ "$rc" != 0 ] || [ -z "$verdict" ]; then
    besoin_humain "$n" "la session n’a pas abouti (code vibe $rc, verdict ${verdict:-absent})" "$journal"
  elif [ "$verdict" = BLOQUE ]; then
    besoin_humain "$n" "l’agent est bloqué. Son explication :" "$journal" "$DEPOT/$SORTIE/resume.md"
  elif ! verifier_travail "$branche" origin/main; then
    besoin_humain "$n" "$RAISON" "$journal"
  elif ! git -C "$DEPOT" push -q -f origin "$branche" >>"$journal" 2>&1; then
    besoin_humain "$n" "git push a échoué" "$journal"
  else
    ouvrir_pr "$n" "$branche" "$journal"
  fi
}

ouvrir_pr() { # <issue> <branche> <journal>
  local n=$1 branche=$2 titre corps pr
  titre=$(head -n 1 "$DEPOT/$SORTIE/titre" 2>/dev/null)
  [ -n "$titre" ] || titre=$(ghx api "repos/$REPO/issues/$n" --jq .title)
  corps=$(mktemp)
  {
    cat "$DEPOT/$SORTIE/resume.md" 2>/dev/null
    printf '\n\nCloses #%s\n\n' "$n"
    printf '_PR ouverte par `skai/agents/boucle.sh` (voie `%s`). Assistance IA : Mistral Vibe._\n' "$VOIE"
  } >"$corps"
  pr=$(ghx api "repos/$REPO/pulls" -f title="$titre" -f head="$branche" -f base=main \
    -F body=@"$corps" --jq .number 2>>"$3")
  rm -f "$corps"
  if [ -z "$pr" ]; then
    besoin_humain "$n" "branche $branche poussée, mais GitHub a refusé d’ouvrir la PR" "$3"
    return 1
  fi
  ajouter_labels "$pr" "voie:$VOIE" à-relire
  log "PR #$pr ouverte pour l’issue #$n"
}

corriger_pr() { # <pr> <branche>
  local pr=$1 branche=$2 journal prompt verdict rc avant f
  journal=$(nouveau_journal "pr$pr")
  prompt=${journal%.log}.prompt.md
  prompt_correction "$pr" "$branche" >"$prompt" || { log "prompt impossible pour la PR #$pr"; return 1; }
  if [ "$A_BLANC" = 1 ]; then
    log "à blanc : corrigerait la PR #$pr sur la branche $branche ; prompt : $prompt"
    return 0
  fi
  if ! preparer_clone "$branche" "origin/$branche" >>"$journal" 2>&1; then
    besoin_humain "$pr" "impossible de préparer la branche $branche" "$journal"
    return 1
  fi
  avant=$(git -C "$DEPOT" rev-parse HEAD)
  lancer_vibe "$prompt" "$journal"
  rc=$?
  verdict=$(lire_verdict OK BLOQUE)
  if [ "$rc" != 0 ] || [ -z "$verdict" ]; then
    besoin_humain "$pr" "la session de correction n’a pas abouti (code vibe $rc, verdict ${verdict:-absent})" "$journal"
  elif [ "$verdict" = BLOQUE ]; then
    besoin_humain "$pr" "l’agent est bloqué. Son explication :" "$journal" "$DEPOT/$SORTIE/resume.md"
  elif ! verifier_travail "$branche" "$avant"; then
    besoin_humain "$pr" "$RAISON" "$journal"
  elif ! git -C "$DEPOT" push -q origin "$branche" >>"$journal" 2>&1; then
    besoin_humain "$pr" "git push a échoué" "$journal"
  else
    f=$(mktemp)
    {
      printf '**Correction poussée.** Résumé de l’agent dev :\n\n'
      cat "$DEPOT/$SORTIE/resume.md" 2>/dev/null
    } >"$f"
    commenter "$pr" "$f"
    rm -f "$f"
    retirer_labels "$pr" à-corriger
    ajouter_labels "$pr" à-relire
    log "PR #$pr corrigée, de nouveau à relire"
  fi
}

# --- Reviewer ------------------------------------------------------------------------------------

chemins_proteges() { # lit des chemins ; affiche ceux que la boucle ne fusionne jamais seule
  local motifs=() m f liste
  if ! liste=$(git -C "$DEPOT" show origin/main:skai/agents/chemins-proteges.txt 2>/dev/null); then
    log "chemins-proteges.txt illisible sur origin/main : tout est protégé"
    liste='*'
  fi
  while IFS= read -r m; do
    m=${m%%#*}
    m=${m//[[:space:]]/}
    if [ -n "$m" ]; then motifs+=("$m"); fi
  done <<<"$liste"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    if [[ $f != skai/* ]]; then
      printf '%s\n' "$f"
      continue
    fi
    for m in "${motifs[@]}"; do
      # shellcheck disable=SC2053 # $m est un motif glob, c'est voulu
      if [[ $f == $m ]]; then
        printf '%s\n' "$f"
        break
      fi
    done
  done
}

publier_review() { # <pr> <commit> <APPROVE|REQUEST_CHANGES> <fichier> <journal>
  ecrit "review $3 sur #$1" || return 0
  ghx api "repos/$REPO/pulls/$1/reviews" -f commit_id="$2" -f event="$3" -F body=@"$4" --silent 2>>"$5" ||
    log "échec : review $3 sur la PR #$1"
}

refuser() { # <pr> <raison> : renvoie la PR au dev et compte les refus de suite
  local pr=$1 labels
  labels=$(labels_de "$pr") || labels=''
  if a_label "$labels" refus-2; then
    besoin_humain "$pr" "troisième refus de suite ($2) : à toi de trancher."
    return 0
  fi
  retirer_labels "$pr" à-relire
  if a_label "$labels" refus-1; then
    retirer_labels "$pr" refus-1
    ajouter_labels "$pr" refus-2 à-corriger
  else
    ajouter_labels "$pr" refus-1 à-corriger
  fi
  log "PR #$pr renvoyée au dev : $2"
}

relire_pr() { # <pr> <branche> <commit>
  local pr=$1 branche=$2 sha=$3 journal prompt verdict rc fichiers proteges f avis tests
  journal=$(nouveau_journal "pr$pr")
  prompt=${journal%.log}.prompt.md
  tests=${journal%.log}.tests.log
  if ! git -C "$DEPOT" rev-parse -q --verify "$sha^{commit}" >/dev/null; then
    log "PR #$pr : commit $sha pas encore reçu, nouvel essai au prochain tour"
    return 0
  fi
  # 1. La branche doit être à jour avec main.
  git -C "$DEPOT" merge-base --is-ancestor origin/main "$sha"
  rc=$?
  if [ "$rc" = 1 ]; then
    ecrit "mise à jour de la PR #$pr avec main" || return 0
    if ghx api -X PUT "repos/$REPO/pulls/$pr/update-branch" -f expected_head_sha="$sha" --silent 2>>"$journal"; then
      log "PR #$pr en retard sur main : GitHub la met à jour"
    else
      log "PR #$pr en retard sur main, et GitHub ne peut pas la mettre à jour"
      f=$(mktemp)
      printf '%s\n' "La branche est en retard sur \`main\` et GitHub ne peut pas la mettre à jour (conflit probable). Fusionne \`origin/main\` dans la branche, résous les conflits, puis vérifie \`bash skai/test.sh\`." >"$f"
      commenter "$pr" "$f"
      rm -f "$f"
      retirer_labels "$pr" à-relire
      ajouter_labels "$pr" à-corriger
    fi
    return 0
  elif [ "$rc" != 0 ]; then
    log "PR #$pr : git merge-base a échoué (code $rc)"
    return 1
  fi
  fichiers=$(git -C "$DEPOT" diff --name-only --no-renames "origin/main...$sha")
  proteges=$(chemins_proteges <<<"$fichiers")
  if [ "$A_BLANC" = 1 ]; then
    prompt_review "$pr" "$branche" "$sha" "$fichiers" "$proteges" >"$prompt" || return 1
    log "à blanc : relirait la PR #$pr (tests, puis review) ; prompt : $prompt"
    return 0
  fi
  # 2. Les tests, avant de réveiller l'agent.
  if ! preparer_clone --detach "$sha" >>"$journal" 2>&1; then
    log "PR #$pr : checkout de $sha impossible"
    return 1
  fi
  log "PR #$pr : bash skai/test.sh"
  (cd "$DEPOT" && timeout -k 60 "$DUREE_TESTS" bash skai/test.sh </dev/null 9>&-) >"$tests" 2>&1
  rc=$?
  if [ "$rc" != 0 ]; then
    f=$(mktemp)
    {
      printf 'Les tests ne passent pas : `bash skai/test.sh` rend le code %s sur %s.\n\nFin du journal :\n\n````text\n' "$rc" "$sha"
      tail -n 60 "$tests"
      printf '````\n\nJournal complet : `%s`, devbox `%s`.\n' "$tests" "$(hostname)"
    } >"$f"
    commenter "$pr" "$f"
    rm -f "$f"
    refuser "$pr" "tests rouges"
    return 0
  fi
  # 3. La review.
  prompt_review "$pr" "$branche" "$sha" "$fichiers" "$proteges" >"$prompt" || return 1
  lancer_vibe "$prompt" "$journal"
  rc=$?
  verdict=$(lire_verdict APPROUVE CHANGEMENTS)
  avis=$DEPOT/$SORTIE/avis.md
  if [ "$rc" != 0 ] || [ -z "$verdict" ]; then
    besoin_humain "$pr" "la session de review n’a pas abouti (code vibe $rc, verdict ${verdict:-absent})" "$journal"
    return 0
  fi
  [ -s "$avis" ] || printf '%s\n' "(le reviewer n’a pas laissé d’avis écrit)" >"$avis"
  if [ "$verdict" = CHANGEMENTS ]; then
    publier_review "$pr" "$sha" REQUEST_CHANGES "$avis" "$journal"
    refuser "$pr" "changements demandés"
    return 0
  fi
  publier_review "$pr" "$sha" APPROVE "$avis" "$journal"
  if [ -n "$proteges" ]; then
    f=$(mktemp)
    sed 's/^/- `/; s/$/`/' <<<"$proteges" >"$f"
    besoin_humain "$pr" "PR approuvée par le reviewer, mais elle touche des chemins protégés : à toi de la fusionner." "$journal" "$f"
    rm -f "$f"
    return 0
  fi
  if ghx api -X PUT "repos/$REPO/pulls/$pr/merge" -f merge_method=squash -f sha="$sha" --silent 2>>"$journal"; then
    log "PR #$pr approuvée et fusionnée"
    ghx api -X DELETE "repos/$REPO/git/refs/heads/$branche" --silent 2>>"$journal" ||
      log "branche $branche non supprimée"
  else
    besoin_humain "$pr" "PR approuvée, mais GitHub refuse la fusion" "$journal"
  fi
}

# --- Boucle --------------------------------------------------------------------------------------

traiter() { # <action> <arguments>...
  case $1 in
    corriger) corriger_pr "$2" "$3" ;;
    nouvelle | reprendre) traiter_issue "$2" "$1" ;;
    relire) relire_pr "$2" "$3" "$4" ;;
    *) log "action inconnue : $*" ;;
  esac
}

boucle() {
  local tache dernier='' raison
  while :; do
    if ! git -C "$DEPOT" fetch -q --prune origin; then
      log "git fetch a échoué, nouvel essai dans $PAUSE s"
      if [ "$A_BLANC" = 1 ] || [ "$UNE_FOIS" = 1 ]; then return 1; fi
      sleep "$PAUSE"
      continue
    fi
    if ! tache=$(choisir_tache); then
      log "GitHub ne répond pas, nouvel essai dans $PAUSE s"
      if [ "$A_BLANC" = 1 ] || [ "$UNE_FOIS" = 1 ]; then return 1; fi
      sleep "$PAUSE"
      continue
    fi
    case $tache in
      '' | attente*)
        raison=${tache#attente }
        raison=${raison:-rien à faire}
        if [ "$raison" != "$dernier" ]; then
          log "$raison"
          dernier=$raison
        fi
        if [ "$A_BLANC" = 1 ] || [ "$UNE_FOIS" = 1 ]; then return 0; fi
        sleep "$PAUSE"
        continue
        ;;
    esac
    dernier=''
    log "tâche : $tache"
    # shellcheck disable=SC2086 # découpage voulu : action et arguments
    traiter $tache
    if [ "$A_BLANC" = 1 ] || [ "$UNE_FOIS" = 1 ]; then return 0; fi
  done
}

main() {
  local c login
  if [ $# -eq 0 ]; then
    usage >&2
    return 2
  fi
  while [ $# -gt 0 ]; do
    case $1 in
      --a-blanc) A_BLANC=1 ;;
      --une-fois) UNE_FOIS=1 ;;
      -h | --help)
        usage
        return 0
        ;;
      dev | reviewer | labels)
        if [ -n "$ROLE" ]; then
          usage >&2
          return 2
        fi
        ROLE=$1
        ;;
      *)
        if [ "$ROLE" != dev ] || [ -n "$VOIE" ]; then
          usage >&2
          return 2
        fi
        VOIE=$1
        ;;
    esac
    shift
  done
  case $ROLE in
    dev | reviewer | labels) ;;
    *)
      usage >&2
      return 2
      ;;
  esac
  for c in gh git flock timeout od; do
    command -v "$c" >/dev/null || die "commande introuvable : $c"
  done
  export GH_REPO=$REPO
  if [ "$ROLE" = labels ]; then
    creer_labels
    return
  fi
  DEPOT=$(git -C "$(dirname "$SCRIPT")" rev-parse --show-toplevel 2>/dev/null) ||
    die "boucle.sh doit être lancé depuis un clone du repo"
  case $ROLE in
    dev)
      [[ $VOIE =~ ^[a-z0-9-]+$ ]] || die "voie manquante ou invalide (ex. : bash skai/agents/boucle.sh dev socle)"
      git -C "$DEPOT" config user.email >/dev/null ||
        die "identité git manquante (git config --global user.name ... et user.email ...)"
      login=$(gh api user --jq .login 2>/dev/null) || die "gh ne répond pas (essaie : gh auth status)"
      NOM=dev-$VOIE
      ;;
    reviewer)
      [ -r "$TOKEN_BOT" ] || die "token du bot introuvable : $TOKEN_BOT"
      BOT=$(<"$TOKEN_BOT")
      login=$(GH_TOKEN=$BOT gh api user --jq .login 2>/dev/null) || die "GitHub refuse le token du bot ($TOKEN_BOT)"
      [ "$login" != "$HUMAIN" ] || die "$TOKEN_BOT contient le token de $HUMAIN, pas celui du bot"
      NOM=reviewer
      ;;
  esac
  if [ "$A_BLANC" != 1 ]; then verifier_vibe; fi
  mkdir -p "$ETAT/journaux" || die "impossible de créer $ETAT"
  if [ "$A_BLANC" != 1 ]; then
    exec 9>"$ETAT/$NOM.lock"
    flock -n 9 || die "une boucle $NOM tourne déjà sur cette devbox"
  fi
  exclure_sortie || die "impossible de configurer git dans $DEPOT"
  log "démarre : GitHub en tant que $login, clone $DEPOT$([ "$A_BLANC" = 1 ] && printf ', à blanc')"
  boucle
}

# Tout le script est lu avant de s'exécuter : un git checkout pendant la boucle ne le perturbe pas.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
  exit $?
fi
