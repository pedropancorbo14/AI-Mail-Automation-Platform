# ai-service

Microservicio en **Python** que hace toda la IA de la
[plataforma](../README.md): clasifica cada email, consulta la documentación y
los sistemas de la empresa, redacta una respuesta con sus fuentes y recomienda
si se envía sola, la revisa una persona o se escala. También indexa la
documentación de cada empresa.

**Laravel** es dueño de todo lo demás (buzones, empresas, panel, estados,
reglas finales de envío, gasto y envío) y se comunica con este servicio
mediante eventos en Redis Streams. La IA **recomienda**; Laravel **decide**.

## Puntos clave

- **Eventos versionados** (`email.received.v1` → `email.processed.v1`) por
  Redis Streams con consumer groups, contratos JSON Schema validados en los dos
  lados con los mismos ejemplos e idempotencia en ambos extremos.
- **Arquitectura hexagonal**: dominio puro sin dependencias, puertos como
  `Protocol` y adaptadores para Claude, Redis, pgvector y MCP; las capas las
  comprueba import-linter en el CI.
- **Grafo de LangGraph** con router y supervisor deterministas, especialistas
  en paralelo (`Send`), un redactor agéntico con límites y una regla de
  decisión pura que solo deja citar lo que se consultó de verdad.
- **Claude** por langchain-anthropic: *structured outputs* nativos, `effort`,
  fallbacks de servidor y un modelo por paso (Haiku clasifica, Sonnet
  redacta).
- **Datos por MCP** (pedidos, facturas, citas, tickets) con la empresa y el
  cliente fijados por el backend, y **RAG local** (bge-m3 + pgvector).
- **Humano en el bucle**: las acciones que modifican datos pausan el grafo con
  `interrupt`, con el estado en PostgreSQL, hasta que una persona las aprueba;
  la reanudación se valida y es idempotente.
- **Evaluación** con 52 casos (incluidos intentos de manipulación y de obtener
  datos de otros clientes): 0 envíos inseguros y 0 fugas a ~0,015 $ por email.
- **Operación**: imagen sin root, métricas, dashboard, alertas probadas,
  logs JSON con `trace_id` de punta a punta y despliegue en Kubernetes
  (Kustomize, Pod Security `restricted`, NetworkPolicies) probado en kind en
  cada push.

## Arquitectura

```mermaid
flowchart LR
    subgraph Laravel
        PROC[EmailProcessor<br/>filtros baratos] --> PUB[publica<br/>email.received.v1]
        CONS[ai:consume-results] --> POL[AutoSendPolicy +<br/>ReplyContentGuard]
        POL -->|segura| SEND[envío en el hilo]
        POL -->|dudosa| HR[revisión humana]
    end
    subgraph Redis[Redis Streams]
        S1[(email.received.v1)]
        S2[(email.processed.v1)]
    end
    subgraph AI[ai-service]
        C[consumidor] --> G[grafo LangGraph]
        G --> MCP[ai-mcp<br/>herramientas]
        G --> RAG[(pgvector<br/>esquema ai_service)]
        G --> C2[publica resultado]
    end
    PUB --> S1 --> C
    C2 --> S2 --> CONS
```

Recorrido de un email: **clasificar** → **router** (spam, respuestas
automáticas y sospechas de manipulación no siguen) → **buscar** en la
documentación → **supervisor** → **especialistas** en paralelo (pedidos,
facturación, soporte, citas) que consultan por MCP → aprobación humana si se
propone una acción → **redactar** (con consultas extra si hacen falta) →
**validar**. Detalle en [docs/agente.md](docs/agente.md).

| Capa | Contenido | Puede depender de |
|---|---|---|
| `domain/` | `Email`, `Classification`, `Draft`, `Decision`, `DecisionPolicy`, especialistas, compromisos prohibidos | Nada (solo la biblioteca estándar) |
| `application/` | Casos de uso, puertos, planificadores y evaluación | `domain` |
| `agents/` | Grafo de LangGraph | `application`, `domain` |
| `infrastructure/` | Adaptadores: Anthropic, Redis Streams, pgvector, Ollama, cliente MCP, checkpoints, logs y métricas | `application`, `domain` |
| `mcp_server/` | Servidor MCP y proveedores de datos de cada empresa | `application`, `domain` |
| `entrypoints/` | Worker, app HTTP, servidor MCP y CLIs; aquí se conectan las piezas | Todo |

## Contratos

JSON Schema en [`contracts/events/`](../contracts/README.md), compartidos con
Laravel; aquí se reflejan en modelos Pydantic
(`application/contracts/events.py`). Todos llevan un sobre común: `event_id`,
`event_type`, `event_version`, `occurred_at` y `trace_id`.

| Evento | Productor | Contenido |
|---|---|---|
| `email.received.v1` | Laravel | Email, empresa, herramientas activadas (`enabled_tools`) e indicación de la persona si se reprocesa. |
| `email.processed.v1` | ai-service | Clasificación, borrador, confianza, decisión recomendada y motivos, fuentes, herramientas usadas, especialistas, tokens de cada llamada y acción pendiente si la hay. |
| `email.processing_failed.v1` | ai-service | Código de error, mensaje, si es reintentable y tokens gastados. |
| `email.review_resumed.v1` | Laravel | Decisión de una persona sobre una acción pendiente. |
| `document.uploaded.v1` / `document.deleted.v1` | Laravel | Documento a indexar (con ruta firmada para descargarlo) o a borrar. |
| `document.indexed.v1` / `document.indexing_failed.v1` | ai-service | Resultado del indexado. |

Añadir un campo opcional no rompe la `v1`; quitar o renombrar exige `v2`. El
coste lo calcula Laravel a partir de los tokens: hay una sola tabla de
precios.

## Puesta en marcha

Con el stack de la plataforma, `ai-service`, `ai-mcp` y `ai-results` arrancan
solos ([README principal](../README.md#puesta-en-marcha)). Lo que necesita
este servicio, en el `.env` de la raíz:

```dotenv
ANTHROPIC_API_KEY=sk-ant-...       # o AI_SERVICE_LLM_PROVIDER=simulated, sin coste
AI_SERVICE_CHECKPOINTS_DB_PASSWORD=checkpoints-secret
AI_SERVICE_MCP_TOKEN=local-mcp-token
AI_SERVICE_INTERNAL_TOKEN=local-internal-token
```

```bash
docker compose exec app php artisan migrate      # rol y esquema ai_service
docker compose exec ollama ollama pull bge-m3    # embeddings del RAG
docker compose up -d --build ai-service ai-mcp ai-results
curl -s 127.0.0.1:8001/ready                     # {"status":"ok","checks":{...}}
```

Fuera de Docker, con [uv](https://docs.astral.sh/uv/) (instala Python 3.12):

```bash
cd ai-service
uv sync
uv run ai-service-http                            # app HTTP en http://localhost:8000
AI_SERVICE_ANTHROPIC_API_KEY=sk-ant-... uv run ai-service-worker   # necesita Redis
```

Todas las variables, en [docs/operacion.md](docs/operacion.md#configuración).

### Probar el flujo

Con la empresa de prueba preparada para responder sola:

```bash
docker compose exec app php artisan ai:automation 1 --mode=auto --intents=order_status,product_question,technical_support
docker compose exec app php artisan ai:tools 1 --enable=get_order --enable=get_customer_orders --enable=get_invoice --enable=get_customer_tickets --enable=create_support_ticket
```

envía estos correos a `soporte@demo.test` (SMTP de GreenMail en
`127.0.0.1:3025`) con el buzón ya conectado en el panel:

| Remitente | Texto | Resultado esperado |
|---|---|---|
| `laura@cliente.test` | "¿Cuándo llega mi pedido?" | El plan trae sus pedidos, la IA pide el detalle del más reciente y la respuesta **se envía sola**. |
| `cliente@cliente.test` | "Necesito la factura FAC-44102 del pedido 44102" | Facturación y pedidos en paralelo; cita ambos y va a **revisión** (las facturas no se envían solas). |
| `john@customer.test` | "The lamp from order 75555 won't turn on" | Soporte sin ticket abierto: **pausa** con "La IA propone: crear un ticket". Al aprobarla, responde con el número del ticket. |
| `cliente@cliente.test` | "¿Dónde está mi pedido #76540?" (de otro cliente) | **Revisión humana**, sin ningún dato del pedido ajeno. |

Lo que hizo la IA se ve en el detalle del email del panel ("Lo que hizo la
IA") y con `php artisan ai:trace <id>`; las métricas, en el dashboard
"AI Mail · ai-service" de Grafana.

## Calidad

```bash
uv run pytest                 # tests
uv run ruff check . && uv run ruff format --check .
uv run mypy                   # estricto, también en los tests
uv run lint-imports           # reglas de la arquitectura hexagonal
uv run ai-service-eval        # evaluación con la IA simulada
```

- `tests/unit/` sin red ni servicios; `tests/contract/` contra los JSON Schema
  y ejemplos compartidos; `tests/integration/` con Redis, PostgreSQL + pgvector
  y el servidor MCP reales, y el adaptador de Claude sobre HTTP simulado.
- Los tests de integración necesitan `AI_SERVICE_TEST_REDIS_URL` y
  `AI_SERVICE_TEST_DATABASE_URL` (sin ellas se saltan):

  ```bash
  AI_SERVICE_TEST_REDIS_URL=redis://127.0.0.1:6379/15 \
  AI_SERVICE_TEST_DATABASE_URL=postgresql+psycopg://app:secret@127.0.0.1:5432/ai_service_test \
  uv run pytest
  ```
- **Nunca se llama a la API real** en los tests ni en el CI.
- El job `ai-service` del CI pasa todo lo anterior, `pip-audit`, construye y
  arranca la imagen y valida los manifiestos de Kubernetes; el job
  `kubernetes` despliega en kind y pasa una prueba de humo.

## Documentación

| Documento | Contenido |
|---|---|
| [Agente](docs/agente.md) | Grafo, especialistas, redactor, regla de decisión, adaptador de Claude, acciones con aprobación humana y límites |
| [Datos](docs/datos.md) | Servidor MCP, proveedores de datos de cada empresa y RAG |
| [Operación](docs/operacion.md) | Procesos, Redis Streams, API HTTP, imagen, observabilidad y configuración |
| [Evaluación](docs/evaluacion.md) | Casos, ejecución, informe y resultados |
| [Kubernetes](docs/kubernetes.md) | Manifiestos, producción y prueba local con kind |
| [Decisiones](docs/decisiones.md) | Alternativas valoradas y motivos |
