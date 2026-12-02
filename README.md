# AI Mail Automation Platform

[![CI](https://github.com/pedropancorbo14/AI-Mail-Automation-Platform/actions/workflows/tests.yml/badge.svg)](https://github.com/pedropancorbo14/AI-Mail-Automation-Platform/actions/workflows/tests.yml)

Plataforma SaaS **multi-tenant** que automatiza la atención al cliente por
email. Cada empresa conecta sus buzones; la plataforma clasifica cada correo
con IA, consulta la documentación y los sistemas de la empresa (pedidos,
facturas, citas, tickets) mediante herramientas controladas, redacta una
respuesta que cita sus fuentes y decide si **enviarla sola** o pasarla a una
**persona**. Todo queda auditado y medido.

No es un chatbot: es una capa de IA integrada con los sistemas reales de cada
empresa, en la que la IA propone y el backend decide.

```
Email → IMAP/Graph/Gmail → Laravel → Redis Streams → ai-service (Claude + RAG + MCP)
      → propuesta con fuentes y confianza → reglas de envío → respuesta en el hilo o revisión humana
      → auditoría, métricas y alertas
```

## Características

- **Correo de cualquier proveedor:** IMAP/SMTP, Microsoft 365 (Graph + OAuth)
  y Gmail (API + OAuth), con credenciales cifradas, autodetección de la
  configuración y respuestas en el mismo hilo.
- **IA con Claude** en un microservicio Python (LangGraph): clasificación con
  *structured outputs*, supervisor con especialistas, redactor agéntico y
  acciones que esperan la aprobación de una persona.
- **RAG local:** la documentación de cada empresa se indexa con embeddings
  `bge-m3` en Ollama y pgvector; los documentos no salen del servidor.
- **Herramientas por MCP** con datos solo del cliente que escribe:
  pedidos, facturas, citas y tickets desde un CSV, WooCommerce o el ERP de la
  empresa mediante una API estándar.
- **Humano en el bucle:** bandeja de revisión para aprobar, corregir,
  descartar o reescribir respuestas, con historial y métricas de calidad.
- **Seguridad por diseño:** aislamiento entre empresas que falla cerrado,
  auditoría inmutable, protección anti-SSRF y contra *prompt injection*,
  revisión determinista del texto antes de enviarlo, freno del gasto de IA,
  retención y derecho de supresión.
- **Observabilidad:** métricas de Prometheus, 8 dashboards de Grafana, logs
  en Loki y alertas probadas con `promtool`.
- **SaaS:** planes con límites, cobro con Stripe, alta desde la web y
  primeros pasos guiados.
- **Producción:** imágenes versionadas, HTTPS con Caddy, copias verificadas,
  despliegue con vuelta atrás automática y staging completo en el CI.

## Arquitectura

Monolito modular en **Laravel** (dueño de los datos, el panel, los estados y
el envío) y un **microservicio de IA en Python**, [`ai-service`](ai-service/README.md),
que hace toda la IA. Se comunican por eventos versionados en Redis Streams,
con contratos JSON Schema validados en los dos lados.

```
              Panel (Vue) · API REST · Integraciones
                              │
 ┌─────────────────────── Laravel 13 ────────────────────────┐
 │ API y panel · ingesta de buzones · estados · reglas de     │
 │ envío · auditoría · planes · métricas                      │
 └───────┬───────────────────┬────────────────────────┬──────┘
         │                   │ email.received.v1       │
    PostgreSQL               ▼        ▲ email.processed.v1   Redis
    + pgvector     ┌──────────────────┴──────┐        (colas, streams)
                   │ ai-service (Python)     │
                   │ LangGraph · Claude      │──► ai-mcp (herramientas)
                   │ RAG (bge-m3 en Ollama)  │──► ERP / WooCommerce / CSV
                   └─────────────────────────┘
```

Decisiones clave:

- **La IA recomienda, Laravel decide.** Ninguna respuesta sale sin pasar por
  el modo de la empresa, las intenciones permitidas, los límites anti-bucles
  y una revisión determinista del texto.
- **La IA nunca toca la base de datos:** solo herramientas de lectura con la
  empresa y el cliente fijados por el backend; las acciones que escriben
  esperan la aprobación de una persona.
- **Una sola tabla de precios:** ai-service informa de los tokens y Laravel
  calcula el coste, aplica el presupuesto de cada empresa y lo muestra en
  Grafana (nunca a las empresas cliente).

Más detalle en [docs/arquitectura.md](docs/arquitectura.md).

## Stack

| Área | Tecnología |
|---|---|
| Backend | PHP 8.4, Laravel 13, Horizon, Sanctum, Pest |
| IA | Python 3.12, LangGraph, Claude (Anthropic), MCP, Ollama (`bge-m3`), pytest, mypy |
| Datos | PostgreSQL 16 + pgvector, Redis (colas, caché, Streams) |
| Panel | Vue 3, TypeScript, Naive UI, Pinia, Vite, Vitest |
| Observabilidad | Prometheus, Grafana, Loki, Alertmanager |
| Infraestructura | Docker Compose, Caddy, Kubernetes (Kustomize) para ai-service, GitHub Actions |

## Puesta en marcha

Requisitos: Docker y Docker Compose v2. No hace falta PHP, Node ni Python en
la máquina.

```bash
git clone https://github.com/pedropancorbo14/AI-Mail-Automation-Platform.git
cd AI-Mail-Automation-Platform

cp .env.docker.example .env                                  # 1. valores de desarrollo
docker compose up -d --build                                 # 2. todos los servicios
docker compose exec app composer install                     # 3. dependencias PHP
docker compose exec app php artisan key:generate             # 4. clave de la aplicación…
docker compose up -d                                         #    …y recrear para que la reciban
docker compose exec app php artisan migrate --seed           # 5. tablas y usuario de prueba
docker compose exec ollama ollama pull bge-m3                # 6. modelo de embeddings (~1,2 GB)
```

Opcional: documentación de ejemplo para el RAG
(`php artisan db:seed --class=KnowledgeBaseSeeder`) y una empresa con citas
(`--class=ClinicDemoSeeder`). Mientras faltan `vendor/` y `APP_KEY` es normal
ver `horizon` reiniciándose.

| Servicio | URL | Acceso |
|---|---|---|
| Panel | http://localhost:8080 | `test@example.com` / `password` |
| API | http://localhost:8080/api/v1 | token Bearer ([API](docs/api.md)) |
| Horizon | http://localhost:8080/horizon | libre en local |
| Grafana | http://localhost:3000 | `admin` / `admin` |
| Prometheus | http://localhost:9090 | — |
| PostgreSQL | `127.0.0.1:5433`, BD `app` | `app` / `secret` |
| GreenMail (correo de pruebas) | IMAP `127.0.0.1:3143` · SMTP `127.0.0.1:3025` | `soporte@demo.test` / `secret` |

Comprobación rápida:

```bash
curl http://localhost:8080/api/v1/health
docker compose exec app php artisan test
```

Todos los puertos escuchan solo en `127.0.0.1`.

## Configuración de la IA

`ai-service` necesita una clave de Anthropic para arrancar. Sin ella, se
puede trabajar con la **IA simulada** (`AI_SERVICE_LLM_PROVIDER=simulated`):
reglas por palabras clave que recorren el mismo grafo y las mismas
herramientas, sin coste. Para usar Claude:

```bash
# .env
ANTHROPIC_API_KEY=sk-ant-...
AI_SERVICE_LLM_PROVIDER=anthropic
```

y `docker compose up -d ai-service`. Por defecto se clasifica con
`claude-haiku-5-5` y se redacta con `claude-sonnet-5-5`: en la
[evaluación](ai-service/README.md#evaluación-de-la-ia-fase-15) con 52 casos
esta combinación no produjo ningún envío inseguro ni fuga de datos, a unos
0,015 $ por email.

Para ver el flujo completo:

1. En el panel, **Buzones → Añadir buzón IMAP** con la cuenta de GreenMail:
   `soporte@demo.test` / `secret`, servidor `greenmail`, IMAP 3143 y SMTP 3025
   sin cifrado.
2. Pon la empresa en modo automático: `php artisan ai:automation 1 --mode=auto`.
3. Envía un correo a `soporte@demo.test` (SMTP `127.0.0.1:3025`), por ejemplo
   "¿Hacéis envíos a Canarias?". En menos de un minuto se responde solo o
   aparece en la bandeja de **Revisión** con el motivo.

## Calidad

- **Tests:** ~950 de Pest (Laravel), ~400 de pytest (ai-service) y Vitest
  para el panel, contra PostgreSQL, Redis y GreenMail reales; las APIs
  externas se simulan y ningún test sale a internet.
- **Evaluación de la IA:** 52 correos con resultado esperado (incluidos
  intentos de manipulación y de obtener datos de otro cliente), con informe de
  seguridad y calidad y comparación de modelos.
- **Tests de arquitectura:** aislamiento entre empresas, rutas protegidas,
  capas hexagonales de ai-service (import-linter) y dependencias prohibidas.
- **CI:** tests, tipos, auditoría de dependencias, alertas, dashboards, un
  despliegue de ai-service en Kubernetes (kind) y el stack de producción
  completo con HTTPS, copias y rollback, en cada push.

Detalle en [docs/desarrollo.md](docs/desarrollo.md).

## Despliegue

`docker-compose.prod.yml` levanta el stack de producción con las imágenes
versionadas, Caddy como única entrada (HTTPS automático), secretos
obligatorios, copias diarias verificadas y avisos por email o Telegram.

```bash
scripts/init-env.sh plataforma.example.com   # .env.production con secretos aleatorios
scripts/deploy.sh                            # construir, comprobar, copiar, migrar, arrancar y verificar
scripts/rollback.sh                          # volver a la versión anterior
scripts/staging-test.sh                      # todo lo anterior en https://localhost, de principio a fin
```

Guía completa en [docs/despliegue.md](docs/despliegue.md).

## Documentación

| Documento | Contenido |
|---|---|
| [Arquitectura](docs/arquitectura.md) | Componentes, integración con ai-service, multi-tenant, roles y estructura del código |
| [Correo](docs/correo.md) | Proveedores, OAuth, ingesta, duplicados y errores |
| [IA](docs/ia.md) | Configuración, clasificación, agente, herramientas y RAG |
| [Integraciones](docs/integraciones.md) | Pedidos, facturas y citas: API estándar, WooCommerce y CSV |
| [Automatización y revisión humana](docs/automatizacion.md) | Recorrido de un email, modos, reglas de envío y bandeja de revisión |
| [Panel](docs/panel.md) | Secciones, permisos y seguridad del panel |
| [Seguridad](docs/seguridad.md) | Amenazas y protecciones, auditoría, retención, prueba de ataques |
| [Observabilidad](docs/observabilidad.md) | Métricas, dashboards, logs y alertas |
| [API](docs/api.md) | Endpoints, autenticación y errores |
| [SaaS](docs/saas.md) | Planes, límites, Stripe y alta desde la web |
| [Despliegue](docs/despliegue.md) | Staging, producción, copias, avisos y rollback |
| [Desarrollo](docs/desarrollo.md) | Comandos, actualizar un entorno, tests, CI y problemas frecuentes |
| [ai-service](ai-service/README.md) | Diseño del microservicio, contratos, evaluación y Kubernetes |
| [Contratos](contracts/README.md) | Eventos, herramientas y API estándar compartidos |
| [Guía para empresas](docs/guia-empresas.md) | Manual de uso para las empresas cliente |
| [Historial](docs/historial.md) | Especificación inicial y diario de desarrollo fase a fase |

## Estado

Las 17 fases del plan están implementadas y probadas en local y en el CI,
incluido el microservicio de IA. Queda pendiente el despliegue en un servidor
real (VPS y dominio) y probar con cuentas reales de Microsoft, Google y Stripe.
