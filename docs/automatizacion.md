# Automatización y revisión humana

Cuando llega un email, la plataforma lo procesa sola y termina **enviando la respuesta en el hilo del cliente** o dejándolo
preparado para una persona. Código en [`app/Automation/`](../app/Automation/).

## Recorrido de un email

```
email nuevo (mail:sync, cada minuto) ── EmailIngested ──► ProcessEmailJob (cola "ai")
  received ─► processing
     ├─ ¿correo automático? (rebote, lista, boletín, fuera de oficina...) ─► ignored   (sin gastar IA)
     ├─ ¿empresa en modo "off"? ─────────────────────────────────────────► human_review
     ├─ ¿correo de hace más de AI_MAX_EMAIL_AGE_DAYS días (7)? ───────────► human_review (sin IA)
     ├─ ¿presupuesto diario agotado o remitente que inunda? ─────────────► human_review (sin IA)
     └─ email.received.v1 ─► ai-service ─► email.processed.v1 ─► ai:consume-results
            ├─ spam / respuesta automática con confianza ≥ 0,8 ─► ignored
            ├─ sin propuesta (escala o pide persona) ─► human_review
            └─ propuesta ─► ai_review ─► reglas: AutoSendPolicy + ReplyContentGuard
                 ├─ todo correcto ─► approved ─► SendReplyJob (cola "mail") ─► sent
                 └─ cualquier motivo ─► human_review (con todos los motivos)
```

**Correos antiguos:** un correo cuya fecha (cabecera `Date`) tiene más de
`AI_MAX_EMAIL_AGE_DAYS` días (7; `0` = sin límite) no pasa por la IA: lo
revisa una persona. Ocurre al mover un correo antiguo a una carpeta que se
revisa (en IMAP recibe un UID nuevo y se importa como nuevo) y la IA
respondería a una conversación vieja. Si una persona lo reprocesa a mano, sí
va a la IA.

Cada cambio de estado se guarda en **`email_status_changes`** con su motivo
y quién lo decidió (null = la plataforma). Un email no puede saltarse
pasos: las transiciones válidas están en
[`EmailStatus`](../app/Mail/Enums/EmailStatus.php) y el cambio es atómico.

## Modos por empresa

| Modo | Qué hace |
|---|---|
| `off` | Sin IA: todos los emails van a revisión humana. |
| `draft` (**por defecto**) | La IA clasifica y prepara la respuesta; **una persona la revisa siempre**. |
| `auto` | Además, se envían solas las respuestas seguras de las **intenciones permitidas** (por defecto `order_status` y `product_question`). |

```bash
docker compose exec app php artisan ai:automation 1                                   # ver
docker compose exec app php artisan ai:automation 1 --mode=auto                       # activar el envío automático
docker compose exec app php artisan ai:automation 1 --intents=order_status,invoice_request
docker compose exec app php artisan ai:automation 1 --mode=draft                      # volver a borradores
```

Nunca se envían solas (aunque la empresa lo pida) las quejas, los
problemas de cobro, el spam, las respuestas automáticas y lo que no se ha
entendido (`other`).

## Cuándo se envía sola una respuesta

Solo si **no** se cumple ninguna de estas condiciones (si se cumple
alguna, va a una persona con todos los motivos):

- ai-service no recomienda el envío automático ([ia.md](ia.md#qué-hace-con-cada-email));
- la empresa no está en modo `auto` o la intención no está permitida;
- es un correo automático o hay sospecha de prompt injection;
- el texto no pasa la revisión (enlaces, direcciones, pedidos o importes
  que no salen de lo consultado, detalles internos, promesas de que lo
  revisará una persona…; ver [seguridad.md](seguridad.md#revisión-del-texto-antes-de-enviar-sola));
- la respuesta iría a un **buzón de la propia empresa** o a una dirección
  `noreply`;
- esa dirección ya recibió **3 respuestas automáticas en 24 horas**
  (`AI_MAX_AUTO_REPLIES_PER_ADDRESS`): corta bucles entre sistemas;
- **freno de emergencia**: `AI_AUTO_SEND=false` desactiva el envío
  automático en toda la plataforma.

## Cómo se envía

- Por el **mismo buzón** en el que llegó, al "Responder a" del email (o a
  su remitente), con "Re: " y las cabeceras `In-Reply-To`/`References`:
  el cliente la ve en la misma conversación.
- Las respuestas automáticas llevan **`Auto-Submitted: auto-replied`**
  (RFC 3834), para que otros sistemas automáticos no contesten. (Microsoft
  Graph no permite esa cabecera.)
- **Nunca se envía dos veces:** antes de enviar, la respuesta se "reclama"
  con un cambio de estado atómico. Solo se reintenta si el servidor no
  respondió. Si se desconoce si salió, queda en `failed` para que lo revise
  una persona, y un email con un envío ya intentado no se reprocesa nunca.

## Probarlo

```bash
docker compose exec app php artisan ai:automation 1 --mode=auto
# Envía un correo a soporte@demo.test (GreenMail, SMTP 127.0.0.1:3025):
#   "¿Hacéis envíos a Canarias?" → en < 1 min se responde solo.
docker compose exec app php artisan ai:process 12 --now        # procesar uno, esperar a ai-service y ver su historial
docker compose exec app php artisan ai:process 12 --now --reprocess   # volver a procesar uno ya decidido
docker compose exec app php artisan ai:process --pending       # encolar los que siguen sin procesar
docker compose exec app php artisan ai:process --failed        # reintentar los que fallaron
```


## Revisión humana (*human in the loop*)

La IA no tiene la última palabra: lo que no puede enviar sola (modo
borrador, confianza baja, quejas, cobros, sospecha de *prompt injection*,
envíos fallidos...) lo resuelve una persona desde el panel. Código en
[`app/Automation/Review/`](../app/Automation/Review/).

### La bandeja

**Revisión** (`/revision`, primera entrada del menú, con el **número de
casos pendientes**): los emails en `human_review` o `failed`, **primero los
urgentes y, dentro de cada urgencia, los que más llevan esperando**. Cada
caso muestra cuánto lleva esperando, el **motivo** (por qué no salió solo),
la intención, si la IA dejó una propuesta y a quién está asignado.
Pestañas *Todos / Asignados a mí / Sin asignar* y filtro de intención (en
la URL). "Asignarme" evita que dos personas trabajen el mismo caso sin
saberlo (no lo bloquea: un responsable puede actuar igual).

### Qué puede hacer una persona

En el detalle del email aparece la tarjeta **Revisión** (permiso
`emails.review`, que tienen los tres roles: es el trabajo diario de un
agente):

| Acción | Qué pasa |
|---|---|
| **Aprobar y enviar** | La respuesta de la IA sale tal cual, en el hilo del cliente, por el buzón en el que llegó. |
| **Enviar con mis cambios** | Al editar el texto, se guarda el **original de la IA** (se puede ver "qué corrigió") y sale el corregido. |
| **Descartar propuesta** | La propuesta queda descartada (con motivo opcional); el caso sigue esperando a una persona. |
| **Enviar respuesta** (sin propuesta) | La persona escribe la suya. |
| **Cerrar sin responder** | El email pasa a "Sin respuesta" (`ignored`), con motivo opcional. |
| **Reprocesar con la IA** | La IA prepara una propuesta nueva (la anterior se descarta). **Nunca** si ya se intentó enviar una respuesta: podría llegar dos veces. Se puede añadir una **indicación** para la IA; esa respuesta vuelve siempre a revisión. |
| **Aprobar / Rechazar acción** | La IA propuso algo que modifica datos (p. ej. abrir un ticket de soporte) y espera en pausa. Aprobada, la hace (una sola vez) y prepara la respuesta con su resultado; rechazada, responde sin hacerla. Detalle en [ai-service](../ai-service/README.md#acciones-con-aprobación-humana-fase-4). |

- Lo que envía una persona sale **sin `Auto-Submitted`** (no es una respuesta
  automática) y el historial dice quién lo aprobó.
- **Avisos antes de enviar:** las comprobaciones de la [revisión del
  texto](seguridad.md#revisión-del-texto-antes-de-enviar-sola) (enlaces o direcciones
  ajenos, pedidos o importes que no salen de ningún dato, detalles internos)
  se muestran sobre la propuesta y se repiten al editar. No impiden enviar:
  decide la persona. Si el texto promete que "una persona revisará el caso",
  se le recuerda que alguien tiene que hacer ese seguimiento.
- **Dos personas a la vez:** cada decisión es condicional; si otra persona (o
  la plataforma) se adelantó, la API responde **409** con el motivo y no
  cambia nada.
- Un email con un **envío fallido** también se resuelve aquí, con un aviso:
  la respuesta anterior puede haber llegado.

### Historial y métricas

- Cada decisión queda en **`email_reviews`** (quién, qué, si corrigió el
  texto, motivo, cuánto esperó el caso), en el historial de estados del
  email y en la **auditoría** (sin el texto ni los motivos: pueden llevar
  datos del cliente y la auditoría dura más que el email).
- **Historial de la revisión** (`/revision/historial`): casos pendientes,
  resueltos, espera mediana y media, **% de propuestas de la IA aprobadas
  sin cambios** (corregidas / descartadas: la mejor medida de la calidad
  real de la IA), qué decidió cada persona y la lista de todas las
  decisiones.
- **Grafana** (dashboard Emails, fila "Revisión humana"): pendientes, caso
  más antiguo, decisiones, aprobadas sin cambios, corregidas, espera mediana
  y p95. Métricas `aimail_email_reviews_total`,
  `aimail_email_review_wait_seconds` y
  `aimail_email_review_oldest_waiting_seconds`; alerta **`CasoSinAtender`**
  si el caso más antiguo de una empresa pasa de 4 h esperando.

### Probarlo sin gastar en IA

Con `AI_SERVICE_LLM_PROVIDER=simulated` en `.env` (y
`docker compose up -d ai-service` para aplicarlo):

```bash
docker compose exec app php artisan ai:automation 1 --mode=draft   # todo pasa por una persona
```

Los correos enviados a `soporte@demo.test` (GreenMail, SMTP
`127.0.0.1:3025`) aparecen en menos de un minuto en
`http://localhost:8080/revision`, y las respuestas llegan al buzón del
remitente en GreenMail (IMAP `127.0.0.1:3143`, contraseña `secret`).
