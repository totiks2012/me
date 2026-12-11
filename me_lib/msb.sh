#!/usr/bin/env bash
#true_method
#true_afm
# me msb /path/file.sb [mount|umount|open|info]
set -euo pipefail
usage() { cat <<'HELP'
msb — управление монтированием SquashFS .sb.
Использование: msb /путь/файл.sb [mount|umount|open|info]
Без действия показывает меню fzf. mount создаёт точку в ~/.cache/afm/tmp_mnt,
доступную через виртуальный пункт tmp_mnt [SB] в AFM. open — синоним mount, без перехода в каталог.
HELP
}
case "${1:-}" in -h|--help) usage; exit 0;; esac
[[ $# -ge 1 && $# -le 2 ]] || { usage >&2; exit 2; }
file=$(realpath -e -- "$1")
[[ -f $file && $file == *.sb ]] || { echo 'Нужен существующий файл .sb' >&2; exit 2; }
# Тот же принцип уникального пути, что и в msb-mc.
cachebase="${XDG_CACHE_HOME:-$HOME/.cache}/afm"
mountroot="$cachebase/tmp_mnt"
# Unique stable name; safe for paths containing spaces or special characters.
filehash=$(printf '%s' "$file" | sha256sum | cut -c1-12)
mountpoint="$mountroot/$(basename -- "$file").$filehash"
# Проверяем точно точку монтирования, не родительский mount.
mounted() { mountpoint -q -- "$mountpoint"; }
priv=(); (( EUID == 0 )) || priv=(sudo)
mount_sb() {
  if mounted; then echo "Уже смонтирован: $mountpoint"; return; fi
  mkdir -p -- "$mountroot"
  "${priv[@]}" mkdir -p -- "$mountpoint"
  if ! "${priv[@]}" mount -t squashfs -o loop,ro -- "$file" "$mountpoint"; then
    "${priv[@]}" rmdir -- "$mountpoint" 2>/dev/null || :
    return 1
  fi
  echo "Смонтирован: $mountpoint"
}
umount_sb() {
  mounted || { echo 'Образ не смонтирован'; return 0; }
  "${priv[@]}" umount -- "$mountpoint"
  "${priv[@]}" rmdir -- "$mountpoint" 2>/dev/null || :
  # Remove the collection only if it is empty. Never delete mounted contents.
  rmdir -- "$mountroot" 2>/dev/null || :
  echo "Размонтирован: $mountpoint"
}
open_sb() {
  # Никакого cd/xdg-open: навигация принадлежит AFM.
  mount_sb
}
action=${2:-}
if [[ -z $action ]]; then
  command -v fzf >/dev/null || { echo 'Нужен fzf или явное действие mount|umount|open|info' >&2; exit 127; }
  if mounted; then options=$'umount\ninfo'; else options=$'mount\ninfo'; fi
  action=$(printf '%s\n' "$options" | fzf --prompt='SB > ' --height=8 --reverse) || exit 0
fi
case "$action" in
  mount) mount_sb;;
  umount|unmount) umount_sb;;
  open) open_sb;;
  info) printf 'Образ: %s\nТочка: %s\nСтатус: ' "$file" "$mountpoint"; if mounted; then echo 'смонтирован'; else echo 'не смонтирован'; fi;;
  *) usage >&2; exit 2;;
esac
