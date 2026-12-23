#!/usr/bin/env bash
# Отправляет каждый файл из inputs/ в OPA и сравнивает решение с ожидаемым.
# Политика берётся из имени файла (writer_*, reader_*, cluster_admin_*),
# ожидание из суффикса: _ok -> allow=true, _bad -> allow=false.
set -euo pipefail

OPA_URL="${OPA_URL:-http://127.0.0.1:8181}"
cd "$(dirname "$0")/../inputs"

failed=0
for file in *.json; do
  name="${file%.json}"
  policy="${name%_*}"
  case "$name" in
    *_ok) expected=true ;;
    *) expected=false ;;
  esac

  # Data API OPA принимает входные данные в поле input
  result=$(jq '{input: .}' "$file" | curl -sf -X POST "$OPA_URL/v1/data/roles/$policy" \
    -H 'Content-Type: application/json' -d @-)
  allow=$(jq -r '.result.allow // false' <<<"$result")

  if [[ "$allow" == "$expected" ]]; then mark="OK  "; else mark="FAIL"; failed=1; fi
  printf '%s %-20s policy=%-13s allow=%-5s expected=%s\n' "$mark" "$name" "$policy" "$allow" "$expected"
  jq -r '.result.deny[]? | "       - " + .' <<<"$result"
done

exit "$failed"
