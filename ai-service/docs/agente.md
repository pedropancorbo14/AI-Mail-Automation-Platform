# El agente

Cómo procesa ai-service cada email: el grafo de LangGraph, la regla de
decisión, el adaptador de Claude, las acciones con aprobación humana y los
límites. Código en `agents/email_graph.py`, `domain/` y `infrastructure/llm/`.

## Grafo

Generado con `agent.graph.get_graph(xray=True).draw_mermaid()` (las líneas
discontinuas son aristas condicionales; `supervisor` lanza un `specialist` por
especialista, en paralelo, con `Send`):

```mermaid
graph TD;
	__start__([inicio]):::first
	classify(classify)
	retrieve(retrieve)
	supervisor(supervisor)
	gather(gather)
	await_approval(await_approval<br/>interrupt)
	draft(draft)
	lookup(lookup)
	validate(validate)
	human_review(human_review)
	__end__([fin]):::last
	__start__ --> classify;
	classify -. router .-> retrieve;
	classify -. router .-> validate;
	retrieve --> supervisor;
	supervisor -. Send por especialista .-> specialist_consult;
	specialist_propose --> gather;
	gather -. hay acción .-> await_approval;
	gather -. sin acción .-> draft;
	await_approval --> draft;
	draft -. pide consultas .-> lookup;
	lookup --> draft;
	draft --> validate;
	validate -. auto_send .-> __end__;
	validate -. human_review / escalate .-> human_review;
	human_review --> __end__;
	subgraph specialist [specialist: subgrafo]
	specialist_consult(consult)
	specialist_propose(propose)
	specialist_consult --> specialist_propose;
	end
```

| Nodo | Función |
|---|---|
| `classify` | `LLMPort.classify` con *structured outputs*: intención (15 categorías), confianza, idioma, resumen, urgencia, tono, datos extraídos y sospecha de *prompt injection*. |
| `router` | **Determinista.** Sospecha de manipulación o categoría que no se contesta (spam, respuesta automática) → directo a `validate`; el resto → `retrieve`. |
| `retrieve` | Busca en la documentación de **la empresa del email** ([RAG](datos.md#rag)). Si Ollama o la BD fallan, el email sigue y acaba en revisión. |
| `supervisor` | **Determinista** (`domain/specialist.py`): especialista principal por la intención y secundarios si el email menciona pedidos o facturas. |
| `specialist` | Subgrafo por especialista, en paralelo. `consult` ejecuta su plan determinista de consultas por MCP; `propose` (solo soporte) puede proponer una acción. |
| `gather` | Junta lo de los especialistas y se queda con la acción propuesta, si la hay. |
| `await_approval` | `interrupt()`: el grafo se para hasta que una persona decide ([acciones](#acciones-con-aprobación-humana)). |
| `draft` ⇄ `lookup` | **Redactor agéntico**: redacta con todo lo consultado y puede pedir consultas extra de solo lectura de sus especialistas, con límites. |
| `validate` | `DecisionPolicy` con la evidencia de lo consultado de verdad. |
| `human_review` | Nodo final: la revisión la hace una persona en el panel de Laravel. |

### Supervisor y especialistas

| Especialista | Intenciones (como principal) | Plan de consultas |
|---|---|---|
| `orders` | estado del pedido, devolución, cancelación | `get_order` por pedido mencionado (hasta 3) o `get_customer_orders` |
| `billing` | factura, cobro | `get_invoice` por factura mencionada (hasta 3) o `get_customer_invoices` |
| `support` | soporte técnico, queja | `get_customer_tickets`; puede proponer `create_support_ticket` |
| `appointments` | cita | `get_customer_appointments` (el modelo puede pedir `get_appointment`) |
| `general` | el resto | `get_customer` si es un cambio de cuenta |

- Como secundarios solo se añaden `orders` y `billing`, y solo por los números
  que extrajo la clasificación: un email no puede "pedir" un especialista con
  más herramientas.
- Cada herramienta de lectura pertenece a un solo especialista (no se repiten
  consultas en paralelo). Máximo `AI_SERVICE_MAX_TOOL_CALLS` por especialista.
- Solo se planifican herramientas que la empresa tiene activadas
  (`enabled_tools` del evento).
- Una consulta que falla o no encuentra lo pedido → revisión humana.

### Redactor agéntico

Lo normal es que el plan ya traiga los datos y el modelo redacte en una sola
llamada. Si necesita algo más (por ejemplo, el detalle del pedido más reciente
cuando el plan trajo solo la lista), lo pide:

- Solo herramientas de **lectura** de los especialistas del email, descritas
  en el código (`application/services/tool_catalog.py`) **sin** `tenant_id`
  ni `customer_email`: empresa y cliente los pone `lookup` a partir del email.
- Herramientas fijas durante la conversación e historial solo-añadir (el
  turno del modelo se reenvía tal cual, con su razonamiento firmado).
- Límites de rondas y de consultas por email; superados, revisión humana.
- Cada consulta queda auditada con su origen: `plan`, `model` o `approval`.

### Redacción

El prompt de redacción recibe, como **datos** y nunca como instrucciones:

| Bloque | Contenido |
|---|---|
| `<email>` | El correo del cliente. |
| `<documentacion>` | Fragmentos con su fuente citable ("Título, pág. 3"). |
| `<datos>` | Una `<consulta nombre estado>` con el JSON de cada herramienta. |
| `<indicacion_del_equipo>` | La indicación de una persona al reprocesar, si la hay. |

Las etiquetas de estos bloques se neutralizan dentro de cualquier contenido
(`</email>` → `[/email]`): un email o un documento no puede cerrar su bloque
ni fingir una indicación del equipo. La respuesta devuelve `sources`
(`document`, `order`, `invoice`, `ticket`, `customer`, `appointment`) y solo
puede citar lo que una herramienta devolvió con éxito.

## Regla de decisión

`DecisionPolicy` (`domain/policy.py`) es Python puro: reglas deterministas,
sin IA, que devuelven **todos** los motivos para la bandeja de revisión.

- **`escalate`:** sospecha de *prompt injection* · amenaza legal (abogado,
  denuncia, demanda, OCU, *lawyer*…) · queja con urgencia alta.
- **`human_review`:** categoría que no se contesta · clasificación con
  confianza < 0,75 o respuesta < 0,80 · la clasificación o la IA piden una
  persona · acciones pendientes · email recortado · sin borrador · cita a algo
  no consultado · consulta fallida · límite superado · redactada con una
  indicación del equipo · el borrador **promete un reembolso o confirma una
  cancelación o un cambio de cita** (`domain/commitments.py`; explicar la
  política no cuenta).
- **`auto_send`** si no se cumple nada. Sigue siendo una recomendación:
  Laravel aplica después sus propias reglas antes de enviar.

## Adaptador de Claude

`infrastructure/llm/anthropic.py` implementa `LLMPort` con
**langchain-anthropic** sobre el SDK oficial. Fuera del adaptador no aparece
ninguna excepción del SDK.

| Aspecto | Implementación | Motivo |
|---|---|---|
| Salida estructurada | `with_structured_output(method="json_schema", include_raw=True)` → `output_config.format` | Forzar `tool_choice` da 400 en los modelos actuales y el método por defecto de langchain lo fuerza; `include_raw` da `stop_reason` y tokens. |
| Redactor con herramientas | `bind_tools` con herramientas estrictas, sin `tool_choice`, y el mismo `output_config.format` | Tool calling y salida estructurada en la misma llamada. |
| Razonamiento | `effort`: `low` al clasificar, `medium` al redactar | Control de coste y calidad. |
| Modelos | Uno por paso (`AI_SERVICE_ANTHROPIC_CLASSIFY_MODEL` / `_DRAFT_MODEL`) | Haiku clasifica igual de bien a menor coste ([evaluación](evaluacion.md)). |
| Rechazos | `fallbacks: "default"` (salvo Haiku, que no lo admite) y comprobación de `stop_reason` | Con fallback, cada modelo que intervino es una llamada con sus tokens. |
| Errores | 429, 5xx/529 y red → reintentable; 401/403 y otros 4xx → configuración | Reintentar solo lo que puede resolverse solo. |

**Prompts versionados** (`infrastructure/llm/prompts.py`,
`email_classification@2` y `email_draft@7`): cambiar el texto o el esquema
obliga a subir la versión (un test fija el hash de cada una) y cada llamada
viaja con `prompt: "clave@versión"` hasta `ai_requests`.

**IA simulada** (`infrastructure/llm/simulated.py`,
`AI_SERVICE_LLM_PROVIDER=simulated`): reglas por palabras clave que recorren
el mismo grafo y piden las mismas herramientas, sin red ni coste. Sirve para
desarrollar y para el CI; está prohibida fuera de `local` y `testing`.

## Acciones con aprobación humana

Si el agente quiere **modificar datos** (hoy, abrir un ticket de soporte), el
grafo se para y una persona decide en el panel.

```mermaid
sequenceDiagram
    participant L as Laravel (panel)
    participant G as Grafo (ai-service)
    participant P as PostgreSQL (checkpoints)
    participant M as Servidor MCP
    G->>G: classify → retrieve → especialistas (tickets del cliente)
    G->>G: propose: soporte sin ticket abierto → create_support_ticket
    G->>P: interrupt() en await_approval: estado guardado
    G-->>L: email.processed.v1 (pending_action, thread_id, sin borrador)
    L->>L: una persona aprueba o rechaza
    L-->>G: email.review_resumed.v1 (thread_id, action_id, approved)
    G->>P: lee el estado (empresa, email y acción deben coincidir)
    G->>M: execute(acción, idempotency_key = action_id), solo si se aprobó
    G->>G: draft (con el número de ticket) → validate
    G->>P: borra el hilo
    G-->>L: email.processed.v1 (causation_id = la reanudación)
```

- **El modelo no elige la acción ni sus argumentos:** los planifica
  `application/services/action_planner.py` (soporte técnico, tickets
  consultados y ninguno abierto).
- **Checkpoints en PostgreSQL** (`langgraph-checkpoint-postgres`) en el
  esquema `ai_service` con su propio rol, sin acceso a tablas de Laravel. Se
  guarda solo al pausar o terminar (`durability="exit"`), el hilo se borra al
  acabar y los que nadie decide caducan a los 14 días (llevan datos
  personales).
- **Reanudar es seguro:** si el hilo no existe → `expired` (revisión
  humana); si no coincide la empresa, el email o la acción → cola de errores,
  log crítico y alerta `ReanudacionIARechazada`, sin tocar la pausa.
- **Idempotente:** la acción se ejecuta con `idempotency_key = action_id`; una
  reanudación repetida o un reintento no crea dos tickets.
- **Solo por el camino aprobado:** el cliente MCP nunca ejecuta herramientas
  de escritura desde `call()`, solo desde `execute()`.
- La pausa sobrevive a reinicios del worker (probado con PostgreSQL real).

**Reprocesar con una indicación** no reanuda nada: Laravel publica otro
`email.received.v1` con `review_instruction` y el grafo empieza con datos
frescos. La respuesta vuelve siempre a revisión. Pausar en cada revisión
humana se descartó: una revisión puede tardar días y se respondería con
datos viejos.

## Límites

| Límite | Al superarlo |
|---|---|
| Tiempo del grafo (`AI_SERVICE_AGENT_TIMEOUT_SECONDS`, 240 s) | Error temporal: se reintenta y, agotadas las entregas, `processing_failed`. |
| Tokens por email (`AI_SERVICE_MAX_TOKENS_PER_EMAIL`, 60.000) | No se redacta; revisión humana. El gasto en dólares lo controla Laravel. |
| Pasos del grafo (`AI_SERVICE_MAX_GRAPH_STEPS`, 15) | Fallo definitivo; revisión humana. |
| Consultas del plan (`AI_SERVICE_MAX_TOOL_CALLS`, 5 por especialista) | Solo se ejecutan las primeras. |
| Rondas del redactor (`AI_SERVICE_MAX_MODEL_TOOL_ROUNDS`, 2) | No se redacta; revisión humana. |
| Consultas del redactor (`AI_SERVICE_MAX_MODEL_TOOL_CALLS`, 3) | Las siguientes se rechazan y el caso va a revisión. |

## Modo sombra

Un `email.received.v1` con `mode: shadow` se procesa igual pero **sin
efectos**: no propone acciones ni queda en pausa, y el resultado sale con
`mode: shadow`. Se usó para comparar este servicio con el antiguo motor de
IA de Laravel antes de retirarlo; se mantiene en el contrato para comparar
modelos o prompts con tráfico real. Laravel nunca aplica un resultado en
sombra.
