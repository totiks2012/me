#!/usr/bin/env bash
#true_method
# me gvpack SRC DEST
#
# Упаковать файл/каталог SRC в tar.gz через gv: архив пишется атомарно,
# прогресс (полоса, байты, скорость, ETA) идёт в stderr.
#
# DEST — существующий каталог (имя архива генерируется как
# <имя>-YYYYmmdd-HHMMSS.tar.gz) или явный путь *.tar.gz / *.tgz.
#
# Переменные окружения:
#   GV_BIN    путь к gv (по умолчанию gv рядом со скриптом, затем gv из PATH,
#             затем ~/.local/bin/gv и ~/DEV/Gv/gv)
#   GV_RATE   лимит скорости, например 8M (чтобы успеть разглядеть прогресс)
#   GV_EXACT  =1 — точный размер tar-потока (второй проход по данным)
set -euo pipefail

die() { printf 'me gvpack: %s\n' "$*" >&2; exit 1; }

usage() {
    cat >&2 <<'EOF'
Использование: me gvpack SRC DEST

  SRC   файл или каталог для упаковки
  DEST  существующий каталог или путь архива (*.tar.gz, *.tgz)

Переменные:
  GV_BIN    путь к gv (по умолчанию gv рядом со скриптом, затем gv из PATH,
            затем ~/.local/bin/gv и ~/DEV/Gv/gv)
  GV_RATE   лимит скорости для gv (например, 8M)
  GV_EXACT  =1 — точный размер tar-потока (второй проход по данным)
EOF
    exit 1
}

[ "$#" -eq 2 ] || usage

SRC_ARG=$1
DEST_ARG=$2

[ -e "$SRC_ARG" ] || die "источник не найден: $SRC_ARG"
SRC=$(realpath -e -- "$SRC_ARG") || die "не удалось разрешить путь: $SRC_ARG"
SRC_PARENT=$(dirname -- "$SRC")
SRC_NAME=$(basename -- "$SRC")
[ "$SRC_PARENT" != "$SRC" ] || die "нельзя упаковать корень: $SRC"

GV=${GV_BIN:-}
if [ -z "$GV" ]; then
    # Универсально: ищем gv рядом с самим скриптом (me_lib/gv), в т.ч. если
    # скрипт запущен через симлинк из PATH.
    SELF=$(readlink -f -- "$0" 2>/dev/null || printf '%s' "$0")
    SELF_DIR=$(CDPATH= cd -- "$(dirname -- "$SELF")" && pwd -P) || SELF_DIR=""
    if [ -n "$SELF_DIR" ] && [ -x "$SELF_DIR/gv" ]; then
        GV="$SELF_DIR/gv"
    fi
fi
if [ -z "$GV" ] && command -v gv >/dev/null 2>&1; then
    GV=$(command -v gv)
fi
if [ -z "$GV" ]; then
    for cand in "$HOME/.local/bin/gv" "$HOME/DEV/Gv/gv"; do
        if [ -x "$cand" ]; then
            GV=$cand
            break
        fi
    done
fi
[ -n "$GV" ] || die "gv не найден: установи (make -C ~/DEV/Gv install) или задай GV_BIN"
[ -x "$GV" ] || die "gv не исполняемый: $GV"

for cmd in tar gzip du realpath; do
    command -v "$cmd" >/dev/null 2>&1 || die "не установлен: $cmd"
done

if [ -d "$DEST_ARG" ]; then
    DEST_DIR=$(realpath -e -- "$DEST_ARG")
    ARCHIVE="$DEST_DIR/${SRC_NAME}-$(date +%Y%m%d-%H%M%S).tar.gz"
elif [[ "$DEST_ARG" == *.tar.gz || "$DEST_ARG" == *.tgz ]]; then
    ARCHIVE=$(realpath -m -- "$DEST_ARG")
    DEST_DIR=$(dirname -- "$ARCHIVE")
    [ -d "$DEST_DIR" ] || die "каталог назначения не существует: $DEST_DIR"
else
    die "DEST: нужен существующий каталог или путь *.tar.gz/*.tgz: $DEST_ARG"
fi

[ -e "$ARCHIVE" ] && die "архив уже существует: $ARCHIVE"

if [ -d "$SRC" ]; then
    case "$ARCHIVE" in
        "$SRC"/*) die "архив не должен лежать внутри источника: $ARCHIVE" ;;
    esac
fi

TMP=$(mktemp "$DEST_DIR/.gvpack.XXXXXX") || die "не удалось создать файл в $DEST_DIR"
trap 'rm -f -- "$TMP"' EXIT

if [ "${GV_EXACT:-0}" = "1" ]; then
    SIZE=$(tar cf - -C "$SRC_PARENT" -- "$SRC_NAME" | wc -c)
    SIZE=${SIZE//[[:space:]]/}
else
    SIZE=$(du -sb -- "$SRC" | cut -f1)
fi

GV_ARGS=(-s "$SIZE" -p -e -b)
if [ -n "${GV_RATE:-}" ]; then
    GV_ARGS+=(-L "$GV_RATE")
fi

printf 'gvpack: %s\n' "$SRC" >&2
printf 'gvpack: -> %s (tar-поток ~ %s B)\n' "$ARCHIVE" "$SIZE" >&2

if ! tar cf - -C "$SRC_PARENT" -- "$SRC_NAME" | "$GV" "${GV_ARGS[@]}" | gzip > "$TMP"; then
    die "упаковка не удалась"
fi

gzip -t "$TMP" || die "архив повреждён: $TMP"
chmod 0644 -- "$TMP"
ln -- "$TMP" "$ARCHIVE" || die "не удалось создать архив: $ARCHIVE"
rm -f -- "$TMP"
trap - EXIT

printf 'OK: %s (%s B)\n' "$ARCHIVE" "$(stat -c %s -- "$ARCHIVE")"
