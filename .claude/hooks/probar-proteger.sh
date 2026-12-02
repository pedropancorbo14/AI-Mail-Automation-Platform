#!/usr/bin/env bash
# Prueba proteger.sh con los casos de proteger.casos.txt (una línea por caso:
# esperado|nombre|JSON de entrada del hook). Necesita jq.
#   bash .claude/hooks/probar-proteger.sh
# Al cambiar el hook, añade aquí el caso que motivó el cambio.

dir=$(cd "$(dirname "$0")" && pwd)
fallos=0
while IFS='|' read -r esperado nombre json; do
    [ -z "$esperado" ] && continue
    # CLAUDE_PROJECT_DIR inexistente: la rama actual no influye en el resultado.
    r=$(printf '%s' "$json" | CLAUDE_PROJECT_DIR=/nonexistent bash "$dir/proteger.sh" \
        | jq -r '.hookSpecificOutput.permissionDecision' 2>/dev/null)
    r=${r:-allow}
    if [ "$r" != "$esperado" ]; then
        fallos=$((fallos + 1))
        printf 'FALLO  esperado %-5s obtenido %-5s %s\n' "$esperado" "$r" "$nombre"
    fi
done < "$dir/proteger.casos.txt"
echo "$(grep -c . "$dir/proteger.casos.txt") casos, $fallos fallos"
[ "$fallos" -eq 0 ]
