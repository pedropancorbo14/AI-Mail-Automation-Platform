# Decisiones de diseño

Las alternativas que se valoraron y por qué se eligió cada opción. La historia
completa de cómo se llegó a ellas está en el
[historial del proyecto](../../docs/historial.md).

## Arquitectura

| Decisión | Alternativas | Motivo |
|---|---|---|
| Separar solo la IA en un microservicio | Mantenerla en el monolito Laravel | El ecosistema de agentes (LangGraph, MCP, evaluación) está en Python; la carga es distinta (segundos y dinero por email, no peticiones web); y la frontera es clara: un fallo de la IA no puede enviar nada que Laravel no apruebe. |
| **Único motor de IA**, retirando el de Laravel tras una puerta de calidad en modo sombra | Mantener dos motores | Dos copias de prompts, herramientas y RAG divergirían. Antes de retirarlo se compararon ambos con Claude real sobre los mismos correos. |
| Laravel conserva las reglas de envío y el control de gasto | Moverlos también aquí | Quien envía comprueba lo que envía (defensa en profundidad). El gasto se controla en dólares y los precios están en Laravel. |
| **Arquitectura hexagonal** (dominio puro, puertos como `Protocol`) comprobada con **import-linter** | Capas por convención | La arquitectura se rompe en silencio; así falla el CI. Los adaptadores y los fakes no heredan de nada. |
| Dominio con dataclasses inmutables | Pydantic en el dominio | El dominio no depende de ninguna biblioteca; Pydantic se queda en los bordes (contratos y configuración). |
| `LLMPort` con operaciones del dominio (`classify`, `draft`) | Un puerto genérico `generate(prompt)` | Prompts y salida estructurada quedan en el adaptador; cambiar de proveedor no toca el grafo. |
| Raíz de composición a mano (`entrypoints/container.py`) | Framework de inyección de dependencias | Pocas piezas: una función por grafo de objetos se lee de un vistazo. |

## Comunicación

| Decisión | Alternativas | Motivo |
|---|---|---|
| **Redis Streams** con consumer groups | Colas de Laravel; Kafka; RabbitMQ | Redis ya está en la plataforma y los streams dan grupos, confirmación, reclamación y reproceso sin otra pieza. Kafka sería infraestructura de más para este volumen. |
| JSON Schema compartido + modelos Pydantic a mano + tests con los mismos ejemplos en los dos lados | Generar código desde el esquema; Pact | Sin generador que mantener; PHP lee el mismo esquema; los ejemplos compartidos detectan cualquier divergencia. |
| Reintento = no confirmar + `XAUTOCLAIM` | Republicar con un contador | Una sola copia del mensaje; el contador de entregas lo lleva Redis. |
| Idempotencia con `event_id` en Redis (24 h), además de la de Laravel | Solo la de Laravel | Si el proceso muere entre publicar y confirmar, no se vuelve a pagar al modelo. |
| FastAPI solo para operar y para la API interna | Procesar emails por HTTP | El trabajo entra por eventos (desacoplado, con reintentos); HTTP síncrono acoplaría Laravel a la latencia del modelo. |
| Consumidores y app HTTP en el mismo proceso | Dos procesos | Las métricas son del consumidor: un contenedor, un proceso, una réplica. |

## IA

| Decisión | Alternativas | Motivo |
|---|---|---|
| **langchain-anthropic** con `method="json_schema"` | SDK oficial directo; function calling | Encaja con LangGraph; se comprobó inspeccionando la petición que envía `output_config` sin forzar `tool_choice`. Si una función nueva no llegara a langchain, el adaptador puede pasar al SDK sin tocar el grafo. |
| Reglas de decisión **deterministas** | Preguntar al modelo si es seguro enviar | Explicables, auditables, sin coste y sin poder ser manipuladas por el contenido del email. |
| Router y supervisor **deterministas** | Que el modelo elija el siguiente paso o el especialista | Predecible, sin coste extra y un email no puede "pedir" un camino con más herramientas. La IA se usa donde aporta: clasificar y redactar. |
| Plan de consultas determinista + redactor que puede pedir consultas extra de solo lectura | Tool calling libre desde el principio | Normalmente una sola llamada de redacción (más barato y rápido) y auditable; el modelo completa lo que falte, con límites. |
| Empresa y cliente los inyecta el backend | Que el modelo los pase como argumentos | Un email malicioso no puede pedir datos de otro cliente. |
| MCP por **streamable HTTP** en su propio contenedor | stdio dentro del worker | Se escala, se despliega y se vigila por separado; con token, nadie más puede llamarlo. |
| Una `LLMCall` por modelo cuando actúa un fallback | Sumarlo todo | Cada modelo factura a su tarifa: Laravel calcula bien el coste. |
| Un modelo por paso (Haiku clasifica, Sonnet redacta) | Un solo modelo | La evaluación mostró la misma seguridad a menor coste. |

## Datos y estado

| Decisión | Alternativas | Motivo |
|---|---|---|
| Indexado y fragmentos en ai-service (esquema `ai_service`) | Indexar en Laravel y leer sus tablas | Un solo dueño de los fragmentos; ai-service no escribe ni lee tablas de Laravel. El fichero llega por una ruta firmada temporal: el evento nunca elige el host. |
| Embeddings locales (Ollama + `bge-m3`) | APIs de embeddings | Los documentos de las empresas no salen del servidor; multilingüe y sin coste por uso. |
| Checkpoints en **PostgreSQL** con esquema y rol propios | Redis; SQLite | El Redis del stack no tiene los módulos que exige el checkpointer de Redis y su política de memoria podría expulsar estado; PostgreSQL ya está, es durable y tiene copias. |
| `interrupt` solo para **acciones que modifican datos** | Pausar en cada revisión humana | Una revisión puede tardar días: reanudar respondería con datos viejos y quedarían miles de pausas con datos personales. Reprocesar con una indicación empieza un grafo nuevo. |

## Operación y calidad

| Decisión | Alternativas | Motivo |
|---|---|---|
| **uv** | pip + venv; Poetry | Un binario, `uv.lock` reproducible y rápido en CI y Docker. |
| Paquete en `src/ai_service` | Carpeta plana | Los tests importan el paquete instalado: detecta errores de empaquetado. |
| **structlog** | `python-json-logger`; solo stdlib | Contexto por tarea con `contextvars` (`trace_id` en todas las líneas) y JSON también para uvicorn. |
| Registro de métricas propio por app | Registro global de `prometheus_client` | Tests aislados, sin métricas duplicadas. |
| mypy estricto también en los tests | Solo `src` | Un fake mal tipado oculta errores. |
| **Kustomize** | Helm | Incluido en `kubectl` y sin plantillas; Helm compensaría para distribuir el servicio a terceros. |
| Pod Security `restricted` en el namespace | Revisar cada manifiesto | Imposible desplegar un pod inseguro por descuido. |
| Escalado manual | HPA por CPU; KEDA | La CPU no refleja la carga (el worker espera a la IA); KEDA por mensajes pendientes cuando haya volumen. |
