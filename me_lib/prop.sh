#!/usr/bin/env bash
#true_method
#true_afm
# prop — карточка свойств объекта под курсором AFM (файл, каталог, ссылка)
#
# Использование:
#   me prop [флаги] [путь ...]
#
# Без явных путей берётся объект под курсором AFM (AFM_SELECTED),
# а при наличии выделения — все выделенные объекты (AFM_MARKED_JSON).
# Вне AFM путь выбирается через fzf.
#
# Флаги:
#   -h, --help   справка
#       --hash   посчитать SHA-256 и MD5 (файлы до 64 МБ)
#       --big    разрешить хеши для файлов крупнее 64 МБ
#       --no-color  отключить цвет
#       --no-pager  не подавать вывод в less
#
# Весь вывод по умолчанию подаётся в less -R (встроенный терминал AFM
# не перематывается). PROP_NO_PAGER=1 -- принудительно без пейджера.
#
# Секции: Основное, Доступ, Времена, Файл и носитель, а также
# секции по типу (текст/скрипт, ELF, изображение, аудио, видео, PDF, архив, шрифт, каталог).
# uni_tables.sh/color.sh из me_lib не рассчитаны на set -u, поэтому только pipefail.
set -o pipefail

# Сообщения внешних утилит (readelf, pdfinfo, 7z) — английские для стабильного
# парсинга, при этом LC_CTYPE остаётся UTF-8: это нужно uni_tables для ширины
# колонок с кириллицей. Числа тоже в C-формате, чтобы размеры были "1.0K".
export LC_MESSAGES=C
export LC_NUMERIC=C

LIB_DIR="${ME_LIB_DIR:-$HOME/.local/bin/me/me_lib}"

# shellcheck source=/dev/null
[ -f "$LIB_DIR/color.sh" ] && . "$LIB_DIR/color.sh"
# shellcheck source=/dev/null
[ -f "$LIB_DIR/uni_tables.sh" ] && . "$LIB_DIR/uni_tables.sh"

if ! declare -f uni_tables >/dev/null 2>&1; then
    uni_tables() {
        [ "${1:-}" = "---" ] && return 0
        printf '  %s: %s\n' "$1" "${2:-}"
    }
fi

have() { command -v "$1" >/dev/null 2>&1; }

type_ru_of() {
    case "$1" in
        "regular file") echo "обычный файл" ;;
        directory) echo "каталог" ;;
        "symbolic link") echo "символическая ссылка" ;;
        "character special file") echo "символьное устройство" ;;
        "block special file") echo "блочное устройство" ;;
        fifo) echo "канал (FIFO)" ;;
        socket) echo "сокет" ;;
        "") echo "?" ;;
        *) echo "$1" ;;
    esac
}

# --- Постраничный вывод через less ---
# Встроенный терминал AFM не перематывается, поэтому весь вывод прогоняем
# через less -R (он сохраняет ANSI-цвета). PROP_PAGED защищает от рекурсии,
# --no-pager / PROP_NO_PAGER отключают пейджер.
pager_on=1
for _a in "$@"; do
    case "$_a" in
        --no-pager|-h|--help) pager_on=0 ;;
    esac
done
if [ "$pager_on" = 1 ] && [ -t 1 ] && [ -z "${PROP_NO_PAGER:-}" ] \
   && [ "${PROP_PAGED:-0}" != 1 ] && have less; then
    self="$0"
    have realpath && self=$(realpath -e -- "$0" 2>/dev/null || printf '%s' "$0")
    export PROP_PAGED=1
    bash "$self" "$@" | less -R
    exit $?
fi

hash_flag=0
big_flag=0
want_color=1
[ -n "${NO_COLOR:-}" ] && want_color=0
# Через less -R цвета допустимы и когда stdout — канал.
if [ "${PROP_PAGED:-0}" != 1 ] && [ ! -t 1 ]; then
    want_color=0
fi

usage() {
    cat <<'HELP'
prop — свойства объекта AFM (файл, каталог, ссылка).

Использование:
  me prop [флаги] [путь ...]

Без пути берётся объект под курсором AFM (AFM_SELECTED),
а при наличии выделения — все выделенные (AFM_MARKED_JSON).
Вне AFM путь выбирается через fzf.

Флаги:
  -h, --help     эта справка
      --hash     посчитать SHA-256 и MD5 (файлы до 64 МБ)
      --big      разрешить хеши для файлов крупнее 64 МБ
      --no-color отключить цвет
      --no-pager не подавать вывод в less
HELP
}

args=()
while [ $# -gt 0 ]; do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --hash) hash_flag=1 ;;
        --big) big_flag=1 ;;
        --no-color) want_color=0 ;;
        --no-pager) : ;;
        --) shift; while [ $# -gt 0 ]; do args+=("$1"); shift; done; break ;;
        -*) echo "prop: неизвестный флаг: $1" >&2; usage >&2; exit 2 ;;
        *) args+=("$1") ;;
    esac
    shift
done

if [ "$want_color" -eq 0 ]; then
    for _c in red green yellow blue magenta cyan gray bred bgreen byellow bblue bmagenta bcyan bgray; do
        eval "${_c}() { printf '%s' \"\$*\"; }"
        eval "${_c}_nl() { printf '%s\n' \"\$*\"; }"
    done
fi

human() {
    local b="${1:-0}"
    [ -n "$b" ] || b=0
    if have numfmt; then
        numfmt --to=iec --suffix=B -- "$b" 2>/dev/null || printf '%s B' "$b"
    else
        printf '%s B' "$b"
    fi
}

human_bits() {
    local b="${1:-}"
    [ -n "$b" ] || return 0
    if have numfmt; then
        numfmt --to=si -- "$b" 2>/dev/null | sed 's/$/ бит\/с/'
    else
        printf '%s бит/с' "$b"
    fi
}

fmt_time() {
    local t="${1:-}"
    if [ -z "$t" ] || [ "$t" = "-" ]; then
        printf '%s' "${t:--}"
        return 0
    fi
    printf '%s' "$t" | sed -E 's/\.[0-9]+ //'
}

# Русские подписи для типовых тегов; незнакомые ключи остаются как есть.
tag_label() {
    case "$1" in
        title|TIT2) echo "Название" ;;
        artist|TPE1) echo "Исполнитель" ;;
        album|TALB) echo "Альбом" ;;
        album_artist) echo "Исполнитель альбома" ;;
        genre) echo "Жанр" ;;
        date|year|TDRC) echo "Год" ;;
        track) echo "Трек" ;;
        disc|discnumber) echo "Диск" ;;
        comment|COMM) echo "Комментарий" ;;
        composer) echo "Композитор" ;;
        publisher|label) echo "Издатель" ;;
        language) echo "Язык" ;;
        copyright) echo "Копирайт" ;;
        encoder) echo "Кодировщик" ;;
        bpm) echo "BPM" ;;
        *) echo "$1" ;;
    esac
}

# Разбор служебного тега AI-GENERATED-CONTENT: имя сервиса и дата.
# Возвращает "musicful.ai (2026-07-17)" из source_url и timestamp.
ai_provider() {
    local v="${1:-}" src ts host when
    src=$(sed -n 's/.*"source_url"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' <<<"$v")
    ts=$(sed -n 's/.*"timestamp"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' <<<"$v")
    host=$(printf '%s' "$src" | sed -E 's#^[A-Za-z][A-Za-z0-9+.-]*://##; s#/.*$##; s#^(www|files|cdn|audio)\.##')
    when="${ts%%T*}"
    [ -n "$when" ] && when=" ($when)"
    printf '%s%s' "${host:-ИИ-сервис}" "$when"
}

_UNI_TABLE_RECORDS=""

t_row() { uni_tables "$@"; }
t_end() { uni_tables "---"; }

sec() {
    t_end
    echo
    bcyan_nl "▸ $1"
}

# --- Выбор объектов ---
targets=()
if [ ${#args[@]} -gt 0 ]; then
    targets=("${args[@]}")
elif [ -n "${AFM_MARKED_JSON:-}" ] && [ "$AFM_MARKED_JSON" != "[]" ] && have jq; then
    mapfile -t targets < <(jq -r '.[]' <<<"$AFM_MARKED_JSON" 2>/dev/null)
fi

if [ ${#targets[@]} -eq 0 ] && [ -n "${AFM_SELECTED:-}" ]; then
    targets=("$AFM_SELECTED")
fi

if [ ${#targets[@]} -eq 0 ]; then
    if [ -n "${AFM_CURRENT_DIR:-}" ]; then
        echo 'prop: в AFM нет объекта под курсором' >&2
        exit 2
    fi
    if have fzf; then
        choice=$(find . -maxdepth 1 -mindepth 1 -printf '%f\n' 2>/dev/null | sort | fzf --reverse --height=15 --prompt='prop > ') || exit 0
        [ -n "$choice" ] || exit 0
        targets=("./$choice")
    else
        echo 'prop: укажите путь к объекту' >&2
        usage >&2
        exit 2
    fi
fi

# ---------------------------------------------------------------------------
# Секции по типу
# ---------------------------------------------------------------------------
section_text() {
    local path="$1" size="$2"
    sec "Текст / скрипт"
    [ -n "$enc" ] && t_row "Кодировка" "$enc"

    local bom="нет" b3
    b3=$(head -c3 -- "$path" 2>/dev/null | od -An -tx1 | tr -d ' \n')
    [ "$b3" = "efbbbf" ] && bom="UTF-8 BOM"
    t_row "BOM" "$bom"

    local eol="LF"
    if head -c 65536 -- "$path" 2>/dev/null | LC_ALL=C grep -q $'\r' 2>/dev/null; then
        eol="CRLF/CR"
    fi
    t_row "Перевод строк" "$eol"

    if [ "${size:-0}" -le 52428800 ]; then
        local wc_out
        wc_out=$(wc -l -w -c -- "$path" 2>/dev/null)
        t_row "Строк / слов / байт" "$(awk '{print $1" / "$2" / "$3}' <<<"$wc_out")"
    else
        t_row "Строк / слов" "пропущено (>50 МБ)"
    fi

    local first interp ibase status
    first=$(head -n1 -- "$path" 2>/dev/null)
    if [[ "$first" == '#!'* ]]; then
        interp=$(awk '{print $2}' <<<"$first")
        ibase=$(basename -- "$interp")
        status="не найден в PATH"
        have "$ibase" && status=$(command -v "$ibase")
        t_row "Shebang" "$first"
        t_row "Интерпретатор" "${interp} — ${status}"
    fi
    t_end

    if [ "${size:-0}" -le 10485760 ]; then
        echo
        bcyan_nl "Первые строки:"
        head -n 12 -- "$path" 2>/dev/null | sed 's/^/  /'
    fi
}

section_elf() {
    local path="$1"
    sec "Исполняемый образ (ELF)"
    [ -n "$desc" ] && t_row "file" "$desc"

    if have readelf; then
        local rh etype machine entry interp soname buildid
        rh=$(readelf -h -- "$path" 2>/dev/null)
        etype=$(awk -F: '/Type:/{gsub(/^ +/,"",$2);print $2;exit}' <<<"$rh")
        machine=$(awk -F: '/Machine:/{gsub(/^ +/,"",$2);print $2;exit}' <<<"$rh")
        entry=$(awk -F: '/Entry point address:/{gsub(/^ +/,"",$2);print $2;exit}' <<<"$rh")
        interp=$(awk -F: '/Requesting program interpreter/{gsub(/^ +/,"",$2);print $2;exit}' <<<"$rh")
        [ -n "$etype" ] && t_row "Тип ELF" "$etype"
        [ -n "$machine" ] && t_row "Архитектура" "$machine"
        [ -n "$entry" ] && t_row "Точка входа" "$entry"
        [ -n "$interp" ] && t_row "Интерпретатор" "$interp"

        soname=$(readelf -d -- "$path" 2>/dev/null | awk -F'[][]' '/SONAME/{print $2;exit}')
        [ -n "$soname" ] && t_row "SONAME" "$soname"
        buildid=$(readelf -n -- "$path" 2>/dev/null | awk '/Build ID:/{print $3;exit}')
        [ -n "$buildid" ] && t_row "Build ID" "$buildid"
    fi

    if have ldd; then
        local deps
        deps=$(ldd -- "$path" 2>/dev/null)
        if [ -n "$deps" ] && ! grep -qi 'not a dynamic executable\|not a valid\|not an ELF' <<<"$deps"; then
            t_row "Библиотек" "$(wc -l <<<"$deps")"
        fi
    fi
    t_end
}

section_image() {
    local path="$1"
    sec "Изображение"
    if have identify; then
        local info frames dpi
        info=$(identify -format '%m | %wx%h | %z-bit | %[colorspace] | %[channels]\n' -- "$path" 2>/dev/null | head -n1)
        [ -n "$info" ] && t_row "Параметры" "$info"
        frames=$(identify -- "$path" 2>/dev/null | wc -l)
        [ -n "$frames" ] && [ "$frames" -gt 1 ] 2>/dev/null && t_row "Кадров" "$frames"
        dpi=$(identify -format '%x x %y %U' -- "$path" 2>/dev/null | head -n1)
        [ -n "$dpi" ] && t_row "Разрешение" "$dpi"
    else
        t_row "identify" "недоступно (нет ImageMagick)"
    fi
    t_end
}

section_av() {
    local path="$1" kind="$2"
    sec "$kind"
    if ! have ffprobe; then
        t_row "ffprobe" "недоступно"
        t_end
        return 0
    fi

    local fmt fname fdur fbr
    fmt=$(ffprobe -v error -show_entries format=format_name,duration,bit_rate -of default=noprint_wrappers=1 -- "$path" 2>/dev/null)
    fname=$(awk -F= '/^format_name=/{print $2;exit}' <<<"$fmt")
    fdur=$(awk -F= '/^duration=/{print $2;exit}' <<<"$fmt")
    fbr=$(awk -F= '/^bit_rate=/{print $2;exit}' <<<"$fmt")
    [ -n "$fname" ] && t_row "Формат" "$fname"
    [ -n "$fdur" ] && t_row "Длительность" "$(printf '%.2f сек' "$fdur" 2>/dev/null || echo "$fdur")"
    [ -n "$fbr" ] && t_row "Битрейт" "$(human_bits "$fbr")"

    local v vcodec vw vh vfps
    v=$(ffprobe -v error -select_streams v:0 -show_entries stream=codec_name,width,height,r_frame_rate -of default=noprint_wrappers=1 -- "$path" 2>/dev/null)
    if [ -n "$v" ]; then
        vcodec=$(awk -F= '/^codec_name=/{print $2;exit}' <<<"$v")
        vw=$(awk -F= '/^width=/{print $2;exit}' <<<"$v")
        vh=$(awk -F= '/^height=/{print $2;exit}' <<<"$v")
        vfps=$(awk -F= '/^r_frame_rate=/{print $2;exit}' <<<"$v")
        [ -n "$vcodec" ] && t_row "Видео кодек" "$vcodec"
        [ -n "$vw$vh" ] && t_row "Разрешение" "${vw}x${vh}"
        [ -n "$vfps" ] && t_row "Кадров/сек" "$vfps"
    fi

    local a acodec sr ch cl
    a=$(ffprobe -v error -select_streams a:0 -show_entries stream=codec_name,sample_rate,channels,channel_layout -of default=noprint_wrappers=1 -- "$path" 2>/dev/null)
    if [ -n "$a" ]; then
        acodec=$(awk -F= '/^codec_name=/{print $2;exit}' <<<"$a")
        sr=$(awk -F= '/^sample_rate=/{print $2;exit}' <<<"$a")
        ch=$(awk -F= '/^channels=/{print $2;exit}' <<<"$a")
        cl=$(awk -F= '/^channel_layout=/{print $2;exit}' <<<"$a")
        [ -n "$acodec" ] && t_row "Аудио кодек" "$acodec"
        [ -n "$sr" ] && t_row "Частота" "${sr} Гц"
        [ -n "$ch" ] && t_row "Каналы" "${ch}${cl:+ ($cl)}"
    fi

    t_end

    # --- Метаданные (все теги: формат + потоки) ---
    local all_tags
    all_tags=$(ffprobe -v error -show_entries format_tags -of default=noprint_wrappers=1 -- "$path" 2>/dev/null)
    all_tags+=$'\n'
    all_tags+=$(ffprobe -v error -show_entries stream_tags -of default=noprint_wrappers=1 -- "$path" 2>/dev/null)

    local -A TAGMAP=()
    local k val
    while IFS='=' read -r k val; do
        case "$k" in
            TAG:*) [ -n "${TAGMAP[${k#TAG:}]+x}" ] || TAGMAP["${k#TAG:}"]="$val" ;;
        esac
    done <<<"$all_tags"

    if [ "${#TAGMAP[@]}" -eq 0 ]; then
        echo
        bcyan_nl "Теги: отсутствуют"
        return 0
    fi

    # Признак ИИ-генерации: служебный AI-GENERATED-CONTENT либо "made with suno".
    # Сырой JSON этого тега не показываем.
    local ai_val=''
    if [ -n "${TAGMAP[AI-GENERATED-CONTENT]+x}" ]; then
        ai_val="да — $(ai_provider "${TAGMAP[AI-GENERATED-CONTENT]}")"
    elif [ -n "${TAGMAP[comment]+x}" ] && grep -qi 'suno' <<<"${TAGMAP[comment]}"; then
        ai_val="да — suno"
    fi

    # Порядок: типовые теги сначала, затем остальные (сортированы).
    local -a L=() V=()
    [ -n "$ai_val" ] && { L+=("ИИ-генерация"); V+=("$ai_val"); }
    local printed=" " key
    for key in title artist album album_artist genre date year track disc comment composer publisher language copyright encoder bpm; do
        if [ -n "${TAGMAP[$key]+x}" ]; then
            L+=("$(tag_label "$key")"); V+=("${TAGMAP[$key]}")
            printed+="$key "
        fi
    done
    local -a rest
    mapfile -t rest < <(for key in "${!TAGMAP[@]}"; do
        case "$printed" in *" $key "*) ;; *) printf '%s\n' "$key" ;; esac
    done | sort)
    for key in "${rest[@]}"; do
        [ "$key" = "AI-GENERATED-CONTENT" ] && continue
        L+=("$(tag_label "$key")"); V+=("${TAGMAP[$key]}")
    done

    # Ширина терминала (stty через /dev/tty работает и когда stdout в less).
    local tw
    tw=$(stty size 2>/dev/null </dev/tty | awk '{print $2}')
    [ -n "$tw" ] && [ "$tw" -gt 0 ] 2>/dev/null || tw="${COLUMNS:-80}"
    [ "$tw" -ge 40 ] 2>/dev/null || tw=80

    local lw=0 i
    for i in "${!L[@]}"; do [ "${#L[$i]}" -gt "$lw" ] && lw=${#L[$i]}; done
    local vw=$((tw - lw - 5))
    [ "$vw" -lt 20 ] && vw=20

    if [ "$want_color" -eq 1 ]; then
        local c_lab=$'\033[1;36m' c_rst=$'\033[0m'
    else
        local c_lab='' c_rst=''
    fi

    echo
    bcyan_nl "Теги:"
    for i in "${!L[@]}"; do
        local first=1 line pad sp
        pad=$((lw - ${#L[$i]}))
        printf -v sp '%*s' "$pad" ''
        while IFS= read -r line; do
            if [ "$first" = 1 ]; then
                printf '  %s%s%s%s : %s\n' "$c_lab" "${L[$i]}" "$sp" "$c_rst" "$line"
                first=0
            else
                printf '  %*s   %s\n' "$lw" '' "$line"
            fi
        done < <(printf '%s\n' "${V[$i]}" | fold -s -w "$vw")
    done
}

section_pdf() {
    local path="$1"
    sec "PDF"
    if ! have pdfinfo; then
        t_row "pdfinfo" "недоступно (нет poppler-utils)"
        t_end
        return 0
    fi
    local info k v
    info=$(pdfinfo -- "$path" 2>/dev/null)
    while IFS=: read -r k v; do
        v="${v#"${v%%[![:space:]]*}"}"
        case "$k" in
            Title|Author|Subject|Creator|Producer) t_row "$k" "$v" ;;
            "Page size") t_row "Размер страницы" "$v" ;;
            Pages) t_row "Страниц" "$v" ;;
            "PDF version") t_row "Версия PDF" "$v" ;;
            Encrypted) t_row "Шифрование" "$v" ;;
            Optimized) t_row "Оптимизирован" "$v" ;;
        esac
    done <<<"$info"
    t_end
}

section_archive() {
    local path="$1"
    sec "Архив"

    if [[ "$path" == *.sb ]] || [[ "${desc:-}" == *Squashfs* ]]; then
        if have unsquashfs; then
            local s comp inodes fsize bsize
            s=$(unsquashfs -s "$path" 2>/dev/null)
            t_row "Формат" "SquashFS"
            comp=$(awk '/^Compression /{print $2;exit}' <<<"$s")
            bsize=$(awk '/^Block size /{print $3;exit}' <<<"$s")
            inodes=$(awk '/^Number of inodes /{print $4;exit}' <<<"$s")
            fsize=$(awk '/^Filesystem size /{print $3;exit}' <<<"$s")
            [ -n "$comp" ] && t_row "Сжатие" "$comp"
            [ -n "$bsize" ] && t_row "Блок" "$(human "$bsize")"
            [ -n "$inodes" ] && t_row "Инод" "$inodes"
            [ -n "$fsize" ] && t_row "Размер ФС" "$(human "$fsize")"
        else
            t_row "SquashFS" "unsquashfs недоступен"
        fi
        t_end
        return 0
    fi

    if have 7z; then
        local slt atype psize method solid total n enc
        slt=$(7z l -slt -- "$path" 2>/dev/null)
        atype=$(awk -F' = ' '/^Type = /{print $2;exit}' <<<"$slt")
        psize=$(awk -F' = ' '/^Physical Size = /{print $2;exit}' <<<"$slt")
        method=$(awk -F' = ' '/^Method = /{print $2;exit}' <<<"$slt")
        solid=$(awk -F' = ' '/^Solid = /{print $2;exit}' <<<"$slt")
        total=$(awk -F' = ' '/^Size = /{s+=$2} END{print s+0}' <<<"$slt")
        n=$(grep -c '^Path = ' <<<"$slt")
        n=$((n - 1))
        # Для tar-семейства 7z видит лишь внешний контейнер (один поток),
        # поэтому число записей берём из самого tar.
        case "$path" in
            *.tar|*.tgz|*.tar.gz|*.tar.bz2|*.tar.xz|*.tbz2|*.txz)
                if have tar; then
                    local tn
                    tn=$(tar -tf "$path" 2>/dev/null | wc -l)
                    [ "$tn" -gt 0 ] && n=$tn
                fi
                ;;
        esac
        enc=$(grep -c '^Encrypted = +' <<<"$slt")
        [ -n "$atype" ] && t_row "Тип" "$atype"
        [ "$n" -gt 0 ] && t_row "Записей" "$n"
        [ -n "$psize" ] && t_row "Сжатый размер" "$(human "$psize")"
        [ "$total" -gt 0 ] && t_row "Распакованный размер" "$(human "$total")"
        [ -n "$method" ] && t_row "Метод" "$method"
        [ -n "$solid" ] && t_row "Solid" "$solid"
        [ "$enc" -gt 0 ] && t_row "Пароль" "$(red 'есть шифрование')"
    else
        t_row "7z" "недоступен"
    fi
    t_end
}

section_font() {
    local path="$1"
    sec "Шрифт"
    if have fc-query; then
        local f fam style
        f=$(fc-query -- "$path" 2>/dev/null)
        fam=$(awk -F'"' '/family:/{print $2;exit}' <<<"$f")
        style=$(awk -F'"' '/style:/{print $2;exit}' <<<"$f")
        [ -n "$fam" ] && t_row "Семейство" "$fam"
        [ -n "$style" ] && t_row "Стиль" "$style"
    fi
    [ -n "$desc" ] && t_row "file" "$desc"
    t_end
}

section_dir() {
    local path="$1"
    sec "Каталог"
    local n
    n=$(find -- "$path" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l)
    t_row "Элементов" "$n"
    if have du; then
        t_row "Рекурсивно" "$(du -sh -- "$path" 2>/dev/null | awk '{print $1}')"
    fi
    t_end
}

section_hash() {
    local path="$1" size="$2"
    [ "$hash_flag" = 1 ] || return 0
    if [ "${size:-0}" -gt 67108864 ] && [ "$big_flag" != 1 ]; then
        sec "Хеши"
        t_row "Пропущено" ">64 МБ (используйте --big)"
        t_end
        return 0
    fi
    sec "Хеши"
    local h
    if have sha256sum; then
        h=$(sha256sum -- "$path" 2>/dev/null | awk '{print $1}')
        [ -n "$h" ] && t_row "SHA-256" "$h"
    fi
    if have md5sum; then
        h=$(md5sum -- "$path" 2>/dev/null | awk '{print $1}')
        [ -n "$h" ] && t_row "MD5" "$h"
    fi
    t_end
}

dispatch_type() {
    local path="$1" size="$2"
    case "$mime" in
        image/*) section_image "$path"; return ;;
        audio/*) section_av "$path" "Аудио"; return ;;
        video/*) section_av "$path" "Видео"; return ;;
        application/pdf) section_pdf "$path"; return ;;
        font/*|application/font-sfnt|application/font-woff|application/vnd.ms-fontobject|application/x-font-ttf|application/x-font-otf|application/x-font-type1)
            section_font "$path"; return ;;
    esac

    # Архивы: по MIME или по расширению при неоднозначном MIME.
    case "$mime" in
        application/zip|application/x-tar|application/gzip|application/x-gzip|application/x-bzip2|application/x-xz|application/x-7z-compressed|application/x-rar|application/vnd.rar|application/x-compress|application/x-lzma|application/zstd)
            section_archive "$path"; return ;;
    esac
    case "$path" in
        *.zip|*.tar|*.tgz|*.tar.gz|*.tar.bz2|*.tar.xz|*.tbz2|*.txz|*.7z|*.gz|*.bz2|*.xz|*.rar|*.sb)
            section_archive "$path"; return ;;
    esac

    # ELF: по MIME или по описанию file.
    case "$mime" in
        application/x-executable|application/x-pie-executable|application/x-sharedlib|application/x-object|application/x-elf|application/x-dosexec|application/x-mach-binary)
            section_elf "$path"; return ;;
    esac
    case "${desc:-}" in
        *ELF*) section_elf "$path"; return ;;
    esac

    # Текст: по MIME, по описанию, по shebang.
    case "$mime" in
        text/*|application/json|application/xml|application/x-shellscript|application/x-perl|application/x-python|application/javascript|application/x-php|application/x-ruby|application/x-wine-extension-ini)
            section_text "$path" "$size"; return ;;
    esac
    case "${desc:-}" in
        *text*|*script*|*ASCII*|*Unicode*|*UTF-8*) section_text "$path" "$size"; return ;;
    esac
}

# ---------------------------------------------------------------------------
# Карточка одного объекта
# ---------------------------------------------------------------------------
print_object() {
    local path="$1"
    local name
    name=$(basename -- "$path")
    [ -n "$name" ] || name="$path"

    local st
    st=$(stat -c $'%F\n%s\n%A\n%a\n%U\n%u\n%G\n%g\n%x\n%y\n%z\n%w\n%i\n%h\n%d\n%b\n%B' -- "$path" 2>/dev/null)
    if [ -z "$st" ]; then
        echo "prop: не удалось получить атрибуты: $path" >&2
        return 1
    fi

    local -a F
    mapfile -t F <<<"$st"
    local ftype="${F[0]}" size="${F[1]}" perms="${F[2]}" oct="${F[3]}"
    local owner="${F[4]}" uid="${F[5]}" group="${F[6]}" gid="${F[7]}"
    local atime="${F[8]}" mtime="${F[9]}" ctime="${F[10]}" birth="${F[11]}"
    local inode="${F[12]}" links="${F[13]}" dev="${F[14]}" blocks="${F[15]}" blksize="${F[16]}"

    is_dir=0; is_link=0; is_reg=0
    case "$ftype" in
        directory) is_dir=1 ;;
        "symbolic link") is_link=1 ;;
        "regular file") is_reg=1 ;;
    esac

    local type_ru
    case "$ftype" in
        "regular file") type_ru="файл" ;;
        directory) type_ru="каталог" ;;
        "symbolic link") type_ru="символическая ссылка" ;;
        "character special file") type_ru="символьное устройство" ;;
        "block special file") type_ru="блочное устройство" ;;
        fifo) type_ru="канал (FIFO)" ;;
        socket) type_ru="сокет" ;;
        *) type_ru="$ftype" ;;
    esac

    mime=""; desc=""; enc=""
    if have file; then
        mime=$(file -b --mime-type -- "$path" 2>/dev/null)
        desc=$(file -b -- "$path" 2>/dev/null)
        enc=$(file -b --mime-encoding -- "$path" 2>/dev/null)
    fi

    echo
    bblue_nl "◆ ${name}"

    # --- Основное ---
    sec "Основное"
    t_row "Имя" "$name"
    t_row "Путь" "$path"
    t_row "Тип" "$type_ru"
    [ -n "$mime" ] && t_row "MIME" "$mime"
    [ -n "$desc" ] && t_row "file" "$desc"
    t_row "Размер" "$(human "$size") ($size байт)"
    if [ "$is_dir" = 1 ]; then
        if have du; then
            t_row "На диске (du)" "$(du -sh -- "$path" 2>/dev/null | awk '{print $1}')"
        fi
    else
        if have du; then
            t_row "На диске" "$(du -h -- "$path" 2>/dev/null | awk '{print $1}')"
        fi
    fi
    t_end

    # --- Доступ ---
    sec "Доступ"
    t_row "Права" "$perms ($oct)"
    t_row "Владелец" "$owner ($uid)"
    t_row "Группа" "$group ($gid)"
    if have lsattr; then
        local la
        la=$(lsattr -d -- "$path" 2>/dev/null | awk '{print $1}')
        [ -n "$la" ] && t_row "Флаги (lsattr)" "$la"
    fi
    if have getfattr; then
        local xa
        xa=$(getfattr -d -m - -- "$path" 2>/dev/null | grep -v '^#' | tr '\n' ' ')
        [ -n "${xa// /}" ] && t_row "xattr" "$xa"
    fi
    t_end

    # --- Времена ---
    sec "Времена"
    t_row "Изменён (mtime)" "$(fmt_time "$mtime")"
    t_row "Доступ (atime)" "$(fmt_time "$atime")"
    t_row "Метаданные (ctime)" "$(fmt_time "$ctime")"
    [ "$birth" != "-" ] && [ -n "$birth" ] && t_row "Создан (birth)" "$(fmt_time "$birth")"
    t_end

    # --- Файл и носитель ---
    sec "Файл и носитель"
    t_row "inode" "$inode"
    t_row "Жёстких ссылок" "$links"
    t_row "Устройство (dev)" "$dev"
    if have findmnt; then
        local mnt src fst
        mnt=$(findmnt -no TARGET --target "$path" 2>/dev/null)
        src=$(findmnt -no SOURCE --target "$path" 2>/dev/null)
        fst=$(findmnt -no FSTYPE --target "$path" 2>/dev/null)
        [ -n "$src" ] && t_row "Носитель" "$src${fst:+ ($fst)}"
    fi
    if have df; then
        local dfout
        dfout=$(df -h --output=size,used,avail,pcent -- "$path" 2>/dev/null | tail -n1)
        if [ -n "$dfout" ]; then
            t_row "Использование ФС" "$(awk '{printf "%s / %s (%s)", $2, $1, $4}' <<<"$dfout")"
            t_row "Свободно" "$(awk '{print $3}' <<<"$dfout")"
        fi
    fi
    [ -n "${mnt:-}" ] && t_row "Точка монтирования" "$mnt"
    t_end

    # --- Ссылка ---
    if [ "$is_link" = 1 ]; then
        sec "Ссылка"
        local tgt rtype
        tgt=$(readlink -- "$path" 2>/dev/null)
        t_row "Цель" "$tgt"
        if [ -e "$path" ]; then
            rtype=$(stat -Lc '%F' -- "$path" 2>/dev/null)
            t_row "Статус" "указывает на $(type_ru_of "$rtype")"
        else
            t_row "Статус" "$(red 'битая ссылка')"
        fi
        t_end
        section_hash "$path" "$size"
        return 0
    fi

    # --- По типу ---
    if [ "$is_dir" = 1 ]; then
        section_dir "$path"
    else
        dispatch_type "$path" "$size"
    fi

    section_hash "$path" "$size"
}

if [ ${#targets[@]} -gt 1 ]; then
    sec "Сводка"
    t_row "Объект" "Тип" "Размер" "Изменён"
    for p in "${targets[@]}"; do
        local_ft=$(stat -c '%F' -- "$p" 2>/dev/null)
        local_sz=$(stat -c '%s' -- "$p" 2>/dev/null)
        local_mt=$(stat -c '%y' -- "$p" 2>/dev/null)
        t_row "$(basename -- "$p")" "$(type_ru_of "$local_ft")" "$(human "${local_sz:-0}")" "$(fmt_time "$local_mt")"
    done
    t_end

    for p in "${targets[@]}"; do
        print_object "$p"
    done
else
    print_object "${targets[0]}"
fi
