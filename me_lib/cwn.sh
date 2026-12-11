#!/usr/bin/env bash
#true_method
#true_afm
# cwn — копирование из-под root в каталог puppy и смена владельца на puppy:puppy.
#
# Использование:
#   me cwn [-d DIR] SRC [SRC...]
#   me cwn -n PATH [PATH...]
#   me cwn                      # из AFM: отмеченные/текущий объект
#
# Копирование (по умолчанию):
#   копирует источники в ~puppy (или в -d DIR / вторую панель AFM, если она
#   находится внутри ~puppy) и рекурсивно делает владельцем puppy:puppy.
#   Существующие файлы не перезаписываются.
#
# -n, --chown-only:
#   не копирует, а только рекурсивно меняет владельца уже лежащих в ~puppy
#   файлов/каталогов на puppy:puppy.
#
# Из AFM доступны переменные:
#   AFM_SELECTED    — объект под курсором;
#   AFM_MARKED_JSON — JSON-массив отмеченных объектов;
#   AFM_OTHER_DIR   — каталог второй панели.
#
# Требуется запуск от root. Метод не трогает пути вне домашнего каталога puppy.

set -euo pipefail

die() { printf 'me cwn: %s\n' "$*" >&2; exit 1; }

usage() {
    cat <<'EOF'
Использование:
  me cwn [-d DIR] SRC [SRC...]   скопировать в ~puppy и сменить владельца
  me cwn -n PATH [PATH...]       только сменить владельца на puppy:puppy
  me cwn                         из AFM: отмеченные/текущий объект

Опции:
  -d, --dest DIR   каталог назначения внутри ~puppy (по умолчанию ~puppy,
                   либо вторая панель AFM, если она внутри ~puppy)
  -n, --chown-only не копировать, только рекурсивно сменить владельца
      --skip-owned с -n: пропускать объекты, уже принадлежащие puppy:puppy
  -h, --help       эта справка

Копирование выполняется от root. Существующие файлы не перезаписываются.
Владельцем скопированных файлов и каталогов становится puppy:puppy.
EOF
}

CHOWN_ONLY=0
SKIP_OWNED=0
DEST_ARG=""

while [ "$#" -gt 0 ]; do
    case "$1" in
        -n|--chown-only)
            CHOWN_ONLY=1
            shift
            ;;
        -d|--dest)
            [ "$#" -ge 2 ] || die "после $1 нужен каталог"
            DEST_ARG=$2
            shift 2
            ;;
        --dest=*)
            DEST_ARG=${1#--dest=}
            shift
            ;;
        -d?*)
            DEST_ARG=${1#-d}
            shift
            ;;
        --skip-owned)
            SKIP_OWNED=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        --)
            shift
            break
            ;;
        -*)
            die "неизвестная опция: $1 (см. me cwn -h)"
            ;;
        *)
            break
            ;;
    esac
done

if [ "$SKIP_OWNED" -eq 1 ] && [ "$CHOWN_ONLY" -ne 1 ]; then
    die "--skip-owned используется только с -n/--chown-only"
fi

[ "$(id -u)" -eq 0 ] || die "метод должен запускаться от root"

entry=$(getent passwd puppy) || die "пользователь puppy не найден"
IFS=: read -r _ _ P_UID P_GID _ P_HOME _ <<<"$entry"
[ -n "${P_UID:-}" ] && [ -n "${P_GID:-}" ] && [ -n "${P_HOME:-}" ] \
    || die "не удалось определить uid/gid/home пользователя puppy"
case "$P_HOME" in
    /*) ;;
    *) die "домашний каталог puppy не абсолютный: $P_HOME" ;;
esac
[ -d "$P_HOME" ] || die "домашний каталог puppy не найден: $P_HOME"
HOME_REAL=$(realpath -e -- "$P_HOME") || die "не удалось разрешить домашний каталог puppy: $P_HOME"

is_inside_home() {
    case "$1" in
        "$HOME_REAL"|"$HOME_REAL"/*) return 0 ;;
        *) return 1 ;;
    esac
}

# Источники: argv, иначе AFM_MARKED_JSON, иначе AFM_SELECTED.
SOURCES=("$@")
if [ "${#SOURCES[@]}" -eq 0 ] && [ -n "${AFM_MARKED_JSON:-}" ] && [ "${AFM_MARKED_JSON}" != "[]" ]; then
    afm_marked=()
    if command -v python3 >/dev/null 2>&1; then
        mapfile -d '' -t afm_marked < <(
            printf '%s' "$AFM_MARKED_JSON" | python3 -c 'import json,sys
try:
    for p in json.load(sys.stdin):
        sys.stdout.write(str(p) + "\0")
except Exception:
    pass' 2>/dev/null
        )
    elif command -v jq >/dev/null 2>&1; then
        mapfile -d '' -t afm_marked < <(
            printf '%s' "$AFM_MARKED_JSON" | jq -j '.[] | (. + "\u0000")' 2>/dev/null
        )
    else
        printf 'me cwn: python3/jq не найдены — беру только AFM_SELECTED\n' >&2
    fi
    SOURCES=("${afm_marked[@]}")
fi
if [ "${#SOURCES[@]}" -eq 0 ] && [ -n "${AFM_SELECTED:-}" ]; then
    SOURCES=("$AFM_SELECTED")
fi

[ "${#SOURCES[@]}" -gt 0 ] || { usage >&2; exit 2; }

for src in "${SOURCES[@]}"; do
    [ -e "$src" ] || [ -L "$src" ] || die "источник не найден: $src"
done

if [ "$CHOWN_ONLY" -eq 1 ]; then
    [ -z "$DEST_ARG" ] || die "-d несовместим с -n/--chown-only"

    # Путь проверяется по реальному родителю: сам объект может быть симлинком,
    # тогда chown -h меняет владельца ссылки, не трогая её цель.
    for src in "${SOURCES[@]}"; do
        parent=$(dirname -- "$src")
        base=$(basename -- "$src")
        case "$base" in
            ""|"."|".."|"/") die "недопустимый путь: $src" ;;
        esac
        parent_real=$(realpath -e -- "$parent") || die "не удалось разрешить каталог: $parent"
        full="$parent_real/$base"
        is_inside_home "$full" || die "путь вне домашнего каталога puppy: $src"
        if [ "$SKIP_OWNED" -eq 1 ]; then
            if ! offenders=$(find -P "$full" \( ! -uid "$P_UID" -o ! -gid "$P_GID" \) -print -quit 2>/dev/null); then
                die "не удалось проверить владельца: $full"
            fi
            if [ -z "$offenders" ]; then
                printf 'уже puppy: %s\n' "$full"
                continue
            fi
        fi
        chown -R -h -- "$P_UID:$P_GID" "$full" || die "не удалось сменить владельца: $full"
        printf 'OK: владелец %s:%s — %s\n' "$P_UID" "$P_GID" "$full"
    done
    exit 0
fi

# Куда копировать.
if [ -n "$DEST_ARG" ]; then
    DEST=$DEST_ARG
elif [ -n "${AFM_OTHER_DIR:-}" ] && [ -d "${AFM_OTHER_DIR}" ]; then
    other_real=$(realpath -e -- "$AFM_OTHER_DIR") || die "не удалось разрешить вторую панель: $AFM_OTHER_DIR"
    if is_inside_home "$other_real"; then
        DEST=$other_real
    else
        DEST=$HOME_REAL
    fi
else
    DEST=$HOME_REAL
fi

[ -d "$DEST" ] || die "каталог назначения не существует: $DEST"
DEST_REAL=$(realpath -e -- "$DEST") || die "не удалось разрешить каталог назначения: $DEST"
is_inside_home "$DEST_REAL" || die "каталог назначения вне домашнего каталога puppy: $DEST"

TARGETS=()
declare -A seen=()

for src in "${SOURCES[@]}"; do
    base=$(basename -- "$src")
    [ -n "$base" ] || die "не удалось определить имя источника: $src"
    [ -z "${seen[$base]:-}" ] || die "совпадают имена источников: $base"
    seen[$base]=1

    target="$DEST_REAL/$base"
    if [ -e "$target" ] || [ -L "$target" ]; then
        die "уже существует, перезапись запрещена: $target"
    fi

    if [ -d "$src" ] && [ ! -L "$src" ]; then
        src_real=$(realpath -e -- "$src") || die "не удалось разрешить источник: $src"
        case "$DEST_REAL/" in
            "$src_real/"*) die "нельзя копировать каталог внутрь самого себя: $src" ;;
        esac
    fi

    TARGETS+=("$target")
done

for i in "${!SOURCES[@]}"; do
    src=${SOURCES[$i]}
    target=${TARGETS[$i]}

    if ! cp -a -- "$src" "$target"; then
        if [ -e "$target" ] || [ -L "$target" ]; then
            chown -R -h -- "$P_UID:$P_GID" "$target" 2>/dev/null || true
        fi
        die "не удалось скопировать: $src -> $target"
    fi

    chown -R -h -- "$P_UID:$P_GID" "$target" || die "не удалось сменить владельца: $target"
    printf 'OK: %s -> %s (владелец %s:%s)\n' "$src" "$target" "$P_UID" "$P_GID"
done
