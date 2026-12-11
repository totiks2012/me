#!/usr/bin/env bash
#true_method
#true_afm
# me ach [флаги] [list|all] — инспекция и очистка кэша AFM (tmp_mnt + mav)
set -euo pipefail

have() { command -v "$1" >/dev/null 2>&1; }

cachebase="${XDG_CACHE_HOME:-$HOME/.cache}/afm"
mountroot="$cachebase/tmp_mnt"
stateroot="$cachebase/mav"

usage() {
  cat <<HELP
ach — инспекция и безопасная очистка кэша AFM.

Использование:
  me ach                 интерактивное меню fzf (цикл)
  me ach list            показать элементы (неинтерактивно)
  me ach all             размонтировать и удалить весь кэш

Флаги:
  -n, --dry-run             только показать, что будет сделано
  -f, --force               разрешить umount -l для занятых точек
      --no-parallel-check   не проверять другие запущенные AFM для all
  -h, --help                эта справка

Кэш: ${cachebase}/tmp_mnt (маунты msb и распаковки mav)
      ${cachebase}/mav (*.ready)
HELP
}

# --- определение собственного файла (для fzf --preview) ---
self=$(realpath -e -- "$0" 2>/dev/null || printf '%s' "$0")

disp_path() {
  local s=$1
  s=${s//\\/\\\\}
  s=${s//$'\n'/\\n}
  s=${s//$'\t'/\\t}
  printf '%s' "$s"
}

decode_mount_path() {
  local p=$1
  p=${p//\\040/ }
  p=${p//\\011/$'\t'}
  p=${p//\\012/$'\n'}
  p=${p//\\134/\\}
  printf '%s' "$p"
}

human_size() {
  local b=${1:-0}
  [[ $b =~ ^[0-9]+$ ]] || b=0
  if have numfmt; then
    numfmt --to=iec -- "$b" 2>/dev/null || printf '%sB' "$b"
  else
    printf '%sB' "$b"
  fi
}

size_of() {
  local p=$1 s=''
  if [[ -d $p && ! -L $p ]]; then
    s=$(du -sbx -- "$p" 2>/dev/null | cut -f1) || s=''
  else
    s=$(stat -c %s -- "$p" 2>/dev/null) || s=''
  fi
  printf '%s' "${s:-0}"
}

age_of() {
  local p=$1 t now d
  t=$(stat -c %Y -- "$p" 2>/dev/null) || t=''
  if [[ ! $t =~ ^[0-9]+$ ]]; then
    printf '?'
    return
  fi
  now=$(date +%s)
  d=$((now - t))
  if ((d < 0)); then
    d=0
  fi
  if ((d < 60)); then
    printf '%ds' "$d"
  elif ((d < 3600)); then
    printf '%dm' "$((d / 60))"
  elif ((d < 86400)); then
    printf '%dh' "$((d / 3600))"
  else
    printf '%dd' "$((d / 86400))"
  fi
}

# --- сбор элементов ---
# KIND/IPATH/ISIZE/IAGE — параллельные массивы. fast=1 не считает размеры
# (используется в fzf --preview, где важна скорость).
KIND=()
IPATH=()
ISIZE=()
IAGE=()

collect_mounts() {
  MOUNTS=()
  local line mp dpath
  [[ -r /proc/self/mounts ]] || return 0
  while IFS= read -r line; do
    read -r _ mp _ _ <<<"$line" || continue
    [[ -n ${mp:-} ]] || continue
    dpath=$(decode_mount_path "$mp")
    if [[ $dpath == "$mountroot"/* ]]; then
      MOUNTS+=("$dpath")
    fi
  done < /proc/self/mounts
}

is_mount_path() {
  local want=$1 m
  ((${#MOUNTS[@]})) || return 1
  for m in "${MOUNTS[@]}"; do
    if [[ $m == "$want" ]]; then
      return 0
    fi
  done
  return 1
}

scan_items() {
  local fast=${1:-0}
  KIND=()
  IPATH=()
  ISIZE=()
  IAGE=()
  collect_mounts

  local m
  if ((${#MOUNTS[@]})); then
    for m in "${MOUNTS[@]}"; do
      KIND+=("mount")
      IPATH+=("$m")
      if ((fast)); then
        ISIZE+=("")
        IAGE+=("")
      else
        ISIZE+=("$(size_of "$m")")
        IAGE+=("$(age_of "$m")")
      fi
    done
  fi

  local p base
  if [[ -d $mountroot ]]; then
    while IFS= read -r -d '' p; do
      if is_mount_path "$p"; then
        continue
      fi
      base=$(basename -- "$p")
      if [[ -d $p && ! -L $p && $base == *.archive ]]; then
        KIND+=("extract")
      else
        KIND+=("stray")
      fi
      IPATH+=("$p")
      if ((fast)); then
        ISIZE+=("")
        IAGE+=("")
      else
        ISIZE+=("$(size_of "$p")")
        IAGE+=("$(age_of "$p")")
      fi
    done < <(find "$mountroot" -mindepth 1 -maxdepth 1 -print0 2>/dev/null)
  fi

  local cache
  if [[ -d $stateroot ]]; then
    while IFS= read -r -d '' p; do
      base=$(basename -- "$p")
      cache=${base%.ready}
      if [[ -n $cache && -d "$mountroot/$cache" && ! -L "$mountroot/$cache" ]]; then
        continue
      fi
      KIND+=("marker")
      IPATH+=("$p")
      if ((fast)); then
        ISIZE+=("")
        IAGE+=("")
      else
        ISIZE+=("$(size_of "$p")")
        IAGE+=("$(age_of "$p")")
      fi
    done < <(find "$stateroot" -mindepth 1 -maxdepth 1 -type f -name '*.ready' -print0 2>/dev/null)
  fi
}

total_bytes() {
  local i sum=0
  for ((i = 0; i < ${#ISIZE[@]}; i++)); do
    if [[ ${ISIZE[i]:-} =~ ^[0-9]+$ ]]; then
      sum=$((sum + ISIZE[i]))
    fi
  done
  printf '%s' "$sum"
}

list_items() {
  scan_items
  local n=${#KIND[@]}
  if ((n == 0)); then
    echo 'Кэш AFM пуст.'
    return 0
  fi
  printf '%-8s %-60s %10s %7s\n' 'ТИП' 'ИМЯ' 'РАЗМЕР' 'ВОЗРАСТ'
  local i
  for ((i = 0; i < n; i++)); do
    printf '%-8s %-60s %10s %7s\n' \
      "${KIND[i]}" "$(disp_path "${IPATH[i]}")" \
      "$(human_size "${ISIZE[i]:-0}")" "${IAGE[i]:-?}"
  done
  printf 'элементов %d, суммарно %s\n' "$n" "$(human_size "$(total_bytes)")"
}

# --- проверка параллельных AFM ---
pid_is_afm() {
  local pid=$1 exe comm
  exe=$(readlink -- "/proc/$pid/exe" 2>/dev/null) || exe=''
  case ${exe##*/} in
    afm|afm_linux_x86_64) return 0 ;;
  esac
  comm=$(cat "/proc/$pid/comm" 2>/dev/null) || comm=''
  case $comm in
    afm|afm_linux_x86_6) return 0 ;;
  esac
  return 1
}

find_afm_ancestor() {
  local pid=$$ depth=0
  while [[ $pid =~ ^[0-9]+$ ]] && ((pid > 1)) && ((depth < 64)); do
    if pid_is_afm "$pid"; then
      printf '%s' "$pid"
      return 0
    fi
    pid=$(awk '/^PPid:/{print $2}' "/proc/$pid/status" 2>/dev/null) || break
    [[ -n ${pid:-} ]] || break
    depth=$((depth + 1))
  done
  return 0
}

other_afm_count() {
  local own pid d n=0
  own=$(find_afm_ancestor)
  for d in /proc/[0-9]*; do
    pid=${d##*/}
    [[ $pid =~ ^[0-9]+$ ]] || continue
    if [[ $pid == "$$" ]]; then
      continue
    fi
    if [[ -n $own && $pid == "$own" ]]; then
      continue
    fi
    if pid_is_afm "$pid"; then
      n=$((n + 1))
    fi
  done
  printf '%d' "$n"
}

# --- удаление ---
UNMOUNTED=0
DELETED=0
SKIPPED=0

reset_counts() { UNMOUNTED=0; DELETED=0; SKIPPED=0; }

umount_path() {
  local path=$1
  local -a cmd
  if ((EUID == 0)); then
    cmd=(umount -- "$path")
  else
    cmd=(sudo -n umount -- "$path")
  fi
  if "${cmd[@]}" 2>/dev/null; then
    return 0
  fi
  if ((force)); then
    if ((EUID == 0)); then
      cmd=(umount -l -- "$path")
    else
      cmd=(sudo -n umount -l -- "$path")
    fi
    if "${cmd[@]}" 2>/dev/null; then
      return 0
    fi
  fi
  return 1
}

delete_one() {
  local kind=$1 path=$2 paired
  case $kind in
    mount)
      if ((dry)); then
        printf '[dry-run] umount -- %s\n' "$(disp_path "$path")"
        return 0
      fi
      if umount_path "$path"; then
        rmdir -- "$path" 2>/dev/null || true
        UNMOUNTED=$((UNMOUNTED + 1))
        DELETED=$((DELETED + 1))
      else
        printf 'занято, пропущено: %s\n' "$(disp_path "$path")" >&2
        SKIPPED=$((SKIPPED + 1))
      fi
      ;;
    extract)
      if ((dry)); then
        printf '[dry-run] rm -rf -- %s\n' "$(disp_path "$path")"
        return 0
      fi
      rm -rf -- "$path"
      paired="$stateroot/$(basename -- "$path").ready"
      if [[ -e $paired || -L $paired ]]; then
        rm -f -- "$paired"
      fi
      DELETED=$((DELETED + 1))
      ;;
    marker|stray)
      if ((dry)); then
        printf '[dry-run] rm -rf -- %s\n' "$(disp_path "$path")"
        return 0
      fi
      rm -rf -- "$path"
      DELETED=$((DELETED + 1))
      ;;
  esac
}

report() {
  printf 'размонтировано %d, удалено %d, пропущено (занято) %d\n' \
    "$UNMOUNTED" "$DELETED" "$SKIPPED"
}

confirm() {
  local prompt=$1 reply=''
  printf '%s' "$prompt" >&2
  if ! { read -r reply </dev/tty; } 2>/dev/null; then
    reply=''
  fi
  case $reply in
    y|Y|yes|YES|да|Да|ДА) return 0 ;;
  esac
  return 1
}

delete_selected() {
  local -a ids=("$@")
  ((${#ids[@]})) || return 0
  if ((dry == 0)); then
    if ! confirm "Удалить выбранные элементы (${#ids[@]})? [y/N] "; then
      echo 'Отменено.' >&2
      return 0
    fi
  fi
  reset_counts
  local i
  for i in "${ids[@]}"; do
    [[ $i =~ ^[0-9]+$ ]] || continue
    delete_one "${KIND[i]:-}" "${IPATH[i]:-}"
  done
  if ((dry == 0)); then
    report
  fi
  return 0
}

remove_nonmount_contents() {
  [[ -d $mountroot ]] || return 0
  collect_mounts
  local p m skip
  while IFS= read -r -d '' p; do
    skip=0
    if ((${#MOUNTS[@]})); then
      for m in "${MOUNTS[@]}"; do
        if [[ $p == "$m" || $p == "$m"/* ]]; then
          skip=1
          break
        fi
      done
    fi
    if ((skip)); then
      continue
    fi
    rm -rf -- "$p"
    DELETED=$((DELETED + 1))
  done < <(find "$mountroot" -mindepth 1 -maxdepth 1 -print0 2>/dev/null)
  rmdir -- "$mountroot" 2>/dev/null || true
}

delete_all() {
  local others=0
  if ((parcheck)); then
    others=$(other_afm_count)
  fi
  if ((others > 0)); then
    if ((dry)); then
      printf '[dry-run] найдено других AFM: %d\n' "$others" >&2
    elif ! confirm "Работает ещё ${others} AFM; снести их маунты? [y/N] "; then
      echo 'Отменено, ничего не удалено.' >&2
      return 1
    fi
  fi

  reset_counts
  collect_mounts
  local m
  if ((${#MOUNTS[@]})); then
    for m in "${MOUNTS[@]}"; do
      if ((dry)); then
        printf '[dry-run] umount -- %s\n' "$(disp_path "$m")"
      elif umount_path "$m"; then
        rmdir -- "$m" 2>/dev/null || true
        UNMOUNTED=$((UNMOUNTED + 1))
        DELETED=$((DELETED + 1))
      else
        printf 'занято, пропущено: %s\n' "$(disp_path "$m")" >&2
        SKIPPED=$((SKIPPED + 1))
      fi
    done
  fi

  if ((dry)); then
    printf '[dry-run] rm -rf содержимое %s (кроме занятых маунтов)\n' "$(disp_path "$mountroot")"
    printf '[dry-run] rm -rf %s\n' "$(disp_path "$stateroot")"
    return 0
  fi

  remove_nonmount_contents
  rm -rf -- "$stateroot"
  report
  return 0
}

# --- fzf ---
do_preview() {
  local idx=${1:-}
  scan_items 1
  if [[ $idx == ALL ]]; then
    printf 'Удалить ВСЁ:\n'
    printf -- '- размонтировать все точки в %s\n' "$mountroot"
    printf -- '- удалить содержимое %s\n' "$mountroot"
    printf -- '- удалить %s\n' "$stateroot"
    return 0
  fi
  [[ $idx =~ ^[0-9]+$ ]] || return 0
  local kind=${KIND[idx]:-} path=${IPATH[idx]:-}
  [[ -n $path ]] || return 0
  case $kind in
    mount) ls -la -- "$path" 2>/dev/null ;;
    extract)
      ls -la -- "$path" 2>/dev/null
      du -sh -- "$path" 2>/dev/null
      ;;
    marker)
      printf 'Маркер: %s\n' "$path"
      local archive
      archive=$(cat -- "$path" 2>/dev/null || true)
      printf 'Архив: %s\n' "$archive"
      if [[ -n $archive && -f $archive ]]; then
        echo 'Архив существует'
      else
        echo 'Архив отсутствует'
      fi
      ;;
    stray)
      if [[ -d $path && ! -L $path ]]; then
        ls -la -- "$path" 2>/dev/null
      else
        stat -c '%A %s %y %n' -- "$path" 2>/dev/null || ls -la -- "$path" 2>/dev/null
      fi
      ;;
  esac
}

interactive_menu() {
  if ! have fzf; then
    echo 'ach: для интерактивного режима нужен fzf; показываю список.' >&2
    list_items
    return 127
  fi
  local preview_cmd
  preview_cmd="$(printf '%q' "$self") __preview {1}"

  while true; do
    scan_items
    local n=${#KIND[@]}
    if ((n == 0)); then
      echo 'Кэш AFM пуст.'
      return 0
    fi
    local -a lines=("ALL"$'\t'"ALL"$'\t'"⚠ Удалить всё (tmp_mnt + маркеры)"$'\t\t')
    local i
    for ((i = 0; i < n; i++)); do
      lines+=("$i"$'\t'"${KIND[i]}"$'\t'"$(disp_path "${IPATH[i]}")"$'\t'"$(human_size "${ISIZE[i]:-0}")"$'\t'"${IAGE[i]:-?}")
    done
    local header
    header="элементов ${n}, суммарно $(human_size "$(total_bytes)") | Tab — выбрать, Enter — удалить, Esc — выход"

    local sel='' rc=0
    sel=$(printf '%s\n' "${lines[@]}" | fzf --multi --reverse \
      --delimiter=$'\t' --with-nth='2,3,4,5' \
      --prompt='ach > ' --header="$header" \
      --preview="$preview_cmd" --preview-window='right:60%:wrap') || rc=$?
    if ((rc != 0)) || [[ -z $sel ]]; then
      return 0
    fi

    local -a chosen=()
    local has_all=0 line idx
    while IFS= read -r line; do
      [[ -n $line ]] || continue
      idx=${line%%$'\t'*}
      if [[ $idx == ALL ]]; then
        has_all=1
      else
        chosen+=("$idx")
      fi
    done <<<"$sel"

    if ((has_all)); then
      delete_all || continue
    else
      if ((${#chosen[@]})); then
        delete_selected "${chosen[@]}"
      fi
    fi
  done
}

# --- разбор аргументов ---
dry=0
force=0
parcheck=1
action=''

if [[ ${1:-} == __preview ]]; then
  do_preview "${2:-}"
  exit 0
fi

while (($#)); do
  case $1 in
    -h|--help)
      usage
      exit 0
      ;;
    -n|--dry-run) dry=1 ;;
    -f|--force) force=1 ;;
    --no-parallel-check) parcheck=0 ;;
    list|all) action=$1 ;;
    *)
      echo "ach: неизвестный аргумент: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
  shift
done

case $action in
  list) list_items ;;
  all) delete_all ;;
  '') interactive_menu ;;
esac