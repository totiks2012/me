#!/bin/bash
#true_method
#true_afm
# $1 — путь к архиву, $2 — каталог назначения
set -e

ARCHIVE="$1"
DEST="$2"

if [ -z "$ARCHIVE" ] || [ -z "$DEST" ]; then
    echo "Ошибка: не передан архив или путь назначения" >&2
    exit 1
fi

if [ ! -f "$ARCHIVE" ]; then
    echo "Ошибка: архив не найден или не является файлом: $ARCHIVE" >&2
    exit 1
fi

mkdir -p "$DEST"

case "$ARCHIVE" in
    *.tar.gz|*.tgz)
        tar -xzf "$ARCHIVE" -C "$DEST"
        ;;
    *.tar.bz2|*.tbz2)
        tar -xjf "$ARCHIVE" -C "$DEST"
        ;;
    *.tar.xz|*.txz)
        tar -xJf "$ARCHIVE" -C "$DEST"
        ;;
    *.zip)
        unzip -o "$ARCHIVE" -d "$DEST"
        ;;
    *.7z)
        7z x "$ARCHIVE" -o"$DEST"
        ;;
    *)
        echo "Неизвестный формат: $ARCHIVE" >&2
        exit 1
        ;;
esac

printf '\n✓ Распаковано в: %s\n' "$DEST"
