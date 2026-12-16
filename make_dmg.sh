#!/bin/bash
# Упаковка «Автокликера» в .dmg для распространения (без нотаризации Apple).
# Запуск: bash make_dmg.sh   (сначала должна быть собрана «Автокликер.app»: bash build.sh)
set -euo pipefail
cd "$(dirname "$0")"

APP="Автокликер.app"
VOLUME="Автокликер"
DMG="Автокликер.dmg"
STAGE="$(mktemp -d)"

if [ ! -d "$APP" ]; then
  echo "Нет «$APP». Сначала выполните: bash build.sh"
  exit 1
fi

cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Программы"

rm -f "$DMG"
hdiutil create -volname "$VOLUME" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"

echo "Готово: $(pwd)/$DMG"
echo "Без нотаризации Apple при первом запуске macOS покажет предупреждение."
echo "Чтобы разрешить запуск: Системные настройки → Конфиденциальность и безопасность → «Всё равно открыть»."
