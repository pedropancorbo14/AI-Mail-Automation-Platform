# IA: clasificación, agente, herramientas y documentación

Toda la IA vive en el microservicio [`ai-service/`](../ai-service/README.md)
(Python, LangGraph, MCP). **Laravel no llama a ningún modelo ni calcula
embeddings** (un test de arquitectura lo impide): publica cada email como
evento, aplica el resultado con sus propias reglas y registra cada llamada con
su coste. El flujo entre ambos está en [arquitectura.md](arquitectura.md#integración-con-ai-service).

## Configuración

`ai-service`, `ai-mcp` y `ai-results` arrancan con el resto del stack. Solo
falta la clave de Anthropic, que únicamente recibe el contenedor `ai-service`:

1. Crea una API key en [platform.claude.com](https://platform.claude.com) y
   añade saldo.
2. Ponla en `.env` (`ANTHROPIC_API_KEY=…`) y aplica el cambio:
   `docker compose up -d ai-service`.
3. Prueba con un email ya guardado:
   `php artisan ai:process <id> --now --reprocess` y `php artisan ai:trace <id>`.

Para desarrollar **sin coste**, `AI_SERVICE_LLM_PROVIDER=simulated` activa una
IA de reglas por palabras clave que recorre el mismo grafo y las mismas
herramientas (prohibida fuera de `local`).

| Variable | Uso |
|---|---|
| `ANTHROPIC_API_KEY` | Clave de la API (solo `ai-service`). |
| `ANTHROPIC_MODEL` | Modelo por defecto: `claude-sonnet-5-5`. |
| `ANTHROPIC_CLASSIFY_MODEL` / `ANTHROPIC_DRAFT_MODEL` | Un modelo por paso: clasificar con `claude-haiku-5-5` (por defecto) y redactar con `ANTHROPIC_MODEL` si se deja vacío. |
| `AI_SERVICE_LLM_PROVIDER` | `anthropic` o `simulated`. |
| `AI_PROCESS_ON_INGEST` | Procesar cada email al guardarlo (por defecto, sí). |
| `AI_CLASSIFICATION_MAX_BODY_CHARS` | Caracteres del cuerpo enviados (20 000); si se recorta, el evento lo indica y la respuesta va a revisión. |
| `AI_SERVICE_INTERNAL_TOKEN` | Token de la API interna de ai-service (búsqueda del panel, disponibilidad de herramientas). |
| `AI_SERVICE_CHECKPOINTS_DB_PASSWORD` | Rol de PostgreSQL de ai-service, limitado a su esquema `ai_service`. |

La elección de modelos sale de la [evaluación](../ai-service/README.md#evaluación-de-la-ia-fase-15):
Haiku clasificando y Sonnet redactando igualaron la seguridad de Opus
(0 envíos inseguros y 0 fugas de datos en 52 casos) a unos **0,015 $ por
email**. Los informes están en [`ai-service/evals/reports/`](../ai-service/evals/reports/).

## Qué hace con cada email

1. **Clasifica**: intención (15: pedido, devolución, cancelación, factura,
   cobro, producto, soporte técnico, queja, ventas, cambio de cuenta, cita,
   opinión, respuesta automática, spam, otros), confianza, idioma, resumen,
   urgencia, tono, datos extraídos (pedidos, facturas) y sospecha de *prompt
   injection*.
2. **Consulta**: un supervisor determinista reparte el email entre
   especialistas (pedidos, facturación, soporte, citas) que consultan sus
   herramientas en paralelo, y busca en la documentación de la empresa.
3. **Redacta** una propuesta que cita sus fuentes; el redactor puede pedir
   consultas adicionales de solo lectura, con límites de rondas y llamadas.
4. **Recomienda**: pide una persona si la confianza es baja (< 0,80), hay
   sospecha de *injection*, una amenaza legal, una cita a algo que no
   consultó, una consulta fallida, una acción pendiente o el email se recortó.

Si propone una **acción que modifica datos** (abrir un ticket), el grafo queda
en pausa hasta que una persona la apruebe o la rechace en el panel. Una
persona también puede **reprocesar con una indicación** para la IA. El resto
del recorrido (reglas, envío, revisión) está en [automatizacion.md](automatizacion.md).

```bash
docker compose exec app php artisan ai:trace 12   # pasos, herramientas, propuesta y coste de un email
```

## Herramientas

La IA **nunca accede a los datos por su cuenta**: pide una herramienta y el
backend decide si la ejecuta. Las sirve el servidor MCP (`ai-mcp`) y el
catálogo es único para Laravel y ai-service:
[`contracts/tools/catalog.json`](../contracts/tools/catalog.json).

| Herramienta | Función |
|---|---|
| `search_company_documents` | Busca en la documentación de la empresa (activada por defecto). |
| `get_customer` | Ficha del cliente que escribe. |
| `get_order` / `get_customer_orders` | Un pedido del cliente o sus últimos pedidos. |
| `get_invoice` / `get_customer_invoices` | Una factura del cliente o sus facturas. |
| `get_customer_tickets` | Tickets de soporte del cliente. |
| `get_appointment` / `get_customer_appointments` | Una cita del cliente o sus citas, las próximas primero. Solo informa: reservar, cambiar o cancelar lo hace una persona. |
| `create_support_ticket` | **Escribe**: solo tras aprobarlo una persona. |

- Cada empresa activa las que le sirven (en **Ajustes de la IA** o con
  `ai:tools`); Laravel envía la lista en cada evento y ai-service no
  planifica, ofrece ni ejecuta ninguna otra.
- Empresa y cliente los fija el backend, nunca el modelo: un pedido de otra
  persona se responde como si no existiera.
- De dónde salen los datos se explica en [integraciones.md](integraciones.md).

## Base de conocimiento (RAG)

Cada empresa sube su documentación (políticas, FAQs, manuales) y la IA
encuentra por significado el fragmento que responde a una pregunta, también
en otro idioma, y lo cita.

```
Subir documento ─► Laravel: disco privado + documents (processing)
   └─ document.uploaded.v1 (enlace firmado de 30 min al original)
        └─ ai-service: texto (PDF por página, Markdown por sección, HTML, TXT)
             → fragmentos de ~2000 caracteres → embeddings bge-m3 (Ollama, local)
             → ai_service.knowledge_chunks (pgvector, HNSW)
   ◄─ document.indexed.v1 / indexing_failed.v1 → documents: ready o failed con el motivo
```

- **Privacidad:** los embeddings se calculan en local; los documentos no salen
  del servidor para indexarse.
- **Aislamiento:** cada fragmento lleva su empresa y toda búsqueda filtra por
  ella; ai-service solo descarga el fichero por la ruta firmada que le da
  Laravel.
- **Fuentes:** cada fragmento guarda la página o la sección de la que sale;
  por debajo de una similitud mínima no se devuelve nada.
- **Formatos:** PDF con texto (sin OCR), TXT, Markdown y HTML, hasta 20 MB
  (`RAG_MAX_UPLOAD_MB`), sin duplicados por empresa.

```bash
docker compose exec ollama ollama pull bge-m3                            # una vez
docker compose exec app php artisan db:seed --class=KnowledgeBaseSeeder   # documentos de ejemplo
docker compose exec app php artisan kb:search "La lámpara me llegó rota, ¿qué hago?" --tenant=1
docker compose exec app php artisan kb:reindex --all
```

En el panel, **Documentación → Probar la búsqueda** muestra lo que
encontraría la IA.

## Qué registra Laravel

| Tabla | Contenido |
|---|---|
| `emails` | Clasificación actual: `intent`, `intent_confidence`, `language`, `summary`, `needs_human` + motivo, `sentiment`, `urgency`, `injection_suspected`, `ai_entities`. |
| `ai_requests` | Cada llamada a un modelo o a embeddings, también las fallidas: propósito, modelo, tokens, `cost_usd`, latencia y versión del prompt. |
| `ai_agent_runs` | Cada ejecución del agente: pasos, herramientas, tokens, coste, duración, especialistas y salida final. |
| `ai_tool_calls` | Cada herramienta: argumentos, resultado, estado y origen (plan, pedida por la IA o aprobada por una persona). |
| `email_replies` | La propuesta: texto, confianza, motivos de revisión, fuentes y estado. |

Costes y tokens son información del **operador**: se ven en Grafana y en
`ai:trace`, nunca en el panel ni en su API.
