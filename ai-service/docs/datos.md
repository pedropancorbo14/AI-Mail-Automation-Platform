# Datos: herramientas MCP y RAG

De dónde saca el agente los datos de cada empresa: el **servidor MCP**
(pedidos, facturas, citas, tickets) y la **base de conocimiento** (RAG sobre su
documentación). En ambos casos, la empresa y el cliente los fija el backend,
nunca el modelo.

## Servidor MCP

`mcp_server/` expone los sistemas de la empresa como herramientas MCP con el
SDK oficial, por **streamable HTTP**, en su propio contenedor (`ai-mcp`,
`ai-service-mcp`, puerto 8100, ruta `/mcp`). Está protegido con un token
Bearer (comparación en tiempo constante) y no arranca sin él; `/health` es
público y `/capabilities?tenant_id=` dice qué herramientas tienen datos para
una empresa.

| Herramienta | Sistema | Devuelve |
|---|---|---|
| `get_customer` | CRM | Nombre, número de pedidos y fechas del cliente. |
| `get_order` / `get_customer_orders` | ERP | Un pedido (estado, productos, envío y seguimiento) o los últimos del cliente. |
| `get_invoice` / `get_customer_invoices` | Facturación | Una factura (número, pedido, importe, estado de pago) o las del cliente. |
| `get_appointment` / `get_customer_appointments` | Agenda | Una cita (fecha, servicio, profesional, lugar, `upcoming`) o las del cliente, las próximas primero. |
| `get_customer_tickets` | Tickets | Tickets de soporte del cliente con su estado. |
| `create_support_ticket` | Tickets | **Escritura**, idempotente por clave. Solo tras aprobación humana. |

El catálogo es único para Laravel y ai-service
([`contracts/tools/catalog.json`](../../contracts/tools/catalog.json)) y un
test comprueba que coincide con las herramientas del servidor.

### Capas

```
server.py                       herramientas MCP (finas)
  → tools.py: BusinessTools     reglas comunes a todos los proveedores
      → integrations/contracts.py: IntegrationResolver.for_tenant(empresa)
          → TenantIntegrations(orders, invoices, appointments, tickets)
              → proveedor: standard_api · woocommerce · laravel (CSV) · demo
```

- **Un proveedor solo trae datos** en el formato común
  (`integrations/models.py`). Conectar un sistema nuevo no toca las
  herramientas ni sus reglas.
- **`BusinessTools` aplica las reglas de seguridad para todos:** vuelve a
  comprobar que cada dato es del cliente que escribe (un proveedor que filtre
  mal no puede enseñar datos de otro; hay un test), responde igual a un dato
  ajeno que a uno inexistente, aplica límites y oculta email y dirección.
- **Empresa sin un sistema** (`None`): esas herramientas no están disponibles
  y la IA no las ve.
- **Sistema caído** (`IntegrationError`): la IA recibe un error legible, nunca
  "no encontrado", y el caso va a revisión humana.

### Proveedores

| Proveedor | Fichero | Notas |
|---|---|---|
| API estándar | `integrations/standard_api.py` | Sistema propio de la empresa según [`contracts/integrations/`](../../contracts/integrations/README.md). Token Bearer, sin redirecciones, 5 s y 1 MB máx., respuestas validadas con modelos Pydantic estrictos equivalentes a los JSON Schema (un test lo comprueba con los mismos ejemplos). |
| WooCommerce | `integrations/woocommerce.py` | API REST v3 con claves de solo lectura (Basic sobre HTTPS); pedidos por número visible, estados traducidos y seguimiento de *Shipment Tracking*. |
| CSV | `integrations/laravel.py` | Los pedidos importados en Laravel, que los sirve con la misma API estándar. |
| Demostración | `integrations/demo.py` | `mcp_server/data/` (pedidos, facturas derivadas, tickets y citas) para "Empresa Demo" y "Clínica Demo", por *slug*. |

**Qué tiene conectado cada empresa:** `LaravelIntegrations` lo pregunta a
Laravel (`GET /internal/integrations/{empresa}`, con caché de 60 s). Las
credenciales llegan como `SecretStr` y nunca se registran. `HostGuard`
comprueba el host antes de cada petición (HTTPS y nada de la red interna,
salvo hosts privados en local). Si Laravel no responde se usa la última
configuración conocida; sin ninguna, error legible y `/capabilities` responde
503.

### Cliente MCP

`infrastructure/tools/mcp_client.py` (`McpToolClient`) implementa `ToolPort`
y `ActionPort`:

- Inyecta `tenant_id` y `customer_email` desde el contexto del email; si los
  argumentos del modelo los traen, la llamada se rechaza.
- `call()` solo ejecuta herramientas de lectura; las de escritura solo por
  `execute()`, con `idempotency_key`.
- Nunca lanza: servidor caído, token incorrecto, *timeout* o error de la
  herramienta → `ToolCallRecord` con estado `error` o `rejected`.
- Resultado recortado a 8000 caracteres.

Para probar una herramienta a mano, por el mismo cliente que usa la IA:

```bash
docker compose exec ai-service ai-service-tool --list
docker compose exec ai-service ai-service-tool get_order --tenant 1 \
  --customer cliente@cliente.test --args '{"order_number": "45821"}'
```

## RAG

ai-service **indexa y busca** la documentación de cada empresa. Laravel guarda
el fichero, los permisos y el estado del documento.

```
Laravel ── document.uploaded.v1 (ruta firmada, 30 min) ──► consumidor de documentos
   descarga (LaravelDocumentSource) → texto (pypdf, Markdown por sección, HTML, TXT)
   → fragmentos (2000 caracteres, solape 200) → embeddings bge-m3 en lotes (Ollama)
   → ai_service.knowledge_chunks (pgvector, HNSW), sustituyendo los del documento
Laravel ◄── document.indexed.v1 / document.indexing_failed.v1 (código y mensaje para el panel)
```

- **Descarga acotada:** solo rutas `/internal/documents/…` del Laravel
  configurado, sin redirecciones y con tamaño máximo (20 MB).
- **Errores con motivo:** formato no soportado, vacío, PDF sin texto (sin
  OCR), ilegible, demasiado grande; los temporales (descarga, Ollama,
  PostgreSQL) se reintentan.
- **Embeddings locales** (`bge-m3`, 1024 dimensiones, normalizados): los
  documentos no salen del servidor.
- `document.deleted.v1` borra los fragmentos del documento.

**Búsqueda** (`KnowledgeRetriever`, `PgVectorStore`): la pregunta es asunto +
cuerpo (máx. 2000 caracteres), 5 resultados con similitud ≥ 0,45, siempre
filtrando por empresa y por el modelo de embeddings con el que se indexó cada
fragmento. Cada fragmento conserva su fuente citable ("Título, pág. 3" o
"Título, sección «X»"). Si Ollama o PostgreSQL fallan, la búsqueda no lanza:
devuelve el motivo y el email acaba en revisión humana.

Los fragmentos viven en el esquema `ai_service`, con el rol
`ai_service_checkpoints`
([SQL](../../contracts/database/ai_service_checkpoints.sql)), que no puede
leer ni escribir ninguna tabla de Laravel. La búsqueda del panel usa la API
interna del servicio ([operación](operacion.md#api-http)).
