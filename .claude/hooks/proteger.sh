#!/usr/bin/env bash
# Hook PreToolUse del proyecto (ver .claude/settings.json): hace cumplir las
# reglas de CLAUDE.md que no pueden fallar. Lee de stdin el JSON de la
# herramienta y responde con una decisión de permiso. Solo usa grep (también
# está en Git Bash de Windows): no necesita jq.

entrada=$(cat)

decidir() {
    # $1: deny | ask ; $2: motivo (sin comillas dobles)
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"%s","permissionDecisionReason":"%s"}}\n' "$1" "$2"
    exit 0
}

contiene() {
    printf '%s' "$entrada" | grep -Eq "$1"
}

herramienta='"tool_name"[[:space:]]*:[[:space:]]*"'

if contiene "${herramienta}Bash\""; then
    # A partir de aquí solo se mira el comando, no el resto del JSON.
    entrada=$(printf '%s' "$entrada" | grep -Eo '"command"[[:space:]]*:[[:space:]]*"([^"\\]|\\.)*"' | head -n 1)

    # Push a main: nombrando la rama (origin main, HEAD:main) o desde main.
    if contiene 'git[[:space:]]+push'; then
        if contiene 'git[[:space:]]+push[^"]*[[:space:]:]main([[:space:]"]|$)' \
            || [ "$(git -C "${CLAUDE_PROJECT_DIR:-.}" branch --show-current 2>/dev/null)" = "main" ]; then
            decidir deny "Regla del proyecto: no se hace push a main. Trabaja en una rama y abre un pull request."
        fi
    fi

    # Pint reformatea líneas ajenas al cambio.
    if contiene 'bin/pint([[:space:]"]|$)'; then
        decidir deny "Regla del proyecto: no se ejecuta Pint (reformatea lineas ajenas al cambio)."
    fi
fi

if contiene "${herramienta}(Edit|Write)\"" && contiene '"file_path"[[:space:]]*:[[:space:]]*"[^"]*phpunit\.xml"'; then
    decidir ask "phpunit.xml: las variables criticas van en <server>, nunca en <env> (con <env> los tests usarian y borrarian la BD de desarrollo). Confirma el cambio."
fi

exit 0
