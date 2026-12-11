#!/usr/bin/env bash
#true_method
#true_afm
# me mav [archive] [open|info] | me mav [open|info]
set -euo pipefail

usage() {
  cat <<'HELP'
mav — просмотр архивов через временный каталог AFM.
Использование: me mav [архив] [open|info]
Из AFM: архив берётся из AFM_SELECTED (объект под курсором).
Без аргументов: меню fzf с действиями open / info.
open: распаковать выбранный архив в tmp_mnt; файлы лежат прямо в папке архива.
info: сведения об архиве и его временном каталоге.
Распаковка удаляется автоматически, когда вы выходите из tmp_mnt в AFM.
HELP
}
case "${1:-}" in -h|--help) usage; exit 0;; esac
(( $# <= 2 )) || { usage >&2; exit 2; }

# Распакованные архивы видны в AFM через виртуальный пункт tmp_mnt [SB].
# AFM при выходе из tmp_mnt удаляет папки распаковки по маркерам в stateroot.
cachebase="${XDG_CACHE_HOME:-$HOME/.cache}/afm"
mountroot="$cachebase/tmp_mnt"
stateroot="$cachebase/mav"
archiver=''
for bin in 7zz 7z; do
  if command -v "$bin" >/dev/null 2>&1; then archiver=$(command -v "$bin"); break; fi
done
[[ -n "$archiver" ]] || { echo 'mav: установите 7zip (7z или 7zz)' >&2; exit 127; }

need_fzf() { command -v fzf >/dev/null 2>&1 || { echo 'mav: для интерактивного режима нужен fzf' >&2; exit 127; }; }

# Action menu comes FIRST, even when no archive argument was provided.
file_arg=''
action=''
if [[ "${1:-}" == open || "${1:-}" == info ]]; then
  action=$1
else
  file_arg=${1:-}
  action=${2:-}
  # Голый архив = open; меню остаётся только когда объект не задан явно.
  [[ -n "$file_arg" && -z "$action" ]] && action=open
fi
# An explicit path takes precedence; otherwise use the current AFM cursor.
[[ -n "$file_arg" ]] || file_arg=${AFM_SELECTED:-}
if [[ -z "$action" ]]; then
  need_fzf
  action=$(printf 'open\ninfo\n' | fzf --reverse --height=10 --prompt='mav > ') || exit 0
fi
case "$action" in open|info) ;; *) usage >&2; exit 2;; esac

# Outside AFM, explicit selection is available as a fallback.
select_file() {
  need_fzf
  local choice
  choice=$(find . -maxdepth 1 -type f -printf '%f\n' | sort | fzf --reverse --height=15 --prompt='Archive file > ') || return 1
  file_arg="./$choice"
}

if [[ -z "$file_arg" ]]; then
  if [[ ${AFM_CURRENT_DIR+x} ]]; then
    echo 'mav: в AFM нет файла под курсором; выбери архив' >&2
    exit 2
  fi
  echo 'mav: вне AFM выберите архив'
  select_file || exit 0
fi
file=$(realpath -e -- "$file_arg")
[[ -f "$file" ]] || { echo 'mav: нужен существующий файл архива' >&2; exit 2; }
identity=$(stat -Lc '%s:%Y:%y' -- "$file")
filehash=$(printf '%s\0%s' "$file" "$identity" | sha256sum | cut -c1-16)
base=$(basename -- "$file")
base=${base//[^[:alnum:]._ -]/_}
[[ -n "$base" ]] || base=archive
cache="$mountroot/${base}.${filehash}.archive"
ready="$stateroot/${base}.${filehash}.archive.ready"
cached() { [[ -f "$ready" && -d "$cache" && ! -L "$cache" ]]; }

open_archive() {
  if cached; then printf 'Уже распаковано: %s\n' "$cache"; return; fi
  command -v bwrap >/dev/null || { echo 'mav: нужен bubblewrap (bwrap)' >&2; return 127; }
  "$archiver" l -bd -- "$file" >/dev/null 2>&1 || { echo 'mav: архив не распознан или недоступен' >&2; return 1; }
  mkdir -p -- "$mountroot" "$stateroot"
  local stage
  stage=$(mktemp -d -- "$mountroot/.mav-stage.XXXXXXXX")
  # Explicit cleanup on failure, no shell RETURN trap leaking into other functions.
  if ! bwrap --die-with-parent --unshare-net --ro-bind / / \
       --bind "$stage" "$stage" --dev-bind /dev/null /dev/null \
       -- "$archiver" x -y -bd -o"$stage" -- "$file"; then
    rm -rf -- "$stage"
    echo 'mav: ошибка распаковки (или ограничения bwrap)' >&2
    return 1
  fi
  # Prevent extracted symlinks and special files from escaping the view.
  find "$stage" -type l -delete
  find "$stage" ! -type f ! -type d -delete
  if [[ -e "$cache" ]]; then
    rm -rf -- "$stage"
    if cached; then printf 'Уже распаковано: %s\n' "$cache"; return; fi
    echo 'mav: неполный кеш, очистите его вручную' >&2
    return 1
  fi
  mv -- "$stage" "$cache"
  printf '%s\n' "$file" > "$ready"
  printf 'Распаковано: %s\nОткройте tmp_mnt [SB] в AFM.\n' "$cache"
}

case "$action" in
  open) open_archive ;;
  info) printf 'Архив: %s\nКеш: %s\n' "$file" "$cache"; if cached; then echo 'Статус: готов'; else echo 'Статус: не создан'; fi ;;
esac
