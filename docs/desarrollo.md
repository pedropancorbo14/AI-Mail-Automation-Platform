# Desarrollo

Guía para trabajar en el proyecto en local: comandos habituales, cómo
actualizar un entorno, tests, CI y problemas frecuentes. La puesta en marcha
desde cero está en el [README](../README.md#puesta-en-marcha).

## Comandos habituales

```bash
docker compose exec app php artisan migrate:fresh --seed     # BD de desarrollo desde cero
docker compose exec app php artisan tinker                   # consola interactiva
docker compose exec app php artisan route:list --path=api    # rutas de la API
docker compose logs -f horizon                               # colas
docker compose exec app tail -f storage/logs/laravel-$(date +%F).log
```

| Comando | Para qué |
|---|---|
| `mail:sync` | Sincronizar ya los buzones (el scheduler lo hace cada minuto). |
| `ai:process <id> --now [--reprocess]` | Procesar un email, esperar a ai-service y mostrar su historial. `--pending` y `--failed` encolan en bloque. |
| `ai:trace <id>` | Lo que hizo la IA con un email: pasos, herramientas, propuesta y coste. |
| `ai:automation <empresa> [--mode=] [--intents=]` | Modo de automatización y intenciones que se envían solas. |
| `ai:tools <empresa> [--enable=] [--disable=]` | Herramientas activadas para una empresa. |
| `ai:budget <empresa> [--daily=]` | Presupuesto diario de IA y gasto de hoy. |
| `kb:search "<pregunta>" --tenant=<id>` · `kb:reindex --all` | Buscar en la documentación o volver a indexarla. |
| `tenant:create` · `tenant:plan` | Crear una empresa con su propietario; ver o cambiar su plan. |
| `data:prune` · `data:forget-address <empresa> <email>` | Retención (cada noche) y derecho de supresión. |
| `security:check [--production]` | Comprobar que la configuración es apta para producción. |

Todos se ejecutan como `docker compose exec app php artisan <comando>`. En
ai-service, `docker compose exec ai-service ai-service-tool --list` ejecuta
herramientas del servidor MCP a mano.

## Actualizar un entorno existente

Tras traer cambios (`git pull`), lo que suele hacer falta:

```bash
docker compose exec app composer install
docker compose exec app php artisan migrate
docker compose exec app php artisan db:seed --class=RolesAndPermissionsSeeder   # permisos nuevos
docker compose up -d --build ai-service ai-mcp ai-results                       # ai-mcp usa la imagen de ai-service
docker compose exec horizon php artisan horizon:terminate                      # Horizon recarga el código
docker compose restart prometheus grafana                                      # alertas y dashboards nuevos
```

Si cambian `.env.docker.example` o `docker-compose.yml`, copia las variables
nuevas a tu `.env` y ejecuta `docker compose up -d`: los contenedores leen el
`.env` al crearse.

## Tests

| Parte | Herramienta | Comando |
|---|---|---|
| Laravel | Pest (PostgreSQL real, GreenMail para IMAP/SMTP) | `docker compose exec app php artisan test` |
| Panel | Vitest + `@vue/test-utils`, `vue-tsc` | `docker compose exec vite npm test` · `npm run typecheck` |
| ai-service | pytest, mypy estricto, ruff, import-linter | ver [ai-service](../ai-service/README.md#calidad) |
| Alertas | `promtool test rules` | `docker compose exec prometheus promtool test rules /etc/prometheus/alerts.test.yml` |

Filtros útiles: `php artisan test --filter=TenantIsolation`,
`--group=greenmail` (solo IMAP/SMTP real).

**Lo que conviene saber de los tests de Laravel:**

- Usan una BD PostgreSQL **separada** (`app_testing`), no SQLite.
  `DatabaseConnectionTest` falla si alguna vez apuntan a otra.
- ⚠️ En [`phpunit.xml`](../phpunit.xml) las variables críticas (`DB_DATABASE`,
  `APP_ENV`, `QUEUE_CONNECTION`…) van como `<server>`, no `<env>`: el
  contenedor ya las define y con `<env>` los tests usarían (y **borrarían**) la
  BD de desarrollo.
- Cada test empieza con la BD vacía y el catálogo de roles cargado.
- **Nada sale a internet:** Microsoft, Google, Stripe y la API interna de
  ai-service se simulan con `Http::fake()` y `preventStrayRequests()`.
- **IA:** Laravel no llama a ningún modelo. Los eventos van a
  `InMemoryEventStream` y los helpers de [`tests/Pest.php`](../tests/Pest.php)
  simulan a ai-service con resultados que cumplen el contrato:
  `processedEvent()`, `failedEvent()`, `applyAiResult()` y `processWithAi()`.
  La IA en sí se prueba en `ai-service/`.
- Otros helpers: `inTenant($tenant, fn)`, `incomingMessage([...])`,
  `metricSample()` (lee `/metrics` como Prometheus), `FakeMailProvider` y
  `Tests\Support\GreenMail` (cuentas reales por test).
- Las funciones de ayuda de los ficheros de test son **globales** en Pest:
  no repitas un nombre ya usado.
- Toda vista que use `@vite` se prueba con `withoutVite()` (el CI de PHP no
  compila el panel).
- **Tests de arquitectura** ([`tests/Feature/Security/`](../tests/Feature/Security/)):
  modelos con `tenant_id` sin `BelongsToTenant`, rutas de la API sin
  protección, SDKs de modelos o de PDF en Laravel, `dd`/`dump`, ejecución de
  comandos, `eval`/`unserialize` o `env()` fuera de `config/` hacen fallar la
  suite.

## CI

GitHub Actions ([`.github/workflows/tests.yml`](../.github/workflows/tests.yml))
en cada push a `main` y a ramas `fase-*`, y en cada pull request a `main`:

| Job | Qué comprueba |
|---|---|
| `tests` | Pest contra PostgreSQL + pgvector, Redis y GreenMail reales; `composer audit`. |
| `frontend` | Tipos del panel, Vitest, compilación y `npm audit`. |
| `observability` | Configuración de Prometheus (local y producción), Alertmanager y Caddy; pruebas de alertas y validación de los dashboards. |
| `ai-service` | ruff, mypy, import-linter, pytest, `pip-audit`, evaluación de humo con la IA simulada, la imagen Docker y kubeconform de los manifiestos. |
| `kubernetes` | Despliegue de ai-service en un clúster kind y prueba de humo. |
| `production` | El stack de producción completo con HTTPS: despliegue, login, copia y restauración, aviso por email, rollback y vuelta atrás automática (`scripts/staging-test.sh`). |

## Claude Code

El repositorio trae configuración para Claude Code en [`.claude/`](../.claude/):

- **Agente `revisor`** ([`agents/revisor.md`](../.claude/agents/revisor.md)):
  revisa un cambio contra las reglas del proyecto (aislamiento entre empresas,
  seguridad, tests, contratos, código limpio) y devuelve un informe con lo
  bloqueante y lo mejorable. Tiene instrucciones de solo leer (usa Bash para
  `git diff` y similares; no hay un bloqueo técnico). Se usa antes de cada
  commit que toque código: "pasa el revisor".
- **Hook de protección** ([`hooks/proteger.sh`](../.claude/hooks/proteger.sh),
  registrado en [`settings.json`](../.claude/settings.json)): una red de
  seguridad antes de cada comando o edición, no una garantía.
  - **Bloquea** el push a `main`: con la rama en el comando (`origin main`,
    `HEAD:main`, `+main`, `checkout main && git push`…), con `--all` o
    `--mirror`, o lanzado desde `main`.
  - **Bloquea** Pint (`vendor/bin/pint`, `vendor\bin\pint.bat`,
    `composer exec pint`…).
  - **Pide confirmación** antes de modificar `phpunit.xml`, con Edit/Write o
    desde la shell (`sed -i` o `--in-place`, `>`, `tee`, `mv`, `cp`, `rm`,
    `perl`).
  - Prefiere el falso positivo al hueco: un comando que solo *menciona* esas
    palabras también se bloquea, y basta con reescribirlo. Los dos casos más
    habituales hay que partirlos en dos comandos: un push seguido de
    `gh pr create --base main`, y `git rebase origin/main && git push`.
  - No cubre formas rebuscadas: la rama en una variable, un *refspec* con
    comodines, escribir `phpunit.xml` desde un script de Python o
    `git checkout otra -- phpunit.xml`. Tampoco `gh pr merge`, que fusiona
    en `main` sin push (la fusión la decide siempre una persona).
  - Necesita `bash`, `grep`, `sed` y `git` (en Windows, los de Git Bash). Si
    no puede ejecutarse, Claude Code lo trata como un error no bloqueante y
    deja pasar la acción.
  - **Al cambiarlo**, añadir el caso que lo motiva a
    [`proteger.casos.txt`](../.claude/hooks/proteger.casos.txt) y pasar
    `bash .claude/hooks/probar-proteger.sh` (necesita `jq`).
  - Para revisarlo o desactivarlo: `/hooks` en Claude Code.

## Trampas conocidas

Errores que ya costaron tiempo; conviene tenerlos presentes.

**Laravel**
- No ejecutar **Pint**: reformatea líneas ajenas al cambio y ensucia los diffs.
- Servicios que dependen (directa o indirectamente) de `TenantService` se
  registran como `scoped`, nunca `singleton`: un worker de colas vería la
  empresa del primer job.
- Migraciones **compatibles con la versión anterior** del código (añadir; no
  renombrar ni borrar en el mismo despliegue): el rollback solo cambia
  imágenes.
- Plantillas de correo en texto plano: Blade también escapa; usar `{!! !!}`.
- En comandos Artisan, no definir un método `context()` ni usar `{}` dentro
  de la firma.

**Tests**
- Las funciones de ayuda compartidas van en `tests/Pest.php`: las definidas en
  otro fichero no existen al lanzar un test suelto.
- En datasets de Pest, un parámetro `Closure` no se evalúa y `base_path()` no
  existe al cargar el fichero.
- `expectsOutputToContain` consume la línea entera: no esperar dos textos de
  la misma fila de una tabla.
- `jsonb` reordena claves: comparar con `toEqualCanonicalizing`.
- En aserciones "no contiene X", fijar los datos del actor: Faker puede
  generar justo ese texto.

**Contratos e IA**
- Al cambiar un contrato de eventos, buscar también productores fuera de los
  tests (p. ej. la prueba de humo de Kubernetes).
- Cambiar el texto o el esquema de un prompt exige subir su versión (un test
  fija el hash).
- En ai-service, pasar `ruff format` y `ruff check` también al tocar solo
  tests. `ai-mcp` usa la imagen de `ai-service`: reconstruir los dos.
- Expectativas de la evaluación: solo se corrigen si el motivo se justifica
  sin mirar la respuesta de la IA; las de seguridad nunca se relajan.

**Métricas**
- Toda métrica se declara en `App\Observability\Metrics`. No cambiar las
  etiquetas de una métrica existente (Redis guarda su definición): crear otra
  con otro nombre. No usar las etiquetas `job` ni `instance`.
- `increase()` no cuenta la primera aparición de una serie: las alertas de
  recuento añaden `or (serie unless serie offset 15m)`.

**Entorno**
- `storage/` del contenedor es un volumen: los scripts sueltos se pasan por
  stdin (`docker compose exec -T app php < script.php`).
- Si `mail:sync` deja de ejecutarse tras un fallo del scheduler:
  `php artisan schedule:clear-cache` (mutex de `withoutOverlapping`).
- Reiniciar GreenMail borra sus cuentas y cambia el UIDVALIDITY.
- En Windows (PowerShell) no hay `\` de continuación de línea, y sin `uv`
  los comandos de ai-service se ejecutan en un contenedor `python:3.12-slim`
  dentro de la red `ai-mail-automation-platform_app-net`.

## Ideas valoradas

Sin compromiso; solo si hay demanda real:

- Más tiendas (PrestaShop, Shopify) y un helpdesk real (Zammad) para tickets.
- Herramientas para contratos o suscripciones.
- Herramienta genérica configurable por empresa (arriesgada: SSRF y datos de
  otros clientes).
- Probar automáticamente un buzón al crearlo (hoy queda `pending`).
- Iniciar sesión en el panel con Microsoft o Google.
- Escalar ai-service por mensajes pendientes (KEDA).

## Problemas frecuentes

| Síntoma | Causa y solución |
|---|---|
| Todos los emails van a `human_review` | Es lo normal en modo `draft` (el de por defecto). El motivo de cada caso está en su historial (`email_status_changes`): modo, intención no permitida, confianza baja, límites de gasto o del plan… |
| Emails en `failed` con "El servicio de IA no está bien configurado" | La clave de Anthropic es incorrecta, se revocó o no hay saldo: revisa `ANTHROPIC_API_KEY`, `docker compose up -d ai-service` y `ai:process --failed`. |
| El panel sale en blanco | Ni Vite ni build: `docker compose up -d vite` (mira `docker compose logs vite`) o `docker compose run --rm vite npm run build`. |
| No puedo iniciar sesión en el panel ("solo para el panel") | Entra por la URL de `APP_URL` (`http://localhost:8080`): Sanctum solo abre sesión a los dominios de `SANCTUM_STATEFUL_DOMAINS`. |
| "La sesión ha caducado. Recarga la página." (419) | Token CSRF caducado: recarga la página. |
| `horizon` en bucle "Restarting" | Faltan `vendor/` o `APP_KEY`: pasos 3–4 del arranque. |
| `No application encryption key has been specified` | Se generó la clave pero los contenedores no se recrearon: `docker compose up -d`. |
| Un puerto ya está en uso (8080, 3000, 9090, 3100, 5433) | Cámbialo en `.env`: `APP_PORT`, `GRAFANA_PORT`, `PROMETHEUS_PORT`, `LOKI_PORT`, `DB_FORWARD_PORT`. Si pasa justo al recrear contenedores (`docker compose up -d`), Docker Desktop aún no había liberado el puerto: repite el comando. |
| Desde otro equipo de la red no se abre el panel | Todos los puertos escuchan solo en `127.0.0.1`. Para la app: `APP_BIND=0.0.0.0` en `.env` y `docker compose up -d nginx` (Grafana, Prometheus y Loki se quedan en local a propósito). |
| Un email va a revisión humana con "presupuesto diario de IA" o "ha enviado más de N emails en 24 h" | Freno del gasto de IA. Mira `ai:budget <empresa>`; súbelo con `--daily=`, o espera al día siguiente / a que pasen 24 h. Luego `ai:process <id> --now --reprocess`. |
| Una respuesta segura no se envía sola: "La respuesta incluye enlaces que no son de la empresa…" (o pedidos, importes, direcciones) | Revisión del texto antes de enviar: algo de la respuesta no sale ni del email ni de los datos que consultó la IA. Lo revisa una persona; es intencionado. |
| Después de cambiar la contraseña, el panel pide entrar en otro navegador | Es lo previsto: cambiarla cierra las demás sesiones y revoca los tokens de API. |
| Mi buzón local (GreenMail) da "dirección interna no permitida" | `MAIL_CONNECTIONS_ALLOW_PRIVATE_HOSTS=true` solo vale con `APP_ENV=local`; y `169.254.x.x` no se permite nunca. |
| Falta la extensión `vector` o la BD `app_testing` | El script de inicio de Postgres solo se ejecuta con un volumen nuevo: `docker compose down -v` (⚠️ borra los datos locales) y volver a levantar. |
| `429 Too Many Requests` al probar el login | Límite de 5 intentos/min por email+IP; espera un minuto. |
| `scripts/staging-test.sh` o Caddy: "address already in use" en el 80 o el 443 | Otro programa usa esos puertos (en Windows, a veces IIS o Skype; en Linux, otro nginx/Apache). Páralo o prueba en el CI. |
| Producción: Caddy no consigue el certificado | El dominio de `APP_DOMAIN` tiene que apuntar a la IP del servidor y los puertos 80 y 443 estar abiertos (Let's Encrypt comprueba por ahí). Mira `docker compose -f docker-compose.prod.yml --env-file .env.production logs caddy`. |
| Producción: el compose dice "Falta …" | Falta un secreto en `.env.production` (créalo con `scripts/init-env.sh`, que los genera todos). |
| Los tests del grupo `greenmail` fallan con "No se pudo conectar" | GreenMail no está levantado: `docker compose up -d greenmail`. |
| "El servidor X apunta a una dirección interna no permitida" en local | Protección anti-SSRF. Para usar GreenMail u otro servidor local: `MAIL_CONNECTIONS_ALLOW_PRIVATE_HOSTS=true` en `.env` (**nunca en producción**). |
| Llegan correos al buzón pero no aparecen en `emails` | El buzón no está `active` (pruébalo con `POST /mail-connections/{id}/test`), la 1ª sincronización solo fija el punto de partida (lo anterior no se importa), o Horizon no procesa la cola `mail`: `docker compose exec horizon php artisan horizon:supervisors` debe mostrar `supervisor-mail`. Mira `last_error` en `mail_sync_states`. |
| Tras cambiar código o `config/horizon.php` los jobs siguen igual | Horizon mantiene el código cargado: `docker compose exec horizon php artisan horizon:terminate` (el contenedor lo vuelve a arrancar). |
| Los emails se guardan pero se quedan en `received` | `AI_PROCESS_ON_INGEST=false`, o Horizon no procesa la cola `ai`: `horizon:supervisors` debe mostrar `supervisor-ai` (si no, `horizon:terminate`). Para encolarlos: `ai:process --pending`. |
| No se envía nada aunque la empresa esté en `auto` | `AI_AUTO_SEND=false`, la intención no está en `ai:automation <empresa>`, o el motivo está en `email_status_changes`. Si el email está `approved`, Horizon no procesa la cola `mail` (`supervisor-mail`). |
| Un email en `failed` con "No se pudo enviar la respuesta" | El servidor rechazó el envío o falló la conexión tras los reintentos (`send_error` en `email_replies`). No se reprocesa solo para no enviarlo dos veces: aparece en la **bandeja de revisión**, donde una persona comprueba si llegó y responde o lo cierra. |
| "Este email ya no está esperando a una persona" (409) al aprobar | Otra persona (o la plataforma) decidió antes: recarga la página para ver su estado. |
| No veo la tarjeta "Revisión" en un email | Solo aparece si el email espera a una persona (`human_review` o `failed`) y tu rol tiene `emails.review` (en un entorno antiguo: `db:seed --class=RolesAndPermissionsSeeder`). |
| En Grafana, "Aprobadas sin cambios" o los totales salen por debajo de la realidad | Limitación de Prometheus: `increase()` no cuenta la primera aparición de una serie. Con uso continuo no se nota; la cifra exacta está en **Revisión → Historial** del panel. |
| Un documento se queda en `failed`: "El modelo bge-m3 no está descargado en Ollama" | Falta descargarlo: `docker compose exec ollama ollama pull bge-m3` y después reindexar (`kb:reindex --all` o el botón del panel). |
| Un documento se queda en "Indexando" | ai-service o `ai-results` no están en marcha (`docker compose ps`), o ai-service no llega a Laravel por `AI_SERVICE_LARAVEL_URL`. `ai:reconcile-remote` lo republica cada 5 min y, tras 3 intentos, lo deja con error. |
| "El PDF no contiene texto extraíble" | Es un PDF escaneado (solo imágenes). El OCR no está soportado todavía: súbelo en texto o PDF con texto. |
| El agente no consulta pedidos (solo documentación) | Las herramientas de pedidos no están activadas para la empresa: `ai:tools 1 --enable=get_order --enable=get_customer_orders`. |
| Los emails se quedan en `processing` | ai-service o `ai-results` no están en marcha (`docker compose ps`; logs: `docker compose logs ai-service`). Sin clave de Anthropic el worker no arranca. Tras 15 min se republican y, tras 3 intentos, pasan a revisión humana. |
| Grafana no arranca: "Datasource provisioning error: data source not found" | Un Grafana antiguo tenía los datasources con otro `uid`. El provisioning ya los borra y recrea (`deleteDatasources`); si aun así falla: `docker compose rm -sf grafana && docker volume rm <proyecto>_grafana-data` (⚠️ borra lo creado a mano en Grafana). |
| El target `laravel` sale DOWN en Prometheus (http://localhost:9090/targets) | `METRICS_TOKEN` de `.env` distinto del de `docker/prometheus/prometheus.yml`, o nginx no está en la red `observability-net` (`docker compose up -d nginx`). |
| Los dashboards salen vacíos | Aún no hay datos en el periodo (cambia el rango arriba a la derecha) o el target `laravel` está DOWN. "Gasto por día" muestra los días ya terminados: para hoy, "Últimas 24 h". |
| Cambié `AI_SERVICE_LLM_PROVIDER` (u otra variable) y los emails siguen igual | Los contenedores leen el `.env` al crearse: `docker compose up -d ai-service` (y `horizon:terminate` para las variables de Laravel). |
| Un email va a revisión humana con "periodo de prueba terminó", "suscripción está cancelada" o "ha usado los N emails con IA de este mes" | Límite del plan. Mira `tenant:plan <empresa>`; cambia el plan (o que el propietario contrate uno) y reprocesa con `ai:process <id> --now --reprocess`. |
| Añadir un usuario, buzón o documento da 402 | Límite del plan de la empresa: cambiar de plan (o desactivar un buzón que no se use). |
| Pagué en Stripe y el plan no cambia | El webhook no llega o la firma no coincide: alerta `AvisosDeStripeConFirmaMala`, `STRIPE_WEBHOOK_SECRET` tiene que ser el del webhook (en local, el de `stripe listen`) y los precios `STRIPE_PRICE_*` los del producto. Mira el log ("Aviso de Stripe") y la tabla `billing_events`. |
| "Confirma tu email antes de entrar" | Cuenta creada desde la web sin confirmar: botón "Enviarme otro enlace" en la entrada. En local el email está en `storage/logs` (`MAIL_MAILER=log`). |
| "La conexión con microsoft/google no está configurada en este servidor" | Faltan `MICROSOFT_CLIENT_ID/SECRET` o `GOOGLE_CLIENT_ID/SECRET` (ver [correo.md](correo.md#conectar-microsoft-365-o-gmail-oauth)). |
