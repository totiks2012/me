#!/bin/bash
#true_method
#true_afm

# Упаковка одного или нескольких файлов/каталогов.
#
# Использование:
#   pack.sh SOURCE1 [SOURCE2 ...]
#
# Упаковка выполняется через tgv.sh (gv): виден прогресс сжатия.
#
# Каталог назначения, формат и имя архива выбираются интерактивно (fzf):
#   • «Каталог выбранного» — каталог первого источника (активная панель);
#   • «Вторая панель»      — каталог второй панели.
#
# При запуске из AFM доступны переменные окружения:
#   AFM_CURRENT_DIR — каталог активной панели;
#   AFM_OTHER_DIR   — каталог второй панели.

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

# Режимы dispatcher:
#   pack archive ... → tgv (архивация через gv)
#   pack copy ...    → cpgv (копирование через cp)
#   pack ui ...      → старый интерактивный упаковщик
case "${1:-}" in
    archive|tgv)
        shift
        exec "$SCRIPT_DIR/tgv.sh" "$@"
        ;;
    copy|cp|cpgv)
        shift
        exec "$SCRIPT_DIR/cpgv.sh" "$@"
        ;;
    ui)
        shift
        ;;
esac

if [ "$#" -lt 1 ]; then
    echo "Использование: pack.sh [ui] SOURCE1 [SOURCE2 ...]"
    echo "                pack.sh archive [-f FORMAT] SRC... DEST  (tgv)"
    echo "                pack.sh copy SRC... DEST               (cpgv)"
    exit 1
fi

SOURCES=("$@")

if [ "${#SOURCES[@]}" -lt 1 ]; then
    echo "Ошибка: не указаны источники"
    exit 1
fi

SRC_DIRS=()

for SRC in "${SOURCES[@]}"; do
    if [ ! -e "$SRC" ]; then
        echo "Ошибка: источник не найден: $SRC"
        exit 1
    fi

    SRC_DIR=$(dirname -- "$SRC")
    SRC_NAME=$(basename -- "$SRC")
    SRC_DIR=$(cd -- "$SRC_DIR" && pwd -P) || exit 1

    SRC_DIRS+=("$SRC_DIR")
done

# --- Каталог «выбранного» (активная панель) ---
SEL_DIR="${SRC_DIRS[0]}"

# --- Каталог «второй панели» ---
SECOND_DIR=""
if [ -n "${AFM_OTHER_DIR:-}" ] && [ -d "${AFM_OTHER_DIR}" ]; then
    SECOND_DIR=$(cd -- "${AFM_OTHER_DIR}" && pwd -P)
fi

# --- Выбор каталога назначения ---
DEST_DIR="$SEL_DIR"
if [ -n "$SECOND_DIR" ] && [ "$SECOND_DIR" != "$SEL_DIR" ] && command -v fzf >/dev/null; then
    pick=$(printf '%s\t%s\n' \
        "Каталог выбранного" "$SEL_DIR" \
        "Вторая панель" "$SECOND_DIR" \
        | fzf --delimiter=$'\t' --with-nth=1,2 --reverse \
              --prompt='Куда сохранить > ' --header='Каталог для архива')
    [ -z "$pick" ] && { echo "Отменено."; exit 0; }
    DEST_DIR=$(printf '%s' "$pick" | cut -f2)
elif [ -n "$SECOND_DIR" ]; then
    DEST_DIR="$SECOND_DIR"
fi

if [ ! -d "$DEST_DIR" ]; then
    echo "Ошибка: каталог назначения не существует: $DEST_DIR"
    exit 1
fi

# --- Выбор формата ---
FORMAT="tar.gz"

if command -v fzf >/dev/null; then
    sel=$(printf '%s\n' tar.gz tar.bz2 tar.xz zip 7z \
        | fzf --reverse --prompt='Формат архива > ' --header='Формат упаковки')
    [ -z "$sel" ] && { echo "Отменено."; exit 0; }
    FORMAT="$sel"
fi

case "$FORMAT" in
    tar.gz)  EXT=".tar.gz" ;;
    tar.bz2) EXT=".tar.bz2" ;;
    tar.xz)  EXT=".tar.xz" ;;
    zip)     EXT=".zip" ;;
    7z)      EXT=".7z" ;;
    *)       echo "Ошибка: неизвестный формат: $FORMAT"; exit 1 ;;
esac

# --- Имя архива ---
DEFAULT_NAME=$(basename -- "${SOURCES[0]}")
if [ -f "${SOURCES[0]}" ] && [[ "$DEFAULT_NAME" == *.* ]]; then
    DEFAULT_NAME="${DEFAULT_NAME%.*}"
fi
[ -z "$DEFAULT_NAME" ] && DEFAULT_NAME="archive"
[ "${#SOURCES[@]}" -gt 1 ] && DEFAULT_NAME="${DEFAULT_NAME}_and_${#SOURCES[@]}"

ARCHIVE_NAME="$DEFAULT_NAME"
if [ -t 0 ]; then
    read -e -i "$DEFAULT_NAME" -p "Имя архива: " input_name || true
    [ -n "$input_name" ] && ARCHIVE_NAME="$input_name"
fi

case "${ARCHIVE_NAME,,}" in
    *"$EXT") ;;
    *) ARCHIVE_NAME="${ARCHIVE_NAME}${EXT}" ;;
esac

ARCHIVE="$DEST_DIR/$ARCHIVE_NAME"

if [ -e "$ARCHIVE" ]; then
    echo "Ошибка: архив уже существует: $ARCHIVE"
    exit 1
fi

# Упаковка делегируется tgv.sh: единая логика форматов и прогресс gv.
# tgv.sh сам проверяет источники, формат, дубли имён, архив внутри
# источника, целостность архива и отсутствие перезаписи.
exec "$SCRIPT_DIR/tgv.sh" --format "$FORMAT" "${SOURCES[@]}" "$ARCHIVE"
