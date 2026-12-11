#!/usr/bin/env bash
#true_method
#true_afm
# lns — создать символическую ссылку на объект.
# Использование: me lns SRC [DEST]
#   SRC   файл или каталог, на который указывает ссылка
#   DEST  существующий каталог (имя ссылки = basename SRC)
#         или полный путь создаваемой ссылки
#         (если DEST не задан, берётся AFM_OTHER_DIR из EAP/AFM)
set -euo pipefail

die() { printf 'me lns: %s\n' "$*" >&2; exit 1; }

usage() {
    cat >&2 <<'EOF'
Использование: me lns SRC [DEST]

  SRC   файл или каталог — цель символической ссылки
  DEST  существующий каталог (имя ссылки = имя SRC)
        или полный путь создаваемой ссылки
        (если DEST не задан, берётся AFM_OTHER_DIR)

Из AFM: Alt+2 → lns (модальное окно) или Alt+2 → eap (контекстный выбор).
EOF
    exit 1
}

if [ "$#" -eq 1 ] && [ -n "${AFM_OTHER_DIR:-}" ] && [ -d "${AFM_OTHER_DIR:-}" ]; then
    set -- "$1" "$AFM_OTHER_DIR"
fi

[ "$#" -eq 2 ] || usage

src=$1
dest=$2

[ -e "$src" ] || [ -L "$src" ] || die "источник не найден: $src"
src_abs=$(realpath -e -- "$src") || die "не удалось разрешить путь: $src"

if [ -d "$dest" ]; then
    dest_dir=$(realpath -e -- "$dest") || die "не удалось разрешить DEST: $dest"
    dest="$dest_dir/$(basename -- "$src_abs")"
fi

parent=$(dirname -- "$dest")
[ -d "$parent" ] || die "каталог назначения не существует: $parent"

if [ -e "$dest" ] || [ -L "$dest" ]; then
    die "назначение уже существует: $dest"
fi

dest_abs=$(realpath -m -- "$dest") || die "не удалось разрешить DEST: $dest"
[ "$src_abs" != "$dest_abs" ] || die "источник и ссылка совпадают: $src"

ln -s -- "$src_abs" "$dest" || die "не удалось создать ссылку: $dest"
printf 'OK: %s -> %s\n' "$dest" "$src_abs"
