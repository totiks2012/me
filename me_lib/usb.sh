#!/usr/bin/env bash
#true_method
#true_afm
# usb.sh — внешние USB-накопители (SSD/HDD/флешки): список в fzf, mount/unmount.
# Обнаружение: только диски с TRAN=usb (RM игнорируется: у USB-SSD/HDD он 0).
set -u

MOUNT_ROOT=/mnt/usb
row_re='^NAME="([^"]*)" TRAN="([^"]*)" RM="([^"]*)" TYPE="([^"]*)" SIZE="([^"]*)" FSTYPE="([^"]*)" LABEL="([^"]*)" MOUNTPOINT="(.*)"$'

die() { printf '[me usb] %s\n' "$*" >&2; exit 1; }

for cmd in lsblk findmnt; do
    command -v "$cmd" >/dev/null 2>&1 || die "не установлен: $cmd"
done

usb_disks() {
    local line re='^NAME="([^"]*)" TRAN="usb"$'
    while IFS= read -r line; do
        [[ $line =~ $re ]] && printf '%s\n' "${BASH_REMATCH[1]}"
    done < <(lsblk -Pdn -o NAME,TRAN 2>/dev/null)
}

list_rows() {
    local disk line name type size fs label mnt model disk_row n
    while IFS= read -r disk; do
        [ -n "$disk" ] || continue
        model=$(cat "/sys/block/$disk/device/model" 2>/dev/null) || model=""
        model=${model%"${model##*[![:space:]]}"}
        n=0
        disk_row=""
        while IFS= read -r line; do
            [[ $line =~ $row_re ]] || continue
            name=${BASH_REMATCH[1]}
            type=${BASH_REMATCH[4]}
            size=${BASH_REMATCH[5]}
            fs=${BASH_REMATCH[6]}
            label=${BASH_REMATCH[7]}
            mnt=${BASH_REMATCH[8]}
            case "$type" in
                part)
                    printf '/dev/%s\t%s\t%s\t%s\t%s\t%s\n' "$name" "$size" "${fs:--}" "$label" "$mnt" "$model"
                    n=$((n + 1))
                    ;;
                disk)
                    disk_row=$(printf '/dev/%s\t%s\t%s\t%s\t%s\t%s' "$name" "$size" "${fs:--}" "$label" "$mnt" "$model")
                    ;;
            esac
        done < <(lsblk -Pn -o NAME,TRAN,RM,TYPE,SIZE,FSTYPE,LABEL,MOUNTPOINT "/dev/$disk" 2>/dev/null)
        [ "$n" -eq 0 ] && [ -n "$disk_row" ] && printf '%s\n' "$disk_row"
    done < <(usb_disks)
}

is_usb_dev() {
    local dev=$1 parent
    [ -b "$dev" ] || return 1
    parent=$(lsblk -ndo PKNAME "$dev" 2>/dev/null) || parent=""
    [ -n "$parent" ] || parent=$(basename "$dev")
    usb_disks | grep -qxF "$parent"
}

dev_target() { findmnt --source "$1" -no TARGET 2>/dev/null | head -n1; }

target_name() {
    local dev=$1 comp
    comp=$(lsblk -no LABEL "$dev" 2>/dev/null | head -n1)
    [ -n "$comp" ] || comp=$(lsblk -no UUID "$dev" 2>/dev/null | head -n1)
    [ -n "$comp" ] || comp=$(basename "$dev")
    comp=$(printf '%s' "$comp" | sed 's/[^A-Za-z0-9._-]/_/g')
    printf '%s' "$comp"
}

do_mount() {
    local dev=$1 target out fs
    target=$(dev_target "$dev")
    if [ -n "$target" ]; then
        printf 'Уже смонтировано в: %s\n' "$target"
        return 0
    fi
    fs=$(lsblk -no FSTYPE "$dev" 2>/dev/null | head -n1)
    [ -n "$fs" ] || die "$dev: файловая система не обнаружена (диск не размечен или повреждён). Если это флешка/SSD — форматирование: me ffl"
    if [ "$(id -u)" -eq 0 ]; then
        target="$MOUNT_ROOT/$(target_name "$dev")"
        if [ -n "$(findmnt --mountpoint "$target" -no SOURCE 2>/dev/null)" ]; then
            target="$target-$(basename "$dev")"
        fi
        mkdir -p -- "$target" || die "не удалось создать $target"
        if ! out=$(mount "$dev" "$target" 2>&1); then
            rmdir -- "$target" 2>/dev/null || true
            die "mount $dev: $out"
        fi
    else
        command -v udisksctl >/dev/null 2>&1 || die "нет udisksctl (запусти от root)"
        if ! out=$(udisksctl mount -b "$dev" 2>&1); then
            die "udisksctl mount $dev: $out"
        fi
    fi
    target=$(dev_target "$dev")
    [ -n "$target" ] || die "смонтировано, но точка не найдена (findmnt)"
    printf 'Смонтировано в: %s\n' "$target"
}

do_unmount() {
    local dev=$1 target out
    target=$(dev_target "$dev")
    [ -n "$target" ] || die "$dev не смонтирован"
    if [ "$(id -u)" -eq 0 ]; then
        if ! out=$(umount "$target" 2>&1); then
            die "umount $target: $out"
        fi
    else
        command -v udisksctl >/dev/null 2>&1 || die "нет udisksctl (запусти от root)"
        if ! out=$(udisksctl unmount -b "$dev" 2>&1); then
            die "udisksctl unmount $dev: $out"
        fi
    fi
    printf 'Отмонтировано: %s (было %s)\n' "$dev" "$target"
    case "$target" in "$MOUNT_ROOT"/*) rmdir -- "$target" 2>/dev/null || true ;; esac
}

do_info() {
    local dev=$1
    lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL,UUID,MOUNTPOINT "$dev"
    findmnt -no TARGET,SOURCE,FSTYPE,OPTIONS --source "$dev" 2>/dev/null || true
}

main() {
    if [ "${1:-}" = "-l" ]; then
        rows=$(list_rows)
        [ -n "$rows" ] || die "внешние USB-накопители не найдены"
        if command -v column >/dev/null 2>&1; then
            printf '%s\n' "$rows" | column -t -s $'\t'
        else
            printf '%s\n' "$rows"
        fi
        exit 0
    fi

    [ -t 0 ] && [ -t 1 ] || die "нужен интерактивный терминал (или me usb -l)"
    command -v fzf >/dev/null 2>&1 || die "не установлен: fzf"

    rows=$(list_rows)
    [ -n "$rows" ] || die "внешние USB-накопители не найдены"

    sel=$(printf '%s\n' "$rows" | fzf --reverse \
        --delimiter=$'\t' --with-nth=1,2,3,4,5,6 \
        --header='USB: устройство | размер | ФС | метка | точка монтирования | модель' \
        --prompt='USB > ') || exit 0
    [ -n "$sel" ] || exit 0
    dev=${sel%%$'\t'*}

    is_usb_dev "$dev" || die "отказ: $dev не USB-накопитель"

    act=$(printf '%s\n' 'Смонтировать' 'Отмонтировать' 'Инфо' | fzf --reverse \
        --prompt="$dev > " --header='Действие') || exit 0
    case "$act" in
        Смонтировать) do_mount "$dev" ;;
        Отмонтировать) do_unmount "$dev" ;;
        Инфо) do_info "$dev" ;;
        *) exit 0 ;;
    esac
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    main "$@"
fi
