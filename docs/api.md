# API

API REST versionada bajo **`/api/v1`**. Siempre responde JSON (envía
`Accept: application/json`). La usan el panel (con cookie de sesión) y las
integraciones (con token Bearer de Sanctum). Lista completa de rutas:
`php artisan route:list --path=api`.

## Endpoints

### Autenticación y cuenta

| Método | Ruta | Permiso | Descripción |
|---|---|---|---|
| POST | `/auth/login` | público | Devuelve un token Bearer (máx. 5 intentos/min por email+IP) |
| POST | `/auth/logout` | autenticado | Revoca el token usado (los demás siguen activos) |
| POST | `/auth/logout-other-devices` | autenticado | Cerrar la sesión en los demás dispositivos (`password`; máx. 6/min) |
| GET | `/auth/me` | autenticado | Usuario actual, su empresa, rol y permisos |
| PUT | `/auth/password` | autenticado | Cambiar la propia contraseña (`current_password`, `password`, `password_confirmation`); cierra las demás sesiones (máx. 6/min) |
| POST | `/auth/session` | público (solo el panel) | Login del panel con cookie de sesión (sin token) |
| POST | `/auth/verify-email/resend` | público | Otro enlace de confirmación (`email`); siempre 202 |
| GET | `/auth/verify-email/{id}/{hash}` | público (firmado) | Enlace del email de confirmación: vuelve al panel con `?verified=1` |
| GET | `/health` | público | Estado de la API |
| GET | `/signup` | público | Si el alta desde la web está encendida y los días de prueba |
| POST | `/signup` | público | Alta de empresa + propietario (`company`, `name`, `email`, `password`, `password_confirmation`, `accept_terms`); siempre 202; 404 si está apagada |

### Empresa y usuarios

| Método | Ruta | Permiso | Descripción |
|---|---|---|---|
| GET | `/onboarding` | `tenant.view` | Primeros pasos de la empresa y cuáles están hechos |
| POST | `/onboarding/dismiss` | `automation.manage` | Ocultar los primeros pasos para toda la empresa |
| GET | `/tenant` | `tenant.view` | Datos de tu empresa |
| PATCH | `/tenant` | `tenant.update` | Renombrar tu empresa (`name`) y elegir cuántos días se conservan sus emails (`email_retention_days`, 30–3650; `null` = los de la plataforma) |
| GET | `/users` | `users.view` | Usuarios de tu empresa (paginado) |
| POST | `/users` | `users.create` | Crear usuario en tu empresa |
| GET | `/users/{id}` | `users.view` | Ver un usuario de tu empresa |
| PATCH | `/users/{id}` | `users.update` | Editar (nombre, email, password, rol) |
| DELETE | `/users/{id}` | `users.delete` | Eliminar (y revocar sus tokens) |

### Buzones

| Método | Ruta | Permiso | Descripción |
|---|---|---|---|
| GET | `/mail-connections` | `mail_connections.view` | Conexiones de correo de tu empresa (sin secretos) |
| POST | `/mail-connections` | `mail_connections.manage` | Conectar una cuenta **IMAP/SMTP** |
| POST | `/mail-connections/autodetect` | `mail_connections.manage` | Proponer la configuración IMAP/SMTP de un email (máx. 10/min) |
| GET | `/mail-connections/oauth/{microsoft\|google}/callback` | público | Vuelta desde Microsoft/Google (la llama el navegador) |
| POST | `/mail-connections/oauth/{microsoft\|google}/start` | `mail_connections.manage` | Iniciar la conexión OAuth: devuelve `authorization_url` |
| GET | `/mail-connections/{id}` | `mail_connections.view` | Ver una conexión |
| PATCH | `/mail-connections/{id}` | `mail_connections.manage` | Editar (la contraseña no enviada se conserva; `enabled` true/false) |
| DELETE | `/mail-connections/{id}` | `mail_connections.manage` | Eliminar (409 si ya tiene correos guardados: desactívala) |
| GET | `/mail-connections/{id}/folders` | `mail_connections.view` | Carpetas del buzón y cuáles se revisan (pregunta al servidor; máx. 10/min) |
| PUT | `/mail-connections/{id}/folders` | `mail_connections.manage` | Carpetas a revisar además de la bandeja de entrada (`folders`: ids; nunca enviados, borradores, papelera ni spam) |
| POST | `/mail-connections/{id}/test` | `mail_connections.manage` | Probar recepción y envío (máx. 10/min) |

### Emails, revisión y auditoría

| Método | Ruta | Permiso | Descripción |
|---|---|---|---|
| GET | `/audit-logs` | `audit.view` | Registro de auditoría (filtros `category`, `user`, `from`, `to`; paginado) |
| GET | `/dashboard?days=7\|30\|90` | `emails.view` | Resumen del periodo para el panel |
| GET | `/emails` | `emails.view` | Emails (filtros `status`, `intent`, `mailbox`, `q`, `from`, `to`; paginado) |
| GET | `/emails/{id}` | `emails.view` | Detalle: clasificación, propuesta, historial y traza de la IA |
| DELETE | `/emails/{id}` | `emails.delete` | Borrar un email con sus adjuntos, respuestas e historial (409 si se está procesando o enviando) |
| POST | `/emails/{id}/action/approve` | `emails.review` | Aprobar la acción que propuso ai-service (409 si no hay ninguna pendiente o ya se decidió) |
| POST | `/emails/{id}/action/reject` | `emails.review` | Rechazar la acción que propuso ai-service |
| PUT | `/emails/{id}/assignee` | `emails.review` | Asignar el caso (`user_id`, o `null` para liberarlo) |
| GET | `/emails/{id}/attachments/{adjunto}` | `emails.view` | Descargar un adjunto (siempre como fichero) |
| POST | `/emails/{id}/close` | `emails.review` | Cerrar sin responder (`reason` opcional) |
| GET | `/emails/{id}/html` | `emails.view` | HTML del email **ya saneado** |
| POST | `/emails/{id}/replies` | `emails.review` | Enviar una respuesta escrita por la persona (`body`) |
| POST | `/emails/{id}/replies/{reply}/approve` | `emails.review` | Aprobar y enviar la propuesta de la IA (`body` opcional: el texto corregido) |
| POST | `/emails/{id}/replies/{reply}/reject` | `emails.review` | Descartar la propuesta (`reason` opcional) |
| POST | `/emails/{id}/reprocess` | `emails.review` | Volver a procesarlo con la IA (409 si ya se intentó un envío; `instruction` opcional, máx. 2000 caracteres) |
| POST | `/emails/{id}/review-checks` | `emails.review` | Avisos de las comprobaciones automáticas sobre un texto (`body`, `reply_id` opcional) |
| GET | `/review-queue` | `emails.view` | Bandeja de revisión: lo que espera a una persona, urgentes y más antiguos primero (filtros `assigned` = `mine`/`unassigned`, `intent`, `mailbox`; `meta.counts`) |
| GET | `/reviews` | `emails.view` | Historial de decisiones (filtros `decision`, `user`, `from`, `to`; paginado) |
| GET | `/reviews/summary?days=7\|30\|90` | `emails.view` | Resumen: pendientes, esperas, propuestas de la IA aprobadas sin cambios, por persona |

### IA y documentación

| Método | Ruta | Permiso | Descripción |
|---|---|---|---|
| GET | `/automation` | `tenant.view` | Modo de automatización, intenciones y herramientas de tu empresa |
| PATCH | `/automation` | `automation.manage` | Cambiar el modo (`mode`) y las intenciones (`auto_send_intents`) |
| PATCH | `/automation/tools/{tool}` | `automation.manage` | Activar o desactivar una herramienta (`enabled`) |
| GET | `/documents` | `documents.view` | Documentación de tu empresa (paginado, con estado de indexado) |
| POST | `/documents` | `documents.manage` | Subir un documento (multipart: `file` + `title` opcional); se indexa en cola |
| GET | `/documents/{id}` | `documents.view` | Ver un documento |
| DELETE | `/documents/{id}` | `documents.manage` | Eliminar documento, trozos y fichero |
| POST | `/documents/{id}/reindex` | `documents.manage` | Volver a indexarlo |
| POST | `/knowledge-base/search` | `documents.view` | Buscar por significado (`query`, `limit` opcional); devuelve trozos con su fuente (máx. 30/min) |

### Pedidos e integraciones

| Método | Ruta | Permiso | Descripción |
|---|---|---|---|
| PUT | `/integrations/standard-api` | `integrations.manage` | Crea o cambia la conexión (`base_url`, `token` —vacía = conservar—, `orders`, `invoices`, `enabled`) y la prueba |
| PUT | `/integrations/woocommerce` | `integrations.manage` | Igual para la tienda (`base_url`, `consumer_key` + `consumer_secret` —vacías = conservar—, `enabled`) |
| GET | `/integrations/{standard-api\|woocommerce}` | `integrations.view` | Conexión con el sistema propio o la tienda (sin credenciales) o `null` |
| DELETE | `/integrations/{tipo}` | `integrations.manage` | Desconecta el sistema |
| POST | `/integrations/{tipo}/test` | `integrations.manage` | Vuelve a probar la conexión |
| GET | `/orders?q=` | `orders.view` | Pedidos importados por CSV (búsqueda por número, email o nombre) |
| DELETE | `/orders` | `orders.manage` | Borra todos los pedidos importados de la empresa |
| POST | `/orders/import` | `orders.manage` | Importa un CSV (`file`): todo o nada; 422 con `rows` (errores por fila) |
| GET | `/orders/template` | `orders.manage` | Plantilla CSV para rellenar en Excel |

### Plan y facturación

| Método | Ruta | Permiso | Descripción |
|---|---|---|---|
| GET | `/billing` | `tenant.view` | Plan, suscripción, uso del mes frente a los límites y catálogo de planes (sin importes en dólares) |
| POST | `/billing/checkout` | `billing.manage` | Página de pago de Stripe para contratar un plan (`plan`; 409 si ya paga: se usa el portal) |
| POST | `/billing/portal` | `billing.manage` | Portal del cliente de Stripe (cambiar de plan, tarjeta, facturas, cancelar) |
| POST | `/webhooks/stripe` | público (firma) | Avisos de Stripe; solo con la cabecera `Stripe-Signature` válida |

## Ejemplo

```bash
# Login
curl -X POST http://localhost:8080/api/v1/auth/login \
  -H "Content-Type: application/json" -H "Accept: application/json" \
  -d '{"email":"test@example.com","password":"password","device_name":"mi-portatil"}'

# Usar el token devuelto
curl http://localhost:8080/api/v1/auth/me \
  -H "Accept: application/json" -H "Authorization: Bearer <TOKEN>"
```

## Autenticación

Tokens de Laravel Sanctum, válidos durante 7 días
(`SANCTUM_TOKEN_EXPIRATION`, en minutos). Los caducados se borran a diario
de forma automática. El panel no usa tokens: entra con cookie de sesión
(`/auth/session`).

## Errores

Mismo formato siempre, sin detalles internos:

| Código | Cuándo | Cuerpo |
|---|---|---|
| 401 | Sin token o token inválido/caducado | `{"message":"No autenticado."}` |
| 402 | Límite del plan alcanzado (usuarios, buzones, documentos) | `{"message":"Tu plan «Prueba» permite…","code":"plan_limit",…}` |
| 403 | Sin permiso, o empresa desactivada | `{"message":"No autorizado."}` / `"La empresa está desactivada."` |
| 404 | No existe **o es de otra empresa** | `{"message":"Recurso no encontrado."}` |
| 409 | El recurso cambió entre medias (p. ej. otra persona ya aprobó la respuesta) o está en uso | `{"message":"<motivo>"}` |
| 422 | Datos inválidos | `{"message":"...","errors":{"campo":["..."]}}` |
| 429 | Demasiadas peticiones (60/min en general, 5/min en login, 10/min al probar conexiones) | — |
| 500 | Error inesperado | `{"message":"Error interno del servidor."}` |
