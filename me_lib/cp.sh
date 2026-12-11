#!/usr/bin/env bash
#true_method
#true_afm
# cp — метод me: копирование файлов с прогрессом (rsync)
# Использование: me cp [source1 source2 ...] target_dir
# Из AFM: Alt+2 → cp; выделение из активной панели, цель — вторая панель

set -uo pipefail

VERSION="1.0.0"

BLUE='\033[34m'
YELLOW='\033[33m'
GREEN='\033[32m'
RED='\033[31m'
CYAN='\033[36m'
BOLD='\033[1m'
RESET='\033[0m'

human_size() {
    LC_ALL=C numfmt --to=iec "$1" 2>/dev/null || echo "${1}B"
}

# --- Определение источников и таргета ---
# Из MC: mcp %f %d → последний аргумент таргет, остальные — источники
if [ $# -lt 2 ]; then
    echo "Использование: cp [source1 source2 ...] target_dir"
    echo "       из AFM: Alt+2 → cp"
    exit 1
fi

target="${@: -1}"
sources=("${@:1:$#-1}")

# --- Проверки ---
if [ ${#sources[@]} -eq 0 ]; then
    echo -e "${RED}❌ Не выбраны источники${RESET}"
    exit 1
fi

if [ ! -d "$target" ]; then
    echo -e "${RED}❌ Целевая директория не существует: $target${RESET}"
    exit 1
fi

# Не допускаем копирования каталога внутрь самого себя.
target_real=$(realpath -m -- "$target")
for src in "${sources[@]}"; do
    if [ -d "$src" ]; then
        src_real=$(realpath -m -- "$src")
        case "$target_real/" in
            "$src_real/"*) echo -e "${RED}❌ Нельзя копировать каталог внутрь самого себя: $src${RESET}" >&2; exit 2 ;;
        esac
    fi
done

# --- Подсчёт общего размера ---
echo -e "${CYAN}📊 Подсчёт размера...${RESET}"

total_bytes=0
for src in "${sources[@]}"; do
    if [ ! -e "$src" ] && [ ! -L "$src" ]; then
        echo -e "${YELLOW}⚠️  Пропускаем (не существует): $src${RESET}"
        continue
    fi
    size=0
    if [ -d "$src" ]; then
        size=$(du -sb "$src" 2>/dev/null | awk '{print $1}')
    elif [ -f "$src" ]; then
        size=$(stat -c%s "$src" 2>/dev/null)
    fi
    size=${size:-0}
    total_bytes=$((total_bytes + size))
done

if [ "$total_bytes" -eq 0 ]; then
    echo -e "${YELLOW}⚠️  Копирование пустой структуры (размер 0)${RESET}"
fi

total_str=$(human_size $total_bytes)

# --- Проверка свободного места ---
free_bytes=$(df -B1 --output=avail "$target" 2>/dev/null | tail -n1)
if [ -n "$free_bytes" ]; then
    free_str=$(human_size $free_bytes)
    echo -e "${CYAN}💾 Свободно на целевом носителе:${RESET} $free_str"
    required=$((total_bytes + total_bytes * 20 / 100))
    if (( required > free_bytes )); then
        echo -e "${YELLOW}⚠️  Внимание: может не хватить места!${RESET}"
        echo -e "${YELLOW}   Нужно: $(human_size $required), Доступно: $free_str${RESET}"
        read -r -p "Всё равно продолжить? [y/N] " confirm
        if [ "$confirm" != "y" ] && [ "$confirm" != "Y" ]; then
            echo "Отменено."
            exit 0
        fi
    fi
fi

# --- Запуск rsync ---
tmpdir="/tmp/mcp-$$"
rsync_out="$tmpdir/rsync.out"
mkdir -p "$tmpdir"
trap "rm -rf '$tmpdir'; tput cnorm 2>/dev/null || true" EXIT

rsync_args=()
for src in "${sources[@]}"; do
    { [ -e "$src" ] || [ -L "$src" ]; } && rsync_args+=("$src")
done

if [ ${#rsync_args[@]} -eq 0 ]; then
    echo -e "${RED}❌ Нет доступных источников для копирования${RESET}"
    exit 1
fi

rsync_pid=""
int_handler() {
    tput cnorm 2>/dev/null || true
    echo -e "\n${YELLOW}Отмена... сохраняем частичные данные (--partial)${RESET}"
    [ -n "$rsync_pid" ] && kill -TERM "$rsync_pid" 2>/dev/null || true
    exit 1
}
trap int_handler INT

> "$rsync_out"
rsync_cmd=(rsync -a --partial --append-verify --no-whole-file \
    --human-readable --info=progress2)
if command -v stdbuf >/dev/null 2>&1; then
    rsync_cmd=(stdbuf -oL "${rsync_cmd[@]}")
fi
"${rsync_cmd[@]}" "${rsync_args[@]}" "$target"/ >"$rsync_out" 2>&1 &
rsync_pid=$!

# --- TUI (только прогресс) ---
tput civis 2>/dev/null || true
clear

echo -e "${YELLOW}📦 cp: копирование на целевой носитель${RESET}"
echo -e "${GREEN}─────────────────────────────────────────────────────────────${RESET}"
echo -e "📊 ${CYAN}Total:${RESET} ${total_str}"
echo -e "${GREEN}─────────────────────────────────────────────────────────────${RESET}"

done=0
rsync_line=""

while true; do
    if grep -q "No space left" "$rsync_out" 2>/dev/null; then
        kill -TERM "$rsync_pid" 2>/dev/null || true
        tput cup 6 0
        echo -e "${RED}❌ Нет места на целевом носителе!${RESET}"
        exit 1
    fi

    if ! kill -0 "$rsync_pid" 2>/dev/null; then
        wait "$rsync_pid"
        rsync_exit=$?
        done=1
    fi

    if [ -s "$rsync_out" ]; then
        last_line=$(tr '\r' '\n' < "$rsync_out" | tail -n 1 || true)
        if [ -n "$last_line" ] && [[ "$last_line" =~ ^[[:space:]]*[0-9] ]]; then
            rsync_line="$last_line"
        fi
    fi

    tput cup 4 0
    tput el
    if [ -n "$rsync_line" ]; then
        echo -e "$rsync_line"
    else
        echo -e "Ожидание rsync..."
    fi

    if [ "$done" -eq 1 ]; then
        if [ $rsync_exit -ne 0 ]; then
            tput cup 6 0
            if grep -q "No space left" "$rsync_out" 2>/dev/null; then
                echo -e "${RED}❌ Нет места на целевом носителе!${RESET}"
            else
                echo -e "${RED}❌ rsync завершился с ошибкой, код $rsync_exit${RESET}"
                tail -c 1200 "$rsync_out" | tr '\r' '\n' | tail -n 8
            fi
            exit 1
        fi
        break
    fi

    sleep 0.3
done

# --- Завершение ---
tput cnorm 2>/dev/null || true
tput cup 6 0
echo -e "${GREEN}✅ Все данные скопированы${RESET}"
echo -e "${CYAN}📦 Целевой носитель:${RESET} $target"

summary=$(tr '\r' '\n' < "$rsync_out" 2>/dev/null | grep -v '^\s*$' | tail -n 1 || true)
if [ -n "$summary" ]; then
    echo ""
    echo -e "${CYAN}Итог:${RESET}"
    echo "$summary"
fi

echo -e "${YELLOW}🔄 Запущена синхронизация данных на целевой носитель...${RESET}"
sync
echo -e "${GREEN}✅ Все операции завершены${RESET}"

# Проверка на съёмный носитель (флешка)
target_device=$(df --output=source "$target" 2>/dev/null | tail -n1)
if [ -b "$target_device" ]; then
    parent=$(lsblk -ndo PKNAME "$target_device" 2>/dev/null)
    if [ -n "$parent" ]; then
        removable=$(lsblk -ndo RM "/dev/$parent" 2>/dev/null)
    else
        removable=$(lsblk -ndo RM "$target_device" 2>/dev/null)
    fi
    if [ "$removable" = "1" ]; then
        echo ""
        echo -e "${YELLOW}⚠️  Флешку следует отмонтировать перед извлечением!${RESET}"
        sleep 5
    fi
fi

exit 0
