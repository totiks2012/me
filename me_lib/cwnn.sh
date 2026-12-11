#!/usr/bin/env bash
#true_method
#true_afm
# cwnn — AFM-обёртка: только сменить владельца на puppy:puppy.
#
# Вызывает cwn.sh -n --skip-owned: ничего не копирует, а исправляет владельца
# выбранного/отмеченного объекта. Если объект уже принадлежит puppy:puppy,
# действие пропускается с сообщением «уже puppy».
#
# Из AFM без аргументов берутся AFM_MARKED_JSON и AFM_SELECTED.

set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

case "${1:-}" in
    -h|--help)
        cat <<'EOF'
cwnn — только сменить владельца на puppy:puppy (AFM-обёртка).

Использование:
  me cwnn              из AFM: отмеченные/текущий объект
  me cwnn -h           эта справка

Ничего не копирует. Уже принадлежащее puppy:puppy пропускает
с сообщением «уже puppy». Работает только с путями внутри ~puppy.
Требуется запуск от root.
EOF
        exit 0
        ;;
esac

exec "$SCRIPT_DIR/cwn.sh" -n --skip-owned "$@"
