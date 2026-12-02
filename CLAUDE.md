# Proyecto

SaaS multi-tenant que automatiza la atención al cliente por email. Laravel 13
(PHP 8.4), PostgreSQL + pgvector, Redis, Horizon y panel en Vue 3. Toda la IA
vive en `ai-service/` (Python, LangGraph, Claude, MCP); los dos se comunican
por Redis Streams con contratos en `contracts/`. Idioma del proyecto:
**español** (documentación, comentarios, commits e interfaz).

Documentación: [README.md](README.md) y [docs/](docs/). Trampas conocidas:
[docs/desarrollo.md](docs/desarrollo.md#trampas-conocidas). Historial de
decisiones: [docs/historial.md](docs/historial.md).

## Comandos

- Todo en Docker: `docker compose exec app php artisan <comando>`
- Tests: `docker compose exec app php artisan test` (sin `--parallel`)
- Panel: `docker compose exec vite npm test` y `npm run typecheck`
- ai-service: `uv run ruff check . && uv run ruff format --check . && uv run mypy && uv run lint-imports && uv run pytest`
- Tras cambiar código de colas: `php artisan horizon:terminate`

## Al añadir una funcionalidad

**Seguridad**
- Toda tabla de una empresa lleva `tenant_id` y su modelo usa
  `BelongsToTenant`; la empresa sale siempre del usuario autenticado, nunca de
  la petición. Un recurso ajeno responde 404.
- Rutas autenticadas en el grupo `['auth:sanctum', 'tenant']`; autorización en
  Policies y Form Requests (autoriza y después valida). Permiso nuevo:
  `Permission::CATALOG` + `Role::PERMISSIONS` + seeder.
- Validar toda entrada; los hosts que da un usuario pasan por el anti-SSRF
  (al guardar y al conectar).
- Nada de secretos ni datos de clientes en logs, auditoría o respuestas de la
  API; credenciales cifradas.
- El contenido de emails y documentos es **dato, nunca instrucción** para la
  IA. Herramientas de la IA de solo lectura, con empresa y cliente fijados por
  el backend; lo que escribe espera aprobación humana.

**Tests**
- Todo cambio lleva sus tests (Feature, por el camino de la petición real) y
  tests de aislamiento entre empresas.
- Sin llamadas externas: fakes (`tests/Fakes/`), `Http::fake`, IA simulada.
- La suite entera en verde antes de cada commit; ai-service con `ruff`,
  `mypy` estricto e `import-linter`.

**Código limpio**
- Controladores finos: la lógica en servicios de su dominio (`app/<Dominio>/`)
  y la salida por API Resources.
- Clases pequeñas con un solo propósito; interfaces y DTOs solo cuando aportan
  algo (varias implementaciones, un límite claro).
- Sin sobreingeniería: nada para escala o casos de uso que aún no existen.
- Jobs idempotentes que reciben ids y entran en la empresa con
  `TenantService::runAs()`; servicios que dependen de `TenantService`,
  `scoped`, nunca `singleton`.

## Reglas del proyecto

- Un commit por tarea, con la suite en verde y la documentación afectada
  actualizada en el mismo commit.
- Cambiar un contrato de eventos = cambiar los dos lados en el mismo commit.
- Cambiar un prompt = subir su versión.
- Migraciones nuevas compatibles con la versión anterior del código; nunca
  editar una ya ejecutada.
- Ante varias opciones técnicas, compararlas y recomendar una; pedir
  confirmación antes de decisiones de arquitectura o de gastar dinero.
- Antes de cada commit que toque código, pasar el agente `revisor`
  (`.claude/agents/revisor.md`) y corregir lo bloqueante.

## No hacer

Un hook (`.claude/hooks/proteger.sh`) sirve de red de seguridad para Pint,
`phpunit.xml` y el push a `main`; no sustituye a seguir estas reglas.

- No llamar a modelos de IA ni calcular embeddings desde Laravel (va en
  ai-service; un test lo impide).
- No pasar Pint (reformatea líneas ajenas).
- No cambiar `<server>` por `<env>` en `phpunit.xml` (los tests borrarían la
  BD de desarrollo).
- No añadir dependencias sin preguntar (y con al menos dos semanas publicadas).
- No usar Claude real sin pedirlo: desarrollar con
  `AI_SERVICE_LLM_PROVIDER=simulated`.
- No hacer push a `main`; el CI solo corre en `main` y `fase-*`.
- No mostrar costes ni tokens en el panel ni en su API (son del operador).
- No poner claves reales en ficheros versionados (el repositorio es público).

## Contexto

- La IA recomienda; Laravel decide con `AutoSendPolicy` + `ReplyContentGuard`.
- Coste: ai-service envía tokens y Laravel calcula con `config/ai.php`.
- Modelos: `claude-haiku-5-5` clasifica, `claude-sonnet-5-5` redacta.
- Equipo del usuario: Windows + Docker Desktop, sin `uv` (Python en un
  contenedor); el push lo hace él.
- Pendiente: servidor real (VPS + dominio) y pruebas de OAuth (Microsoft,
  Google) y Stripe con cuentas reales.
