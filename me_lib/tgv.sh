#!/usr/bin/env bash
#true_method
#true_afm
# tgv — архивация файлов и каталогов через gv.
#
# Использование:
#   me tgv [-f FORMAT] SRC [SRC...] DEST
#
# Форматы: tar.gz (по умолчанию), tar.bz2, tar.xz, zip, 7z.
# DEST — существующий каталог (имя создаётся как
# <имя>-YYYYmmdd-HHMMSS.<ext>) или явный путь архива.
#
# Переменные окружения:
#   GV_BIN    путь к gv (по умолчанию gv рядом со скриптом, затем из PATH, затем ~/.local/bin)
#   GV_RATE   лимит скорости gv (например, 8M)
#   GV_EXACT  =1 — точный размер (для tar — второй проход, для zip — двойное сжатие)
#   GV_QUIET  =1 — без прогресса (gv -q)
set -uo pipefail

die() { printf 'me tgv: %s\n' "$*" >&2; exit 1; }

usage() {
    cat >&2 <<'EOF'
Использование: me tgv [-f FORMAT] SRC [SRC...] DEST

  SRC     файлы и/или каталоги
  DEST    существующий каталог или явный путь архива
  -f, --format FORMAT
          tar.gz (по умолчанию), tar.bz2, tar.xz, zip, 7z

Если DEST — каталог, имя архива создаётся автоматически:
  <имя>-YYYYmmdd-HHMMSS.<ext>
При нескольких источниках к имени добавляется _and_N.

Прогресс:
  tar.*  — gv стоит до компрессора (честный поток tar);
  zip    — 7z пишет zip в stdout, gv считает сжатый поток;
  7z     — архив создаётся во временном каталоге, затем gv копирует
           его в приёмник (точный прогресс по размеру архива).

Переменные:
  GV_BIN    путь к gv (по умолчанию gv рядом со скриптом, затем из PATH, затем ~/.local/bin)
  GV_RATE   лимит скорости gv (например, 8M)
  GV_EXACT  =1 — точный размер (tar: второй проход; zip: двойное сжатие)
  GV_QUIET  =1 — без прогресса (gv -q)
EOF
    exit 1
}

normalize_format() {
    case "${1,,}" in
        tar.gz|tgz)          printf '%s\n' tar.gz ;;
        tar.bz2|tbz2|tbz)    printf '%s\n' tar.bz2 ;;
        tar.xz|txz)          printf '%s\n' tar.xz ;;
        zip)                 printf '%s\n' zip ;;
        7z)                  printf '%s\n' 7z ;;
        *)                   return 1 ;;
    esac
}

format_from_path() {
    case "${1,,}" in
        *.tar.gz|*.tgz)      printf '%s\n' tar.gz ;;
        *.tar.bz2|*.tbz2|*.tbz) printf '%s\n' tar.bz2 ;;
        *.tar.xz|*.txz)      printf '%s\n' tar.xz ;;
        *.zip)               printf '%s\n' zip ;;
        *.7z)                printf '%s\n' 7z ;;
        *)                   return 1 ;;
    esac
}

ext_for_format() {
    case "$1" in
        tar.gz)  printf '%s\n' .tar.gz ;;
        tar.bz2) printf '%s\n' .tar.bz2 ;;
        tar.xz)  printf '%s\n' .tar.xz ;;
        zip)     printf '%s\n' .zip ;;
        7z)      printf '%s\n' .7z ;;
    esac
}

FORMAT=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        -f|--format)
            [ "$#" -ge 2 ] || die "для $1 нужен аргумент"
            FORMAT=$2
            shift 2
            ;;
        --format=*)
            FORMAT=${1#*=}
            shift
            ;;
        -h|--help)
            usage
            ;;
        --)
            shift
            break
            ;;
        -*)
            die "неизвестная опция: $1"
            ;;
        *)
            break
            ;;
    esac
done

# Аргументы из AFM, если метод запущен без параметров.
if [ "$#" -eq 0 ] && [ -n "${AFM_SELECTED:-}" ] && [ -d "${AFM_OTHER_DIR:-}" ]; then
    AFM_SRCS=()
    if [ -n "${AFM_MARKED_JSON:-}" ] && [ "$AFM_MARKED_JSON" != "[]" ] && command -v python3 >/dev/null 2>&1; then
        mapfile -d '' AFM_SRCS < <(
            printf '%s' "$AFM_MARKED_JSON" | python3 -c 'import json,sys
try:
    for p in json.load(sys.stdin):
        sys.stdout.write(p + "\0")
except Exception:
    pass' 2>/dev/null
        )
    fi
    [ "${#AFM_SRCS[@]}" -gt 0 ] || AFM_SRCS=("$AFM_SELECTED")
    set -- "${AFM_SRCS[@]}" "$AFM_OTHER_DIR"
fi

[ "$#" -ge 2 ] || usage

DEST_ARG=${!#}
SOURCES=("${@:1:$#-1}")
[ -n "$DEST_ARG" ] || die "пустой DEST"

# --- формат и путь архива -------------------------------------------------
DEST_IS_DIR=0
if [ -d "$DEST_ARG" ]; then
    DEST_IS_DIR=1
    DEST_DIR=$(realpath -e -- "$DEST_ARG") || die "не удалось разрешить DEST: $DEST_ARG"
else
    DEST_PARENT=$(dirname -- "$DEST_ARG")
    DEST_DIR=$(cd -- "$DEST_PARENT" 2>/dev/null && pwd -P) || die "каталог назначения не существует: $DEST_PARENT"
    BASE_NAME=$(basename -- "$DEST_ARG")
fi

PATH_FORMAT=""
if [ "$DEST_IS_DIR" -eq 0 ]; then
    PATH_FORMAT=$(format_from_path "$BASE_NAME" 2>/dev/null || true)
fi

if [ -n "$FORMAT" ]; then
    FMT=$(normalize_format "$FORMAT") || die "неизвестный формат: $FORMAT"
    if [ "$DEST_IS_DIR" -eq 0 ] && [ -n "$PATH_FORMAT" ] && [ "$PATH_FORMAT" != "$FMT" ]; then
        die "формат '$FORMAT' не соответствует расширению: $BASE_NAME"
    fi
elif [ "$DEST_IS_DIR" -eq 1 ]; then
    FMT=tar.gz
elif [ -n "$PATH_FORMAT" ]; then
    FMT=$PATH_FORMAT
else
    case "$BASE_NAME" in
        *.*) die "не удалось определить формат по расширению: $BASE_NAME (укажите -f)" ;;
        *)   FMT=tar.gz ;;
    esac
fi

EXT=$(ext_for_format "$FMT")

if [ "$DEST_IS_DIR" -eq 1 ]; then
    BASE=$(basename -- "${SOURCES[0]}")
    [ "${#SOURCES[@]}" -gt 1 ] && BASE="${BASE}_and_${#SOURCES[@]}"
    ARCHIVE="$DEST_DIR/${BASE}-$(date +%Y%m%d-%H%M%S)${EXT}"
else
    ARCHIVE=$(realpath -s -m -- "$DEST_ARG") || die "не удалось разрешить DEST: $DEST_ARG"
    if [ "${BASE_NAME#*.}" = "$BASE_NAME" ] && [ ! -e "$ARCHIVE" ]; then
        ARCHIVE="${ARCHIVE}${EXT}"
    fi
fi

[ -e "$ARCHIVE" ] && die "архив уже существует: $ARCHIVE"

# --- источники ------------------------------------------------------------
SRC_PARENTS=()
SRC_NAMES=()
declare -A names_seen=()

for src in "${SOURCES[@]}"; do
    if [ ! -e "$src" ] && [ ! -L "$src" ]; then
        die "источник не найден: $src"
    fi

    name=$(basename -- "$src")
    parent=$(dirname -- "$src")

    if [ "$name" = "." ] || [ "$name" = ".." ] || [ "$name" = "/" ]; then
        resolved=$(realpath -e -- "$src") || die "не удалось разрешить путь: $src"
        name=$(basename -- "$resolved")
        parent=$(dirname -- "$resolved")
    else
        parent=$(cd -- "$parent" 2>/dev/null && pwd -P) || die "не удалось разрешить каталог: $parent"
    fi

    [ -n "$name" ] || die "не удалось получить имя источника: $src"
    [ "$name" != "/" ] || die "нельзя упаковать корень"

    if [ -n "${names_seen[$name]+x}" ]; then
        die "дублирующееся имя источника: $name (упакуйте по отдельности)"
    fi
    names_seen[$name]=1

    SRC_PARENTS+=("$parent")
    SRC_NAMES+=("$name")
done

# Архив не должен лежать внутри упаковываемого каталога.
ARCHIVE_REAL=$(realpath -m -- "$ARCHIVE") || die "не удалось разрешить путь архива: $ARCHIVE"
for i in "${!SRC_PARENTS[@]}"; do
    src_path="${SRC_PARENTS[$i]}/${SRC_NAMES[$i]}"
    if [ -d "$src_path" ]; then
        src_real=$(realpath -e -- "$src_path") || die "не удалось разрешить путь: $src_path"
        case "$ARCHIVE_REAL" in
            "$src_real"/*) die "архив не должен лежать внутри источника: $ARCHIVE_REAL" ;;
        esac
    fi
done

# --- gv и общие аргументы --------------------------------------------------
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

GV_BASE_ARGS=()
if [ "${GV_QUIET:-0}" = "1" ]; then
    GV_BASE_ARGS=(-q)
else
    GV_BASE_ARGS=(-p -e -b)
fi
[ -n "${GV_RATE:-}" ] && GV_BASE_ARGS+=(-L "$GV_RATE")

source_size_sum() {
    local deref=$1 total=0 s
    for i in "${!SRC_PARENTS[@]}"; do
        if [ "$deref" = "1" ]; then
            s=$(du -sbL -- "${SRC_PARENTS[$i]}/${SRC_NAMES[$i]}" | cut -f1) || return 1
        else
            s=$(du -sb -- "${SRC_PARENTS[$i]}/${SRC_NAMES[$i]}" | cut -f1) || return 1
        fi
        [ -n "$s" ] || return 1
        total=$((total + s))
    done
    printf '%s\n' "$total"
}

TMP_ARCHIVE=""
TMP_WORK=""
STAGE=""
cleanup() {
    [ -n "$TMP_ARCHIVE" ] && rm -f -- "$TMP_ARCHIVE"
    [ -n "$TMP_WORK" ] && rm -rf -- "$TMP_WORK"
    [ -n "$STAGE" ] && rm -rf -- "$STAGE"
}
trap cleanup EXIT

TMP_ARCHIVE=$(mktemp "$DEST_DIR/.tgv.XXXXXX") || die "не удалось создать временный файл в $DEST_DIR"

setup_stage() {
    STAGE=$(mktemp -d "${TMPDIR:-/tmp}/tgv-stage.XXXXXX") || die "не удалось создать staging-каталог"
    local i
    for i in "${!SRC_NAMES[@]}"; do
        ln -s -- "${SRC_PARENTS[$i]}/${SRC_NAMES[$i]}" "$STAGE/${SRC_NAMES[$i]}" \
            || die "не удалось создать staging-ссылку: ${SRC_NAMES[$i]}"
    done
}

verify_archive() {
    case "$FMT" in
        tar.gz)  gzip -t "$TMP_ARCHIVE" ;;
        tar.bz2) bzip2 -t "$TMP_ARCHIVE" ;;
        tar.xz)  xz -t "$TMP_ARCHIVE" ;;
        zip|7z)  7z t "$TMP_ARCHIVE" >/dev/null ;;
    esac
}

printf 'tgv: %s -> %s (%s, %d источник(ов))\n' \
    "${SOURCES[*]}" "$ARCHIVE" "$FMT" "${#SOURCES[@]}" >&2

case "$FMT" in
    tar.gz|tar.bz2|tar.xz)
        command -v tar >/dev/null 2>&1 || die "не установлен: tar"
        case "$FMT" in
            tar.gz)  COMPRESSOR=gzip ;;
            tar.bz2) COMPRESSOR=bzip2 ;;
            tar.xz)  COMPRESSOR=xz ;;
        esac
        command -v "$COMPRESSOR" >/dev/null 2>&1 || die "не установлен: $COMPRESSOR"

        TAR_ARGS=()
        for i in "${!SRC_PARENTS[@]}"; do
            nm=${SRC_NAMES[$i]}
            [[ "$nm" == -* ]] && nm="./$nm"
            TAR_ARGS+=(-C "${SRC_PARENTS[$i]}" "$nm")
        done

        if [ "${GV_EXACT:-0}" = "1" ]; then
            SIZE=$(tar cf - "${TAR_ARGS[@]}" | wc -c) || die "не удалось посчитать tar-поток"
            SIZE=${SIZE//[[:space:]]/}
        else
            SIZE=$(source_size_sum 0) || die "не удалось посчитать размер источников"
        fi

        if ! tar cf - "${TAR_ARGS[@]}" | "$GV" -s "$SIZE" "${GV_BASE_ARGS[@]}" | "$COMPRESSOR" > "$TMP_ARCHIVE"; then
            die "упаковка не удалась"
        fi
        ;;

    zip)
        command -v 7z >/dev/null 2>&1 || die "не установлен: 7z"
        setup_stage

        if [ "${GV_EXACT:-0}" = "1" ]; then
            SIZE=$(
                cd "$STAGE" && 7z a -bd -tzip -so -an -- "${SRC_NAMES[@]}" | wc -c
            ) || die "не удалось посчитать zip-поток"
            SIZE=${SIZE//[[:space:]]/}
        else
            SIZE=$(source_size_sum 1) || die "не удалось посчитать размер источников"
        fi

        if ! ( cd "$STAGE" && 7z a -bd -tzip -so -an -- "${SRC_NAMES[@]}" ) \
                | "$GV" -s "$SIZE" "${GV_BASE_ARGS[@]}" > "$TMP_ARCHIVE"; then
            die "zip: упаковка не удалась"
        fi
        ;;

    7z)
        command -v 7z >/dev/null 2>&1 || die "не установлен: 7z"
        setup_stage

        TMP_WORK=$(mktemp -d "${TMPDIR:-/tmp}/tgv-work.XXXXXX") || die "не удалось создать временный каталог"
        TMP_7Z="$TMP_WORK/archive.7z"

        if ! ( cd "$STAGE" && 7z a -bd -t7z "$TMP_7Z" -- "${SRC_NAMES[@]}" >/dev/null ); then
            die "7z: упаковка не удалась"
        fi
        [ -s "$TMP_7Z" ] || die "7z: создан пустой архив"

        SIZE=$(stat -c %s -- "$TMP_7Z") || die "не удалось узнать размер 7z-архива"
        if ! "$GV" -s "$SIZE" "${GV_BASE_ARGS[@]}" < "$TMP_7Z" > "$TMP_ARCHIVE"; then
            die "gv: копирование 7z-архива не удалось"
        fi
        ;;
esac

verify_archive || die "архив повреждён: $TMP_ARCHIVE"

chmod 0644 -- "$TMP_ARCHIVE"
ln -- "$TMP_ARCHIVE" "$ARCHIVE" || die "не удалось создать архив: $ARCHIVE"
rm -f -- "$TMP_ARCHIVE"
trap - EXIT

printf 'OK: %s (%s B)\n' "$ARCHIVE" "$(stat -c %s -- "$ARCHIVE")"
