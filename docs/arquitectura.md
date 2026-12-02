# Arquitectura

Monolito modular en **Laravel** más un **microservicio de IA en Python**
([`ai-service/`](../ai-service/README.md)). Laravel es dueño de los datos y de
las decisiones finales; ai-service hace toda la IA y se comunica con Laravel
por eventos versionados en Redis Streams.

| Responsabilidad | Dónde |
|---|---|
| Empresas, usuarios, permisos, panel y API | Laravel |
| Conexión con los buzones, ingesta y envío de correo | Laravel |
| Estados del email, reglas finales de envío, control de gasto y costes | Laravel |
| Clasificación, RAG, herramientas (MCP), agente e indexado de documentos | ai-service |

## Componentes

```
                    Cliente (panel, API, integraciones)
                                  │
                                nginx
                                  │
 ┌──────────────── Laravel (una sola imagen de PHP) ────────────────┐
 │ app (PHP-FPM) · horizon (colas) · scheduler · ai-results          │
 └──────┬──────────────────────┬──────────────────────────┬─────────┘
        │                      │ Redis Streams             │
   PostgreSQL              ┌───┴────────────────────┐      Redis
   + pgvector              │ ai-service (Python)    │   colas, caché,
        ▲                  │ LangGraph · Claude     │   sesiones, métricas
        └──────────────────┤ ai-mcp (herramientas)  │
     esquema ai_service    │ ollama (embeddings)    │
                           └────────────────────────┘

 Observabilidad: /metrics y exportadores → Prometheus → Grafana
                 logs JSON → Promtail → Loki → Grafana
```

| Servicio (local) | Función |
|---|---|
| `app` | PHP-FPM 8.4 con Laravel 13: API y panel. |
| `nginx` | Servidor web delante de `app`. |
| `horizon` | Workers de las colas `default`, `mail` y `ai`. |
| `scheduler` | Tareas programadas ([`routes/console.php`](../routes/console.php)): sincronización de buzones cada minuto, reconciliación con ai-service, retención nocturna. |
| `ai-results` | `php artisan ai:consume-results`: aplica los resultados de ai-service. |
| `ai-service` | Worker de IA (consume eventos) y API interna para el panel. |
| `ai-mcp` | Servidor MCP con las herramientas de datos (pedidos, facturas, citas, tickets). Solo red interna, con token. |
| `ollama` | Embeddings locales (`bge-m3`) para el RAG: los documentos no salen del servidor. |
| `postgres` | PostgreSQL 16 + pgvector. Crea también la BD de tests `app_testing`. |
| `redis` | Colas, caché, sesiones, streams y métricas. Con contraseña y AOF. |
| `vite` | Servidor de desarrollo del panel. |
| `greenmail` | Servidor IMAP/SMTP de pruebas (solo desarrollo y CI). |
| `prometheus`, `loki`, `promtail`, `grafana`, exportadores | Observabilidad ([observabilidad.md](observabilidad.md)). |

En producción se añaden Caddy (HTTPS), Alertmanager y el servicio de copias,
y desaparecen GreenMail y Vite ([despliegue.md](despliegue.md)).

## Integración con ai-service

```
Laravel                                 Redis Streams          ai-service
ingesta → filtros baratos ─► email.received.v1 ─────────────► clasificar → RAG → especialistas
                                                              (herramientas MCP) → redactar → decidir
ai:consume-results ◄──────── email.processed.v1 ◄──────────── recomendación + llamadas + herramientas
  → ai_requests (coste), ai_agent_runs, ai_tool_calls
  → AutoSendPolicy + ReplyContentGuard → envío o revisión humana
```

- **Contratos:** cada evento tiene un JSON Schema en
  [`contracts/events/`](../contracts/README.md), validado en los dos lados
  con los mismos ejemplos. Añadir un campo opcional no rompe la `v1`; quitar
  o renombrar exige `v2`.
- **Laravel tiene la última palabra:** ai-service *recomienda*
  (`auto_send`, `human_review`, `escalate`); Laravel aplica el modo de la
  empresa, las intenciones permitidas, los límites anti-bucles y la revisión
  del texto antes de enviar nada.
- **Costes:** ai-service envía los tokens de cada llamada y Laravel calcula
  el coste con la única tabla de precios ([`config/ai.php`](../config/ai.php)).
- **Entrega al menos una vez:** los dos lados son idempotentes (`event_id`,
  estados condicionales). Si ai-service no responde, `ai:reconcile-remote`
  republica y, tras 3 intentos, el email pasa a revisión humana.
- **Datos de negocio:** el servidor MCP los pide a Laravel (rutas
  `/internal`, con token) o al sistema de la empresa; ai-service nunca escribe
  en tablas de Laravel (tiene su propio esquema `ai_service`).

El diseño interno de ai-service (hexagonal, LangGraph, MCP, Kubernetes,
evaluación) está en su [README](../ai-service/README.md).

## Multi-tenant

**Tenant = empresa.** Todas comparten la misma base de datos y cada tabla con
datos de una empresa lleva `tenant_id`. Regla principal: **los datos de una
empresa nunca pueden ser vistos ni modificados por otra.**

### Recorrido de una petición

```
Authorization: Bearer <token> (o cookie de sesión del panel)
  ├─ auth:sanctum ... identifica al usuario (401)
  ├─ tenant ......... ResolveTenant: la empresa sale DEL USUARIO, nunca de la
  │                   petición; 403 si está desactivada; tenant_id en los logs
  ├─ route binding .. carga los modelos de la URL (ya filtrados por empresa)
  ├─ FormRequest .... autoriza (policy) y DESPUÉS valida
  ├─ Policy ......... ¿es de mi empresa? (si no, 404) ¿tengo permiso? (si no, 403)
  └─ Controller ..... fino: delega en un servicio y devuelve un API Resource
```

### Piezas ([`app/Tenancy/`](../app/Tenancy/))

| Pieza | Función |
|---|---|
| `TenantService` | La empresa en contexto durante una petición o un job (`current()`, `id()`, `runAs($tenant, fn)`). Registrado como `scoped`: se reinicia en cada petición y job. |
| Middleware `tenant` | Fija la empresa a partir del usuario autenticado, antes del *route model binding*. |
| `BelongsToTenant` + `TenantScope` | Filtran automáticamente las consultas por empresa y rellenan `tenant_id` al crear. **Fallan cerrado**: sin empresa en contexto lanzan `MissingTenantException`. |
| Policies | Empresa primero (un recurso ajeno responde 404, sin revelar que existe) y después permiso. |

`User` es la excepción: Sanctum lo carga antes de conocer la empresa, así que
se protege con `UserPolicy` y consultando siempre por `$tenant->users()`.

### Reglas para código nuevo

1. Toda tabla con datos de una empresa lleva `tenant_id` (FK a `tenants`) y su
   modelo usa `BelongsToTenant`. `tenant_id` nunca es asignable en masa.
2. `tenant_id` **nunca** se acepta del cliente: sale de `TenantService`.
3. Las rutas autenticadas van en el grupo `['auth:sanctum', 'tenant']` de
   [`routes/api/v1.php`](../routes/api/v1.php).
4. Los jobs reciben **ids**, no modelos, y trabajan dentro de
   `TenantService::runAs()`.
5. Una consulta global deliberada usa
   `withoutGlobalScope(TenantScope::class)` con un comentario que explique por
   qué.
6. Cada funcionalidad añade tests de aislamiento entre empresas.

Los tests de arquitectura ([`ArchitectureTest`](../tests/Feature/Security/ArchitectureTest.php))
hacen fallar el CI si un modelo con `tenant_id` no usa `BelongsToTenant` o
una ruta de la API queda fuera del grupo protegido.

### Roles y permisos

Catálogo **global** en código (`Role::CATALOG`, `Role::PERMISSIONS`,
`Permission::CATALOG`), sincronizado con la BD por
[`RolesAndPermissionsSeeder`](../database/seeders/RolesAndPermissionsSeeder.php)
(idempotente). Cada usuario tiene un único rol y cada permiso es una Gate
(`can:emails.review`, `$user->can(...)`).

| Rol | Puede |
|---|---|
| `owner` | Todo, incluidos otros propietarios, los datos de la empresa y la suscripción (`billing.manage`). |
| `admin` | Todo salvo gestionar propietarios, cambiar la empresa y la suscripción. |
| `agent` | Trabajo diario: ver y revisar emails (`emails.review`), consultar pedidos, documentación, buzones e integraciones sin poder cambiarlos. |

Solo un propietario gestiona a otros propietarios y nadie puede borrarse ni
cambiarse el rol a sí mismo: siempre queda un propietario. Para añadir un
permiso: constante en `Permission::CATALOG`, asignarlo en `Role::PERMISSIONS`
y ejecutar el seeder.

## Estructura del código

```
app/
├── Http/            Controladores finos (Api/V1), middleware, FormRequests y Resources
├── Tenancy/         TenantService, BelongsToTenant, alta desde la web (Signup/), primeros pasos
├── Mail/            Buzones: interfaz MailProvider, IMAP/SMTP, Microsoft Graph, Gmail, OAuth,
│                    credenciales cifradas, anti-SSRF, autodetección e ingesta (Ingestion/)
├── AI/              Integración con ai-service: eventos (Remote/), clasificación guardada,
│                    catálogo de herramientas y cálculo de costes
├── Automation/      EmailProcessor, política de envío automático, envío en el hilo,
│                    revisión humana (Review/)
├── Documents/       Documentación de cada empresa (el indexado lo hace ai-service)
├── ERP/             Datos de negocio: pedidos por CSV, API estándar, WooCommerce
├── Tools/           Herramientas activadas por empresa
├── Billing/         Planes, uso del mes, límites y Stripe
├── Security/        Auditoría, redacción de secretos, freno del gasto, revisión del texto, retención
├── Observability/   Catálogo de métricas, estado actual y observers
└── Models/ · Policies/ · Providers/ · Console/Commands/
config/              Configuración (ai, plans, mail_connections, retention, metrics…)
contracts/           Contratos compartidos con ai-service: eventos, herramientas, API estándar, SQL
resources/js/panel/  Panel (Vue 3 + TypeScript + Naive UI)
routes/              api/v1.php (API), web.php (panel), console.php (tareas programadas)
docker/              Configuración de cada servicio (nginx, php, postgres, prometheus, grafana…)
scripts/             Despliegue, rollback, copias y staging
tests/               Pest: Feature/ por módulo, Support/ (GreenMail), Fakes/
ai-service/          Microservicio de IA (Python): tests, evaluación y manifiestos de Kubernetes
```
