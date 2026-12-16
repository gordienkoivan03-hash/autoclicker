#!/bin/bash
# Проверяет скачивания релиза и новые Issues репозитория, присылает уведомление macOS при изменениях.
# Запуск вручную: bash watch_stats.sh
set -uo pipefail

REPO="gordienkoivan03-hash/autoclicker"
STATE="$HOME/.autoclicker_stats.json"

downloads="$(gh api "repos/$REPO/releases" --jq '[.[].assets[].download_count] | add // 0' 2>/dev/null)"
issues="$(gh api "repos/$REPO/issues?state=open" --jq '[.[] | select(.pull_request == null)] | length' 2>/dev/null)"

if [ -z "$downloads" ] || [ -z "$issues" ]; then
  echo "Не удалось получить данные от GitHub (нет сети или вход в gh)."
  exit 1
fi

prev_downloads=0
prev_issues=0
if [ -f "$STATE" ]; then
  prev_downloads="$(/usr/bin/python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("downloads",0))' "$STATE")"
  prev_issues="$(/usr/bin/python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("issues",0))' "$STATE")"
fi

messages=()
if [ "$downloads" -gt "$prev_downloads" ]; then
  messages+=("Скачиваний: $downloads (было $prev_downloads)")
fi
if [ "$issues" -gt "$prev_issues" ]; then
  messages+=("Новых обращений (Issues): $issues (было $prev_issues)")
fi

if [ "${#messages[@]}" -gt 0 ]; then
  text="$(printf '%s\n' "${messages[@]}")"
  osascript -e "display notification \"$(echo "$text" | tr '\n' ' ')\" with title \"Автокликер: новая активность\""
  echo "$text"
else
  echo "Изменений нет (скачиваний: $downloads, открытых Issues: $issues)."
fi

printf '{"downloads": %s, "issues": %s}\n' "$downloads" "$issues" > "$STATE"
