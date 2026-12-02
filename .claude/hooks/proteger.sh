#!/usr/bin/env bash
# Hook PreToolUse del proyecto (ver .claude/settings.json): red de seguridad
# para las reglas de CLAUDE.md que no pueden fallar. Lee de stdin el JSON de
# la herramienta y responde con una decisión de permiso. Usa bash, grep, sed y
# git (todos en Git Bash de Windows); no necesita jq.
#
# Prefiere el falso positivo al hueco: un comando que solo *menciona* "main"
# junto a un push, o la palabra "pint", también se bloquea.

entrada=$(cat)

decidir() {
    # $1: deny | ask ; $2: motivo (sin comillas dobles)
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"%s","permissionDecisionReason":"%s"}}\n' "$1" "$2"
    exit 0
}

herramienta='"tool_name"[[:space:]]*:[[:space:]]*"'
aviso_phpunit="phpunit.xml: las variables criticas van en <server>, nunca en <env> (con <env> los tests usarian y borrarian la BD de desarrollo). Confirma el cambio."

if printf '%s' "$entrada" | grep -Eq "${herramienta}Bash\""; then
    # Solo el comando, no la descripción ni el resto del JSON. Se normaliza:
    # saltos de línea, comillas y separadores (; & | ( ) +) pasan a espacios y
    # las barras invertidas de Windows a "/".
    crudo=$(printf '%s' "$entrada" \
        | grep -Eo '"command"[[:space:]]*:[[:space:]]*"([^"\\]|\\.)*"' | head -n 1 \
        | sed -e 's/^"command"[[:space:]]*:[[:space:]]*"//' -e 's/"$//' \
              -e 's#\\\\#/#g' -e 's/\\[nrt]/ /g' -e 's/\\"/ /g')
    comando=" $(printf '%s' "$crudo" | sed -e "s/[\"'+;&|()<>\`{}]/ /g") "

    contiene() { printf '%s' "$comando" | grep -Eq "$1"; }

    # Push a main: "git [opciones] push" con "main" como palabra en cualquier
    # parte del comando (origin main, HEAD:main, refs/heads/main, +main,
    # checkout main && git push...), --all / --mirror, o lanzado desde main.
    if contiene '[[:space:]/]git(\.exe)?([[:space:]]+-[^[:space:]]+([[:space:]]+[^-[:space:]][^[:space:]]*)?)*[[:space:]]+push[[:space:]]'; then
        rama=$(git -C "${CLAUDE_PROJECT_DIR:-.}" branch --show-current 2>/dev/null)
        if contiene '[[:space:]:/]main[[:space:]]' || contiene '[[:space:]]--(all|mirror)[[:space:]]' || [ "$rama" = "main" ]; then
            decidir deny "Regla del proyecto: no se hace push a main. Trabaja en una rama y abre un pull request. (Si main solo aparecia como texto, reescribe el comando.)"
        fi
    fi

    # Pint (vendor/bin/pint, vendor\bin\pint, composer exec pint...).
    if contiene '[[:space:]/]pint(\.(bat|cmd|phar))?[[:space:]]'; then
        decidir deny "Regla del proyecto: no se ejecuta Pint (reformatea lineas ajenas al cambio). (Si pint solo aparecia como texto, reescribe el comando.)"
    fi

    # phpunit.xml modificado desde la shell: sed -i / --in-place (en cualquier
    # posición), redirección hacia el fichero, o tee, mv, cp, rm, perl.
    if contiene 'phpunit\.xml'; then
        if { contiene '[[:space:]/]sed[[:space:]]' && contiene '[[:space:]](-[a-zA-Z]*i|--in-place)'; } \
            || printf '%s' "$crudo" | grep -Eq '>[[:space:]]*[^[:space:]]*phpunit\.xml' \
            || contiene '[[:space:]/](tee|mv|cp|rm|perl)[[:space:]]'; then
            decidir ask "$aviso_phpunit"
        fi
    fi
    exit 0
fi

if printf '%s' "$entrada" | grep -Eq "${herramienta}(Edit|Write)\"" \
    && printf '%s' "$entrada" | grep -Eq '"file_path"[[:space:]]*:[[:space:]]*"[^"]*phpunit\.xml(\.dist)?"'; then
    decidir ask "$aviso_phpunit"
fi

exit 0
