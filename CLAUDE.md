# CLAUDE.md

Guía de trabajo para este repositorio. Qué es el proyecto, qué decisiones
están vigentes, cómo se trabaja y qué trampas ya se conocen. La documentación
funcional está en [`README.md`](README.md) y [`docs/`](docs/); el diario
completo de desarrollo (especificación inicial, decisiones y pruebas fase a
fase) está en [`docs/historial.md`](docs/historial.md).

Idioma del proyecto: **español** (documentación, comentarios, mensajes de
commit y textos de la interfaz).

## Proyecto

Plataforma SaaS multi-tenant de automatización de emails para empresas:
recibe los correos de sus buzones, los clasifica con IA, consulta su
documentación (RAG) y sus sistemas (pedidos, facturas, citas, tickets) con
herramientas controladas, redacta una respuesta con fuentes y decide si se
envía sola o la revisa una persona. Todo auditado y medido.

Es un proyecto de portfolio con vocación de producto: cada decisión debe
poder defenderse en una entrevista técnica y evolucionar hacia producción.

**Estado (diciembre de 2026):** las 17 fases del plan están hechas y probadas
en local y en el CI, incluido el microservicio de IA (sus 6 fases). Pendiente:
despliegue en un servidor real y pruebas con cuentas reales (ver
[Pendiente](#pendiente)).

## Arquitectura y decisiones vigentes

- **Laravel** (monolito modular, `app/<Dominio>/`) es dueño de empresas,
  usuarios, panel, API, buzones, ingesta, estados del email, reglas de envío,
  control de gasto, costes y planes.
- **`ai-service/`** (Python, LangGraph, MCP, hexagonal) es el **único motor de
  IA**: clasificación, RAG (indexado y búsqueda), herramientas, agente. El
  motor de IA que hubo en Laravel se retiró; un test de arquitectura impide
  usar SDKs de modelos o embeddings en `app/`.
- **Comunicación por eventos** en Redis Streams (`email.received.v1`,
  `email.processed.v1`, `document.*`…) con JSON Schema en
  [`contracts/`](contracts/README.md), validados en los dos lados con los
  mismos ejemplos. Entrega al menos una vez: todo idempotente.
- **La IA recomienda, Laravel decide:** `AutoSendPolicy` y `ReplyContentGuard`
  tienen la última palabra antes de enviar.
- **La IA nunca accede a datos directamente:** herramientas del servidor MCP,
  solo lectura, con empresa y cliente fijados por el backend; las acciones que
  escriben esperan aprobación humana (`interrupt` + checkpoints).
- **ai-service no escribe tablas de Laravel:** tiene su esquema `ai_service`
  con su propio rol de PostgreSQL.
- **Costes:** ai-service envía tokens; Laravel calcula el coste con
  `config/ai.php` (única tabla de precios). Costes y tokens son del operador:
  Grafana y comandos, **nunca** en el panel ni en su API (hay un test).
- **Proveedor de IA:** solo Anthropic. Por defecto `claude-haiku-5-5` para
  clasificar y `claude-sonnet-5-5` para redactar (elegidos con la evaluación
  de `ai-service/evals/`). Umbral de confianza de la respuesta: 0,80.
- **Embeddings locales** (Ollama + `bge-m3`, 1024 dimensiones): los
  documentos de las empresas no salen del servidor.
- **Multi-tenant en una sola BD con `tenant_id`.** La empresa sale siempre del
  usuario autenticado; `BelongsToTenant` falla cerrado; un recurso de otra
  empresa responde 404. Reglas completas en
  [`docs/arquitectura.md`](docs/arquitectura.md#reglas-para-código-nuevo).
- **Correo por protocolos e interfaces**, no por clientes: `MailProvider` con
  IMAP/SMTP, Microsoft Graph y Gmail. Nunca se modifica el buzón del cliente.

## Mapa del repositorio

| Ruta | Contenido |
|---|---|
| `app/` | Laravel por dominio: `Tenancy`, `Mail`, `AI` (integración), `Automation`, `Documents`, `ERP`, `Tools`, `Billing`, `Security`, `Observability` |
| `resources/js/panel/` | Panel (Vue 3 + TypeScript + Naive UI) |
| `ai-service/` | Microservicio de IA, sus tests, `evals/` y `deploy/k8s/` |
| `contracts/` | Eventos, catálogo de herramientas, API estándar de integraciones, SQL de roles |
| `docker/`, `docker-compose*.yml` | Stack local, de producción y tienda WooCommerce de pruebas |
| `scripts/` | Despliegue, rollback, copias, staging |
| `docs/` | Documentación por área |

## Comandos

```bash
docker compose up -d                                        # stack local (ver README para el primer arranque)
docker compose exec app php artisan test                    # Pest (todo, incluido el grupo greenmail)
docker compose exec vite npm test && docker compose exec vite npm run typecheck
docker compose exec prometheus promtool test rules /etc/prometheus/alerts.test.yml
cd ai-service && uv run ruff check . && uv run ruff format --check . && uv run mypy && uv run lint-imports && uv run pytest
cd ai-service && uv run ai-service-eval --provider simulated --smoke     # evaluación sin coste
scripts/staging-test.sh                                     # stack de producción completo en https://localhost
```

Comandos de la aplicación (`ai:process`, `ai:trace`, `ai:automation`,
`ai:tools`, `kb:*`, `tenant:*`, `data:*`, `security:check`…) en
[`docs/desarrollo.md`](docs/desarrollo.md#comandos-habituales).

## Forma de trabajar

- **Paso a paso:** explicar brevemente el objetivo, dividir en tareas
  pequeñas y hacer una (o un grupo pequeño) cada vez. Ante varias opciones
  técnicas, compararlas brevemente y recomendar una (simplicidad, seguridad,
  posibilidades reales de producción). Pedir confirmación antes de decisiones
  de arquitectura o de gastar dinero.
- **Hecho = funcionando de verdad**, no solo escrito: probado con tests y, si
  aplica, en el stack. Si algo falla, diagnosticar antes de seguir.
- **Un commit por tarea**, solo con la suite en verde, y con la documentación
  afectada (`README.md`, `docs/`, este fichero si cambia una decisión o el
  estado) actualizada en el mismo commit. El detalle de lo hecho va en el
  mensaje de commit, no aquí.
- **Ramas:** nunca trabajar ni hacer push en `main` sin permiso explícito.
  El CI solo se lanza en `main` y en ramas `fase-*`. Tras cada push, comprobar
  el CI y arreglarlo antes de continuar. En el equipo del usuario, el push lo
  hace él.
- **Sin gastar en IA por defecto:** desarrollar y probar con la IA simulada
  (`AI_SERVICE_LLM_PROVIDER=simulated`); usar Claude real solo cuando el
  usuario lo pida, con tope de gasto (`--max-cost-usd`).
- **Sin sobreingeniería:** nada de construir para escala o casos de uso que
  aún no existen. Interfaces, DTOs y servicios cuando aporten valor;
  controladores finos.
- **Dependencias:** versiones publicadas hace al menos dos semanas y fijadas
  en el lock; `composer audit`, `npm audit` y `pip-audit` en el CI.
- **Secretos:** el repositorio es público. Nunca claves reales en ficheros
  versionados (`.env.testing` deja `APP_KEY` vacía; el CI la genera).

## Convenciones y trampas conocidas

**Laravel**
- `phpunit.xml` usa `<server>`, no `<env>`, para las variables críticas: con
  `<env>` los tests usarían y borrarían la BD de desarrollo.
- No ejecutar **Pint**: reformatea líneas ajenas al cambio.
- Servicios que dependen (directa o indirectamente) de `TenantService` se
  registran como `scoped`, nunca `singleton` (un worker vería otra empresa).
- Los jobs reciben ids y entran en la empresa con `TenantService::runAs()`.
- Migraciones **compatibles con la versión anterior** del código (añadir; no
  renombrar ni borrar en el mismo despliegue): el rollback solo cambia
  imágenes.
- Permiso nuevo: `Permission::CATALOG` + `Role::PERMISSIONS` +
  `RolesAndPermissionsSeeder` (y recordarlo en las instrucciones de
  actualización).
- Plantillas de correo en texto plano: Blade también escapa; usar `{!! !!}`.
- `jsonb` reordena claves: comparar con `toEqualCanonicalizing`.
- En comandos Artisan, no llamar a un método `context()` ni usar `{}` dentro
  de la firma.

**Tests (Pest y Vitest)**
- Las funciones de ayuda de los ficheros de test son globales: no repetir
  nombres; las compartidas van en `tests/Pest.php` (si no, no existen al
  lanzar un fichero suelto).
- Toda vista con `@vite` se prueba con `withoutVite()`.
- En datasets, un parámetro `Closure` no se evalúa, y `base_path()` no
  existe al cargar el fichero.
- `expectsOutputToContain` consume la línea entera: no esperar dos textos de
  la misma fila de una tabla.
- En aserciones "no contiene X", fijar los datos del actor (Faker puede
  generar justo ese texto).

**Contratos, IA y ai-service**
- Cambiar un contrato es cambiar los dos lados en el mismo commit; buscar
  también productores fuera de los tests (p. ej. la prueba de humo de
  Kubernetes).
- Los prompts están versionados por hash: cambiar su texto o su esquema
  exige subir la versión.
- En ai-service, pasar siempre `ruff format` y `ruff check` (también al tocar
  solo tests), `mypy` estricto e `import-linter` (capas hexagonales).
- `ai-mcp` usa la imagen de `ai-service`: reconstruir los dos.
- Expectativas de la evaluación: solo se corrigen si el motivo se justifica
  sin mirar la respuesta de la IA; las de seguridad nunca se relajan.

**Métricas y entorno**
- Toda métrica se declara en `App\Observability\Metrics`. No cambiar las
  etiquetas de una métrica existente (Redis guarda su definición): crear otra.
  No usar las etiquetas `job` ni `instance`.
- `increase()` no cuenta la primera aparición de una serie: las alertas de
  recuento añaden `or (serie unless serie offset 15m)`.
- Horizon mantiene el código cargado (`horizon:terminate`) y los contenedores
  leen `.env` al crearse (`docker compose up -d <servicio>`).
- `storage/` del contenedor es un volumen: scripts sueltos por stdin
  (`docker compose exec -T app php < script.php`).
- Si `mail:sync` deja de ejecutarse tras un fallo del scheduler:
  `php artisan schedule:clear-cache` (mutex de `withoutOverlapping`).
- Reiniciar GreenMail borra sus cuentas y cambia el UIDVALIDITY.

**Equipo del usuario:** Windows + Docker Desktop (PowerShell: sin `\` de
continuación), PostgreSQL expuesto en `127.0.0.1:5433` (lo consulta con
HeidiSQL) y sin `uv` en Windows: los comandos de ai-service se ejecutan en un
contenedor `python:3.12-slim` dentro de la red `ai-mail-automation-platform_app-net`.

## Pendiente

**Fase 16, parte 2 (servidor real):** VPS con ≥ 4 GB de RAM y dominio;
cortafuegos 22/80/443, SSH solo con clave y actualizaciones automáticas;
copias fuera del servidor y cifradas; migrar Promtail a Grafana Alloy;
valorar un registro de imágenes si hay más de un servidor.

**Pruebas con servicios reales:** OAuth de Microsoft (Entra ID) y Google
(verificación por `gmail.readonly`), Stripe en modo de pruebas y su webhook
con el dominio real.

**Ideas valoradas, sin compromiso** (solo si hay demanda real):
- Más tiendas (PrestaShop, Shopify) y un helpdesk real (Zammad) para tickets.
- Herramientas para contratos o suscripciones.
- Herramienta genérica configurable por empresa (arriesgada: SSRF, datos de
  otros clientes).
- Probar automáticamente un buzón al crearlo (hoy queda `pending` hasta
  probarlo).
- Iniciar sesión en el panel con Microsoft o Google (el OAuth actual solo
  conecta buzones).
- Escalado de ai-service por mensajes pendientes (KEDA).
- Revisar si Haiku da poca confianza a algunas clasificaciones (Fase 15).
