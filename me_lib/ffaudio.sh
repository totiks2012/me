#!/usr/bin/env bash
#true_method
#true_afm
# ffaudio — извлечение или перекодирование аудиодорожки.
# EAP: объект приходит первым аргументом или через AFM_SELECTED.

set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=fflib.sh
source "$SCRIPT_DIR/fflib.sh"
FFLIB_NAME=ffaudio

usage() {
    cat <<'HELP'
Использование:
  me ffaudio FILE [опции]

Опции:
  --format FORMAT   mp3|m4a|aac|flac|wav|opus|ogg
  --bitrate RATE    битрейт для mp3/m4a/aac/opus/ogg (по умолчанию 192k)
  --out PATH        выходной файл
  -y, --yes         не спрашивать подтверждение
  --force           разрешить перезапись
  -h, --help        эта справка

Из видео извлекается первая аудиодорожка; аудиофайл перекодируется в выбранный
формат. Из AFM: Alt+2 → eap или Alt+2 → ffaudio.
HELP
}

valid_format() {
    case "${1,,}" in
        mp3|m4a|aac|flac|wav|opus|ogg) return 0 ;;
    esac
    return 1
}

FILE=""
FORMAT=""
BITRATE=""
OUT=""
ASSUME_YES=0
FORCE=0
FORMAT_SET=0

while (( $# > 0 )); do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --format) [ $# -ge 2 ] || fflib_die "--format требует значение"; FORMAT=${2,,}; FORMAT_SET=1; shift 2 ;;
        --format=*) FORMAT=${1#*=}; FORMAT=${FORMAT,,}; FORMAT_SET=1; shift ;;
        --bitrate) [ $# -ge 2 ] || fflib_die "--bitrate требует значение"; BITRATE=$2; shift 2 ;;
        --bitrate=*) BITRATE=${1#*=}; shift ;;
        --out|--output) [ $# -ge 2 ] || fflib_die "$1 требует значение"; OUT=$2; shift 2 ;;
        --out=*|--output=*) OUT=${1#*=}; shift ;;
        -y|--yes) ASSUME_YES=1; shift ;;
        --force) FORCE=1; shift ;;
        --) shift; [ $# -gt 0 ] || break; [ -n "$FILE" ] && fflib_die "лишний аргумент: $1"; FILE=$1; shift ;;
        -*) fflib_die "неизвестная опция: $1" ;;
        *) [ -z "$FILE" ] || fflib_die "лишний аргумент: $1"; FILE=$1; shift ;;
    esac
done

[ -n "$FILE" ] || FILE=${AFM_SELECTED:-}
[ -n "$FILE" ] || usage
[ -e "$FILE" ] || fflib_die "файл не найден: $FILE"
[ -f "$FILE" ] || fflib_die "не обычный файл: $FILE"
fflib_require_tools

fflib_has_stream a "$FILE" || fflib_die "в файле нет аудиопотока: $FILE"

if [ -z "$FORMAT" ]; then
    if (( ASSUME_YES )); then
        FORMAT=mp3
    else
        echo "Формат аудио:"
        echo "  1) mp3   (libmp3lame)"
        echo "  2) m4a   (aac)"
        echo "  3) flac  (без потерь)"
        echo "  4) wav   (без потерь)"
        echo "  5) opus  (libopus)"
        echo "  6) ogg   (libvorbis)"
        read -r -p "Выбор [1]: " ans || exit 0
        case "${ans:-1}" in
            1) FORMAT=mp3 ;;
            2) FORMAT=m4a ;;
            3) FORMAT=flac ;;
            4) FORMAT=wav ;;
            5) FORMAT=opus ;;
            6) FORMAT=ogg ;;
            *) fflib_die "неверный выбор: $ans" ;;
        esac
    fi
fi
FORMAT=${FORMAT,,}
valid_format "$FORMAT" || fflib_die "неизвестный формат: $FORMAT"

case "$FORMAT" in
    mp3)  codec=libmp3lame; lossy=1 ;;
    m4a|aac) codec=aac; lossy=1 ;;
    flac) codec=flac; lossy=0 ;;
    wav)  codec=pcm_s16le; lossy=0 ;;
    opus) codec=libopus; lossy=1 ;;
    ogg)  codec=libvorbis; lossy=1 ;;
esac

if (( lossy )); then
    if [ -z "$BITRATE" ]; then
        if (( ASSUME_YES )); then
            BITRATE=192k
        else
            read -r -p "Битрейт [192k]: " BITRATE || exit 0
            [ -z "$BITRATE" ] && BITRATE=192k
        fi
    fi
    [[ $BITRATE =~ ^[0-9]+[kK]$ ]] || fflib_die "битрейт должен быть вроде 192k"
    BITRATE=${BITRATE,,}
else
    BITRATE=""
fi

base=${FILE%.*}
ext=${FILE##*.}
[ "$ext" != "$FILE" ] || ext=$FORMAT
default_out="${base}_audio.${FORMAT}"
if [ -z "$OUT" ]; then
    if (( ASSUME_YES )); then
        OUT=$default_out
    else
        read -r -p "Выходной файл [$default_out]: " OUT || exit 0
        [ -z "$OUT" ] && OUT=$default_out
    fi
fi
fflib_check_output "$OUT" "$FORCE" "$ASSUME_YES"
[ "$OUT" != "$FILE" ] || fflib_die "выходной файл совпадает с исходным"

out_ext=${OUT##*.}
fflib_is_audio_ext "$out_ext" || fflib_die "выходной контейнер не аудио: .$out_ext"

args=(ffmpeg -hide_banner -nostdin -i "$FILE" -vn -map 0:a:0 -c:a "$codec")
[ -n "$BITRATE" ] && args+=(-b:a "$BITRATE")
args+=("$OUT")

printf '\nФайл: %s\nФормат: %s' "$FILE" "$FORMAT"
[ -n "$BITRATE" ] && printf ' (%s)' "$BITRATE"
printf '\nВыход: %s\n' "$OUT"
fflib_print_command "${args[@]}"
fflib_confirm_run "$ASSUME_YES"

"${args[@]}"
rc=$?
fflib_finish "$rc" "$OUT"
