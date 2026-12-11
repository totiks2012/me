#!/usr/bin/env bash
#true_method
#true_afm
# cpgv — копирование файлов и каталогов с прогрессом через gv.
# Каталоги и ссылки копируются рекурсивно самим gv (виден общий прогресс),
# обычные файлы идут потоком через gv, после чего
# cp -a --attributes-only восстанавливает атрибуты.
# Разреженные файлы и спецфайлы по-прежнему копируются обычным cp -a.
#
# Использование:
#   me cpgv SRC [SRC...] DEST
#
# Переменные окружения:
#   GV_BIN    путь к gv (по умолчанию gv рядом со скриптом, затем из PATH, затем ~/.local/bin)
#   GV_RATE   лимит скорости gv (например, 8M)
#   GV_QUIET  =1 — без прогресса (gv -q)
set -uo pipefail

die() { printf 'me cpgv: %s\n' "$*" >&2; exit 1; }

usage() {
    cat >&2 <<'EOF'
Использование: me cpgv SRC [SRC...] DEST

  SRC   файлы и/или каталоги
  DEST  существующий каталог или путь назначения (для одного SRC)

Копирование:
  • каталоги и ссылки — рекурсивно через gv (общий прогресс дерева);
  • обычные файлы — поток через gv, запись через cp /dev/stdin,
    затем cp -a --attributes-only для прав/времени/владельца;
  • разреженные файлы и спецфайлы — cp -a без прогресса.

Переменные:
  GV_BIN    путь к gv (по умолчанию gv рядом со скриптом, затем из PATH, затем ~/.local/bin)
  GV_RATE   лимит скорости gv (например, 8M)
  GV_QUIET  =1 — без прогресса (gv -q)
EOF
    exit 1
}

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

DEST=${!#}
SOURCES=("${@:1:$#-1}")
[ -n "$DEST" ] || die "пустой DEST"

if [ ! -d "$DEST" ] && [ "${#SOURCES[@]}" -gt 1 ]; then
    die "при нескольких источниках DEST должен быть существующим каталогом"
fi

for src in "${SOURCES[@]}"; do
    if [ ! -e "$src" ] && [ ! -L "$src" ]; then
        die "источник не найден: $src"
    fi
done

# Нельзя копировать каталог внутрь самого себя.
DEST_REAL=$(realpath -m -- "$DEST") || die "не удалось разрешить DEST: $DEST"
for src in "${SOURCES[@]}"; do
    if [ -d "$src" ] && [ ! -L "$src" ]; then
        src_real=$(realpath -e -- "$src") || die "не удалось разрешить путь: $src"
        case "$DEST_REAL/" in
            "$src_real/"*) die "нельзя копировать каталог внутрь самого себя: $src" ;;
        esac
    fi
done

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
if [ -n "$GV" ] && [ ! -x "$GV" ]; then
    printf 'me cpgv: gv не исполняемый (%s) — копирую обычным cp -a (без прогресса)\n' "$GV" >&2
    GV=""
elif [ -z "$GV" ]; then
    printf 'me cpgv: gv не найден — копирую обычным cp -a (без прогресса)\n' >&2
fi

GV_ARGS=()
if [ -n "$GV" ]; then
    if [ "${GV_QUIET:-0}" = "1" ]; then
        GV_ARGS=(-q)
    else
        GV_ARGS=(-p -e -b)
    fi
    [ -n "${GV_RATE:-}" ] && GV_ARGS+=(-L "$GV_RATE")
fi

copy_regular_file() {
    local src=$1 target=$2 tdir size blocks logical

    if [ -d "$target" ]; then
        die "нельзя перезаписать каталог файлом: $target"
    fi
    if [ "$src" -ef "$target" ]; then
        die "источник и назначение — один и тот же файл: $src"
    fi

    tdir=$(dirname -- "$target")
    [ -d "$tdir" ] || die "каталог назначения не существует: $tdir"

    if [ -z "$GV" ]; then
        cp -a -- "$src" "$target" || die "cp не удалось: $src -> $target"
        return 0
    fi

    size=$(stat -c %s -- "$src") || die "не удалось узнать размер: $src"
    blocks=$(stat -c %b -- "$src" 2>/dev/null) || blocks=0
    logical=$((blocks * 512))
    if [ "$logical" -lt "$size" ]; then
        # Разреженный файл: поток через gv развернул бы дыры в нули.
        cp -a -- "$src" "$target" || die "cp не удалось: $src -> $target"
        return 0
    fi

    if ! "$GV" -s "$size" "${GV_ARGS[@]}" < "$src" | cp -- /dev/stdin "$target"; then
        die "копирование не удалось: $src -> $target"
    fi
    cp -a --attributes-only -- "$src" "$target" || die "не удалось сохранить атрибуты: $target"
}

# dir_has_sparse возвращает 0, если в каталоге есть разреженные файлы.
dir_has_sparse() {
    find "$1" -type f -printf '%b %s\n' 2>/dev/null \
        | awk '$1 * 512 < $2 { found = 1 } END { exit(found ? 0 : 1) }'
}

# copy_tree копирует каталог/ссылку целиком через gv (рекурсивно),
# чтобы был виден общий прогресс. Для разреженных файлов остаётся cp -a.
copy_tree() {
    local src=$1 target=$2
    if [ -z "$GV" ]; then
        cp -a -- "$src" "$target" || die "cp -a не удалось: $src -> $target"
        return 0
    fi
    if [ -d "$src" ] && [ ! -L "$src" ] && dir_has_sparse "$src"; then
        printf 'me cpgv: в %s есть разреженные файлы — копирую cp -a (без прогресса)\n' "$src" >&2
        cp -a -- "$src" "$target" || die "cp -a не удалось: $src -> $target"
        return 0
    fi
    if ! "$GV" "${GV_ARGS[@]}" -- "$src" "$target"; then
        die "gv не удалось скопировать: $src -> $target"
    fi
}

if [ -d "$DEST" ]; then
    DEST_DIR=$(realpath -e -- "$DEST") || die "не удалось разрешить DEST: $DEST"
    for src in "${SOURCES[@]}"; do
        if [ -L "$src" ] || [ -d "$src" ]; then
            copy_tree "$src" "$DEST_DIR"
        elif [ -f "$src" ]; then
            copy_regular_file "$src" "$DEST_DIR/$(basename -- "$src")"
        else
            cp -a -- "$src" "$DEST_DIR/" || die "cp -a не удалось: $src"
        fi
    done
else
    src=${SOURCES[0]}
    if [ -L "$src" ] || [ -d "$src" ]; then
        copy_tree "$src" "$DEST"
    elif [ -f "$src" ]; then
        copy_regular_file "$src" "$DEST"
    else
        cp -a -- "$src" "$DEST" || die "cp -a не удалось: $src"
    fi
fi

printf 'OK: cpgv: %s -> %s\n' "${#SOURCES[@]} объект(ов)" "$DEST"
