# Operación: eventos, procesos y configuración

## Procesos

| Comando | Contenedor | Función |
|---|---|---|
| `ai-service-worker` | `ai-service` | Consumidores de eventos y app HTTP de operación en el mismo proceso asyncio. |
| `ai-service-mcp` | `ai-mcp` | Servidor MCP con las herramientas de datos ([datos.md](datos.md)). |
| `ai-service-http` | — | Solo la app HTTP (desarrollo, `/debug/process`). |
| `ai-service-tool` | — | Ejecutar una herramienta MCP a mano. |
| `ai-service-eval` | — | Evaluación de la IA ([evaluacion.md](evaluacion.md)). |

El worker arranca un consumidor por stream: `email.received.v1`,
`email.review_resumed.v1` (reanudaciones) y `document.uploaded.v1` /
`document.deleted.v1` (indexado). Consumidores y app HTTP van juntos porque
las métricas importantes son del consumidor: un contenedor, un proceso, una
réplica.

## Redis Streams

```mermaid
sequenceDiagram
    participant L as Laravel
    participant R as Redis
    participant W as ai-service-worker
    L->>R: XADD email.received.v1 {event_id, event_type, payload}
    W->>R: XAUTOCLAIM (abandonados) + XREADGROUP ai-service >
    W->>W: grafo
    W->>R: XADD email.processed.v1
    W->>R: SET aiservice:processed:<event_id> (24 h)
    W->>R: XACK + XDEL
    L->>R: XREADGROUP laravel (ai:consume-results)
```

| Situación | Qué hace el consumidor |
|---|---|
| Procesado o fallo definitivo publicado | `XACK` + `XDEL` (el cuerpo del email es dato personal: no se queda en Redis) y marca el `event_id` como procesado. |
| Entrega repetida del mismo `event_id` | La confirma **sin volver a pagar** al modelo. |
| No cumple el contrato | A `<stream>.dlq` con el motivo. |
| Error temporal (red, 429, 529, *timeout*) | No confirma: pasado `claim_idle_ms`, otra réplica lo reclama con `XAUTOCLAIM`. Esa espera hace de *backoff*. |
| Error temporal en la última entrega (`max_deliveries`) | Publica `email.processing_failed.v1` y confirma. |
| Reanudación de otra empresa, email o acción | Cola de errores, log crítico y alerta. |

- **Consumer group** creado desde el principio del stream (`id=0`): lo
  publicado antes de arrancar también se procesa. Cada réplica es un
  consumidor (su nombre es el hostname o el pod); el mantenimiento borra los
  consumidores sin pendientes que llevan más de 1 h sin leer.
- **Concurrencia:** hasta `AI_SERVICE_CONCURRENCY` emails a la vez por
  réplica. Escalar es añadir réplicas.
- **Retención:** `XTRIM MINID` exacto cada minuto (7 días) y `MAXLEN ~` en los
  streams que publica. El mismo mantenimiento purga los checkpoints caducados.
- **Parada limpia:** con SIGTERM deja de leer, termina lo que tiene en curso y
  cierra la app HTTP.
- El timeout de socket de redis-py debe superar el `BLOCK` de `XREADGROUP`
  (si no, corta las lecturas bloqueantes); el worker lo ajusta y hay un test
  de regresión.

## API HTTP

FastAPI **no procesa emails** (el trabajo entra por eventos, con reintentos y
sin acoplar Laravel a la latencia del modelo): sirve para operar el servicio y
para lo que el panel necesita al momento.

| Ruta | Uso |
|---|---|
| `GET /health` | *Liveness*: el proceso responde. |
| `GET /ready` | *Readiness*: Redis, latido de los consumidores (< 60 s) y checkpoints. |
| `GET /metrics` | Métricas de Prometheus. |
| `POST /internal/v1/knowledge/search` | API interna: búsqueda en la documentación de una empresa (panel y `kb:search`). |
| `GET /internal/v1/tools?tenant_id=` | API interna: catálogo de herramientas y si tienen datos para la empresa (`null` si el servidor MCP no responde). |
| `POST /debug/process` | Procesa un email de prueba con el modelo real, sin eventos. Solo con `AI_SERVICE_DEBUG_ENDPOINTS=true` y nunca en producción. |
| `GET /docs` | OpenAPI (no en producción). |

La API interna solo existe con `AI_SERVICE_INTERNAL_TOKEN` (comparado en
tiempo constante) y solo es accesible desde la red interna. La empresa la
indica Laravel, que ya autenticó a la persona; la llamada de embeddings de
cada búsqueda vuelve en la respuesta para que Laravel registre su coste.

## Imagen

`Dockerfile` multi-stage: la etapa *builder* instala uv y las dependencias
exactas de `uv.lock` (capa cacheada aparte del código); la de *runtime* solo
lleva Python y el entorno virtual, con un usuario sin privilegios (uid 10001)
y `HEALTHCHECK` sobre `/health`. En Docker Compose corre con el sistema de
archivos de solo lectura, sin capacidades y `no-new-privileges`, con 60 s para
terminar los emails en curso. `ai-mcp` usa la misma imagen.

## Observabilidad

- **Logs** en JSON a stdout: `timestamp` (UTC), `level` en mayúsculas (como
  Laravel), `logger`, `service`, `message`; durante un email, todas las líneas
  llevan `trace_id`, `tenant_id` y `email_id`. Seguir un email en Loki:
  `{service="ai-service"} | json | trace_id="…"`.
- **Métricas** (prefijo `aiservice_`): `events_total`,
  `event_processing_seconds`, `decisions_total{decision,category,mode}`,
  `llm_calls_total`, `llm_tokens_total`, `llm_call_seconds`, `stream_pending`,
  `stream_lag` y `consumer_heartbeat_timestamp_seconds`. Prometheus descubre
  cada réplica por DNS.
- **Dashboard** "AI Mail · ai-service" en Grafana y **alertas** del grupo
  `ai-service` (`ServicioIANoResponde`, `ConsumidorIAParado`,
  `ColaIAAtascada`, `EmailsIAFallidos`, `ResultadoIAEmpresaIncorrecta`,
  `ReanudacionIARechazada`, `ResultadosIAEnColaDeErrores`), probadas con
  `promtool` ([docker/prometheus/](../../docker/prometheus/)).

## Configuración

Variables con prefijo `AI_SERVICE_` (o un `.env` en esta carpeta); el servidor
MCP usa `AI_SERVICE_MCP_`. Un valor no válido hace fallar el arranque. Fuente:
[`config.py`](../src/ai_service/config.py) y
[`mcp_server/config.py`](../src/ai_service/mcp_server/config.py).

| Variable | Por defecto | Uso |
|---|---|---|
| **General** | | |
| `AI_SERVICE_ENVIRONMENT` | `local` | `local`, `testing` o `production`. |
| `AI_SERVICE_LOG_LEVEL` | `INFO` | Nivel de log. |
| `AI_SERVICE_HTTP_HOST` / `_HTTP_PORT` | `0.0.0.0` / `8000` | App HTTP. |
| `AI_SERVICE_DEBUG_ENDPOINTS` | `false` | Activa `/debug/process`. |
| `AI_SERVICE_INTERNAL_TOKEN` | — | Token de la API interna (sin él, no existe). |
| **Modelo** | | |
| `AI_SERVICE_LLM_PROVIDER` | `anthropic` | `anthropic` o `simulated` (solo local/testing). |
| `AI_SERVICE_ANTHROPIC_API_KEY` | — | Clave de Anthropic; sin ella el worker no arranca. |
| `AI_SERVICE_ANTHROPIC_MODEL` | `claude-sonnet-5-5` | Modelo por defecto. |
| `AI_SERVICE_ANTHROPIC_CLASSIFY_MODEL` / `_DRAFT_MODEL` | — | Un modelo por paso (el compose clasifica con `claude-haiku-5-5`). |
| `AI_SERVICE_ANTHROPIC_FALLBACKS` | `true` | Fallbacks de servidor ante rechazos. |
| `AI_SERVICE_CLASSIFY_EFFORT` / `_DRAFT_EFFORT` | `low` / `medium` | `effort` de cada operación. |
| `AI_SERVICE_CLASSIFY_MAX_TOKENS` / `_DRAFT_MAX_TOKENS` | `4096` / `8000` | Incluyen el razonamiento. |
| `AI_SERVICE_LLM_TIMEOUT_SECONDS` / `_LLM_MAX_RETRIES` | `60` / `2` | *Timeout* y reintentos del SDK. |
| `AI_SERVICE_MAX_BODY_CHARS` | `20000` | Recorte del cuerpo del email. |
| **Decisión y límites** | | |
| `AI_SERVICE_MIN_CONFIDENCE` | `0.80` | Confianza mínima de la respuesta para recomendar `auto_send`. |
| `AI_SERVICE_MIN_CLASSIFICATION_CONFIDENCE` | `0.75` | Confianza mínima de la clasificación. |
| `AI_SERVICE_AGENT_TIMEOUT_SECONDS` | `240` | Tope del grafo entero. |
| `AI_SERVICE_MAX_TOKENS_PER_EMAIL` | `60000` | Presupuesto de tokens por email. |
| `AI_SERVICE_MAX_GRAPH_STEPS` | `15` | Pasos máximos del grafo. |
| `AI_SERVICE_MAX_TOOL_CALLS` | `5` | Consultas del plan por especialista. |
| `AI_SERVICE_MAX_MODEL_TOOL_ROUNDS` / `_MAX_MODEL_TOOL_CALLS` | `2` / `3` | Rondas y consultas que puede pedir el redactor (`0` rondas = sin herramientas). |
| **Datos y RAG** | | |
| `AI_SERVICE_DATABASE_URL` | — | PostgreSQL (rol `ai_service_checkpoints`) para los fragmentos; sin URL, sin RAG ni indexado. |
| `AI_SERVICE_OLLAMA_URL` / `_EMBEDDING_MODEL` | `http://ollama:11434` / `bge-m3` | Embeddings. |
| `AI_SERVICE_RAG_LIMIT` / `_RAG_MIN_SIMILARITY` | `5` / `0.45` | Resultados de la búsqueda. |
| `AI_SERVICE_LARAVEL_URL` | `http://nginx` | Laravel, para descargar los documentos. |
| `AI_SERVICE_DOCUMENT_MAX_MB` | `20` | Tamaño máximo de un documento. |
| `AI_SERVICE_CHUNK_MAX_CHARS` / `_CHUNK_OVERLAP_CHARS` | `2000` / `200` | Troceado. |
| `AI_SERVICE_MCP_URL` / `_MCP_TOKEN` | — | Servidor MCP; sin URL, el agente no consulta los sistemas de la empresa. |
| `AI_SERVICE_MCP_TIMEOUT_SECONDS` | `10` | Tope de cada herramienta. |
| **Checkpoints** | | |
| `AI_SERVICE_CHECKPOINT_DATABASE_URL` | — | PostgreSQL para las pausas; sin URL, el agente no propone acciones. |
| `AI_SERVICE_CHECKPOINT_TTL_HOURS` | `336` | Caducidad de una acción que nadie decide. |
| **Eventos** | | |
| `AI_SERVICE_REDIS_URL` | `redis://localhost:6379/3` | Redis (BD propia, sin prefijo de Laravel). |
| `AI_SERVICE_STREAM_PREFIX` | — | Prefijo de los streams. |
| `AI_SERVICE_CONSUMER_GROUP` / `_CONSUMER_NAME` | `ai-service` / hostname | Grupo y consumidor. |
| `AI_SERVICE_CONCURRENCY` | `4` | Emails en paralelo por réplica. |
| `AI_SERVICE_CLAIM_IDLE_MS` | `300000` | Cuándo se reclama un mensaje abandonado. |
| `AI_SERVICE_MAX_DELIVERIES` | `3` | Entregas antes de darlo por fallido. |
| `AI_SERVICE_STREAM_RETENTION_HOURS` | `168` | Retención en los streams. |
| **Servidor MCP** | | |
| `AI_SERVICE_MCP_TOKEN` | — | Token que exige el servidor (obligatorio). |
| `AI_SERVICE_MCP_PORT` | `8100` | Puerto. |
| `AI_SERVICE_MCP_LARAVEL_URL` / `_LARAVEL_TOKEN` | — | Laravel, para saber qué tiene conectado cada empresa (`AI_SERVICE_DATA_TOKEN` en Laravel). |
| `AI_SERVICE_MCP_INTEGRATIONS_CACHE_SECONDS` | `60` | Caché de esa configuración. |
| `AI_SERVICE_MCP_ALLOW_PRIVATE_HOSTS` | `false` | Hosts privados en las integraciones (solo con `AI_SERVICE_ENVIRONMENT=local`). |
| `AI_SERVICE_MCP_DEMO_TENANTS` | `{"1": "empresa-demo"}` | Empresas de demostración cuando no hay Laravel. |
