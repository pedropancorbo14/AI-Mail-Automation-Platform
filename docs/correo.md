# Correo: buzones e ingesta

Cómo se conecta cada buzón, cómo llegan los correos a la plataforma y
cómo se responde desde ellos. El procesamiento con IA está en
[automatizacion.md](automatizacion.md).

## Conexiones de correo

Cada empresa conecta una o varias **cuentas de correo** (`mail_connections`).
La plataforma no depende de un proveedor concreto: todo el código trabaja
contra una única interfaz, [`MailProvider`](../app/Mail/Contracts/MailProvider.php),
y cada tipo de cuenta tiene su implementación.

| Tipo (`provider`) | Implementación | Cómo se conecta | Para quién |
|---|---|---|---|
| `imap` | [`ImapSmtpProvider`](../app/Mail/Providers/Imap/ImapSmtpProvider.php): IMAP para leer ([ImapEngine](https://github.com/DirectoryTree/ImapEngine)) y SMTP para enviar (Symfony Mailer) | Servidor, puerto, cifrado, usuario y contraseña | Cualquier proveedor de correo estándar |
| `microsoft` | [`MicrosoftGraphProvider`](../app/Mail/Providers/Microsoft/MicrosoftGraphProvider.php) (Microsoft Graph) | OAuth: el usuario inicia sesión en Microsoft y autoriza | Microsoft 365 / Outlook.com |
| `google` | [`GmailProvider`](../app/Mail/Providers/Google/GmailProvider.php) (Gmail API) | OAuth: el usuario inicia sesión en Google y autoriza | Gmail / Google Workspace |

### Cómo encaja

```
 MailConnection (BD)                  MailProviderFactory
 +---------------------------+ make() +-------------------------------+
 | tenant_id, email, status  | -----> | imap      -> ImapSmtpProvider |
 | provider                  |        | microsoft -> MicrosoftGraph…  | --> MailProvider
 | credentials (cifradas)    |        | google    -> GmailProvider    |
 +---------------------------+        +-------------------------------+
```

| Operación de `MailProvider` | Qué hace |
|---|---|
| `testConnection()` | Prueba recepción y envío **por separado**; nunca lanza excepción |
| `folders()` | Carpetas (en Gmail, etiquetas) con su rol normalizado: `inbox`, `sent`, `drafts`, `trash`, `junk`, `archive` |
| `messages($carpeta, $limite)` / `message($carpeta, $id)` | Leer correos (**sin marcarlos como leídos**) como [`MailMessage`](../app/Mail/Data/MailMessage.php) |
| `downloadAttachment(...)` | Contenido de un adjunto (máx. `MAIL_CONNECTIONS_MAX_ATTACHMENT_MB`, 25 MB) |
| `newMessages($carpeta, $cursor)` | Correos llegados desde un cursor. Con cursor `null` solo fija el punto de partida (no trae el histórico). Por lotes (`hasMore`). |
| `send($mensaje)` | Envía desde la propia cuenta (no se puede elegir otro remitente); con `inReplyTo` responde **en el mismo hilo** |

Los proveedores traducen cualquier error a `MailProviderException` y sus
subclases (`MailAuthenticationException`, `MailConnectionException`,
`MailNotFoundException`), con mensajes aptos para el usuario y **sin
credenciales**.

### Seguridad

- **Credenciales cifradas** con la `APP_KEY` (AES-256 + MAC) en una sola
  columna, como objetos tipados ([`app/Mail/Credentials/`](../app/Mail/Credentials/)).
  Nunca salen por la API (solo host/puerto/usuario) ni en logs o `dd()`
  (se muestran como `********`).
- **Anti-SSRF**: como el cliente elige el servidor IMAP/SMTP, un atacante
  podría apuntar a la red interna (Redis, Postgres, `169.254.169.254`…).
  [`MailHostGuard`](../app/Mail/Security/MailHostGuard.php) rechaza hosts que
  resuelven a IPs privadas, loopback o reservadas, al validar **y** justo
  antes de conectar. Solo en desarrollo se desactiva con
  `MAIL_CONNECTIONS_ALLOW_PRIVATE_HOSTS=true` (para GreenMail).
- **OAuth** con `state` de un solo uso (10 min) + **PKCE**. La empresa y el
  usuario salen del `state`, nunca de la petición, y se revalidan al volver.
- **Tokens OAuth** que se renuevan solos al caducar, con un lock por
  conexión (Microsoft rota el refresh token). Si el proveedor revoca el
  acceso, la conexión pasa a `failing` con "vuelve a conectarla".
- La prueba de conexión tiene su propio límite (10/min): abre conexiones
  hacia fuera y no debe poder usarse como escáner de puertos.

### Conectar una cuenta IMAP/SMTP

```bash
curl -X POST http://localhost:8080/api/v1/mail-connections \
  -H "Content-Type: application/json" -H "Accept: application/json" \
  -H "Authorization: Bearer <TOKEN>" \
  -d '{
    "name": "Soporte", "email": "soporte@demo.test", "provider": "imap",
    "imap": {"host": "greenmail", "port": 3143, "encryption": "none", "username": "soporte@demo.test", "password": "secret"},
    "smtp": {"host": "greenmail", "port": 3025, "encryption": "none", "username": "soporte@demo.test", "password": "secret"}
  }'

# Probarla: guarda el resultado en la conexión (status active/failing, last_error)
curl -X POST http://localhost:8080/api/v1/mail-connections/<ID>/test \
  -H "Accept: application/json" -H "Authorization: Bearer <TOKEN>"
```

`encryption`: `ssl` (993/465), `starttls` (143/587, **obligatorio**: nunca
se envía en claro si el servidor no lo ofrece) o `none` (solo servidores
locales). El ejemplo usa la cuenta demo de GreenMail.

### Conectar Microsoft 365 o Gmail (OAuth)

1. Registra la aplicación (una sola vez, por instalación):
   - **Microsoft**: Azure Portal → *Microsoft Entra ID → App registrations*.
     Redirect URI (Web): `APP_URL/api/v1/mail-connections/oauth/microsoft/callback`.
     Permisos delegados de Graph: `Mail.ReadWrite`, `Mail.Send`, `User.Read`,
     `offline_access`. Variables: `MICROSOFT_CLIENT_ID`,
     `MICROSOFT_CLIENT_SECRET` (y `MICROSOFT_TENANT`, por defecto `common`).
   - **Google**: Google Cloud Console → *APIs & Services*: activa la Gmail
     API y crea un *OAuth client ID* de tipo "Web application". Redirect URI:
     `APP_URL/api/v1/mail-connections/oauth/google/callback`. Scopes:
     `gmail.readonly` y `gmail.send`. Variables: `GOOGLE_CLIENT_ID`,
     `GOOGLE_CLIENT_SECRET`.
2. `POST /api/v1/mail-connections/oauth/{microsoft|google}/start` (opcional
   `{"name": "..."}`) devuelve `authorization_url`.
3. Abre esa URL en el navegador, inicia sesión y autoriza. El proveedor
   vuelve al callback, que crea la conexión (o reconecta la existente si
   la cuenta ya estaba). Con `MAIL_CONNECTIONS_OAUTH_REDIRECT_TO` vuelve
   después al panel con `?status=connected&connection_id=...`; sin ella, el
   callback responde JSON.

### Limitaciones conocidas

- Microsoft y Google están probados con sus APIs **simuladas** (con el
  formato real de sus respuestas), **no con cuentas reales**: hace falta
  registrar las apps (paso 1) para probarlos de verdad.
- Microsoft: los adjuntos de más de 3 MB se suben por trozos con una
  "upload session" (hasta `MAIL_CONNECTIONS_MAX_ATTACHMENT_MB`). Un correo
  **movido** a una carpeta desde otra no se detecta como nuevo (conserva su
  fecha de recepción): es a propósito, detectarlo por fecha de modificación
  importaría también correos antiguos con solo marcarlos como leídos.
- Google: `gmail.readonly` es un scope restringido; para usarlo con cuentas
  de otras organizaciones hay que pasar la verificación de la app en Google.
- Copia en "Enviados" de lo enviado por SMTP: **opción de cada buzón IMAP**
  ("Guardar una copia de las respuestas en «Enviados»", `save_sent_copy`,
  desactivada por defecto: algunos servidores SMTP ya la guardan y saldría
  repetida). Se guarda marcada como leída con IMAP APPEND en la carpeta de
  enviados (por su atributo `\Sent` o, si el servidor no lo anuncia, por su
  nombre: Sent, Enviados, Elementos enviados…). Si la copia falla, el correo
  ya salió: solo se avisa en el log. Gmail y Microsoft la guardan siempre
  solos.

### Añadir un proveedor nuevo

Implementa `MailProvider` (y `OAuthClient` si usa OAuth), regístralo en
[`MailProvidersServiceProvider`](../app/Providers/MailProvidersServiceProvider.php)
con `$factory->extend(MailProviderType::X, fn (MailConnection $c) => ...)` y
añade el caso a `MailProviderType`. El resto de la aplicación no cambia.


## Ingesta de emails

Cada buzón conectado se sincroniza **solo, cada minuto**: la plataforma trae
los correos nuevos, los guarda una única vez con todo su contenido y deja
constancia de cualquier error.

### Cómo funciona

```
scheduler (cada minuto)
  └─ php artisan mail:sync ── un FetchEmailsJob por buzón "active" ──► cola "mail" (Horizon)
        └─ MailSyncService (dentro de la empresa del buzón)
              ├─ provider->newMessages(carpeta, cursor guardado)
              ├─ por cada correo: EmailIngestionService
              │     ├─ ingest():   email + destinatarios + metadatos de adjuntos (sin duplicados)
              │     └─ complete(): adjuntos → disco privado · ingested_at · evento EmailIngested
              └─ solo con todo el lote guardado: se avanza el cursor (mail_sync_states)
```

- **Qué se sincroniza:** los buzones en estado `active` de empresas activas:
  su **bandeja de entrada** y las **carpetas que elija la empresa** en
  "Buzones" → "Carpetas" (`GET|PUT /mail-connections/{id}/folders`, máx.
  `MAIL_SYNC_MAX_FOLDERS`, 10 con la bandeja). **Nunca** Enviados,
  Borradores, Papelera ni Spam (en Enviados están las respuestas de la propia
  empresa: la IA se contestaría a sí misma). Una carpeta nueva empieza sin
  histórico; si una falla (borrada, renombrada), las demás se siguen
  sincronizando. El mismo correo en dos carpetas (p. ej. dos etiquetas de
  Gmail) se guarda una vez. Un buzón `pending` (sin
  probar) o `failing` (credenciales rechazadas) no se toca hasta que se
  prueba de nuevo con `POST /mail-connections/{id}/test`.
- **Primera sincronización:** fija el punto de partida y **no importa el
  correo antiguo**; a partir de ahí se guarda todo lo que llega.
- **El buzón del cliente no se modifica:** no se marcan correos como leídos
  ni se mueven (Gmail se conecta con permisos de solo lectura).
- **Correos grandes o muchos a la vez:** se traen por lotes (hasta
  `MAIL_SYNC_MAX_BATCHES` lotes por pasada; el resto en la siguiente).

### Qué se guarda

| Tabla | Contenido |
|---|---|
| `emails` | Buzón, carpeta e id en el proveedor, `message_id` / `in_reply_to` / `references` (hilos), remitente, asunto, cuerpo de texto y HTML, fecha (`sent_at`), `status` y `ingested_at` |
| `email_recipients` | Destinatarios `to`, `cc`, `reply_to` (en orden) |
| `email_attachments` | Nombre, tipo, tamaño y **estado** de cada adjunto: `stored` (fichero en disco, con su SHA-256), `skipped` (supera `MAIL_CONNECTIONS_MAX_ATTACHMENT_MB`), `failed` (el proveedor no lo entregó) o `pending` |
| `mail_sync_states` | Por buzón y carpeta: cursor, último intento, último éxito, último error y fallos seguidos |

- Los **adjuntos** van a un disco **privado** (`MAIL_ATTACHMENTS_DISK`, por
  defecto `storage/app/private`), en `tenants/{empresa}/emails/{email}/{adjunto}`.
  El nombre del fichero que puso el remitente solo se muestra, nunca se usa
  como ruta.
- El **HTML** se guarda tal cual llega y se **sanea en el servidor** antes
  de mostrarlo en el panel ([seguridad del panel](panel.md#seguridad-del-panel)).
- **Ingesta completa:** `ingested_at` indica que el email y sus adjuntos
  están guardados; en ese momento se lanza el evento `EmailIngested`, que
  arranca el procesamiento con IA. A partir de ahí, `status` lo mueve la
  [automatización](automatizacion.md).
- Un buzón con correos guardados **no se puede borrar** (409): se
  desactiva (`PATCH` con `enabled: false`).

### Duplicados

Cada correo se identifica dentro de su buzón por su cabecera
**Message-ID** (o, si no la tiene, por una huella de remitente, fecha,
asunto y cuerpo). Aunque el mismo correo llegue dos veces, se reintente una
sincronización o el servidor IMAP renumere sus mensajes, se guarda **una
sola vez** (clave única en la BD, también si dos workers lo intentan a la
vez). El mismo correo en dos buzones distintos de la empresa sí se guarda en
cada uno.

### Errores y reintentos

| Qué pasa | Qué hace la plataforma |
|---|---|
| Error temporal (red, timeout, servidor caído) | El cursor **no avanza**; el job se reintenta 2 veces más (a los 30 s y 2 min) y, si sigue fallando, en la siguiente pasada del scheduler. Nada se pierde ni se duplica. |
| El servidor rechaza la contraseña / token revocado | El buzón pasa a `failing` con el motivo en `last_error` y **no se reintenta** (repetir logins fallidos puede bloquear la cuenta). Se reanuda al corregirlo y probarlo. |
| Un adjunto que el proveedor no puede entregar | Se marca `failed` con el motivo y se sigue con el resto del correo. |
| El proveedor invalida el cursor (p. ej. cambio de UIDVALIDITY en IMAP) | Nuevo punto de partida, se anota `resynced_at` y un aviso en el log (puede faltar correo intermedio). |
| Un correo concreto falla **siempre** al guardarlo (un dato imposible, un bug: el "mensaje envenenado") | Tras `MAIL_SYNC_SKIP_AFTER_FAILURES` intentos seguidos del **mismo** correo (5; 0 = nunca) se **aparta** y el buzón sigue con el resto. Queda en `mail_skipped_messages` (remitente, asunto, Message-ID y error, sin detalles internos), en el log ("Correo apartado", con el detalle) y en la alerta `CorreoApartado`; el panel avisa en "Buzones". El correo sigue en el buzón del cliente. Los errores de conexión y de credenciales nunca cuentan. |

Cada intento queda registrado en `mail_sync_states` (`last_error`,
`consecutive_failures`) y en el log (`Buzón sincronizado`, `Error al
sincronizar el buzón`, con `tenant_id`), consultable en Grafana/Loki.

### Probarlo en local

```bash
docker compose exec app php artisan mail:sync        # 1ª vez: fija el punto de partida
# Envía un correo al buzón demo (GreenMail, SMTP 127.0.0.1:3025, sin TLS)
# a soporte@demo.test, p. ej. desde Thunderbird o con swaks.
# En menos de un minuto aparece en la tabla emails:
docker compose exec app php artisan tinker --execute 'echo DB::table("emails")->pluck("subject");'
```

El buzón tiene que existir y estar `active` (créalo con el ejemplo de
[Conectar una cuenta IMAP/SMTP](#conectar-una-cuenta-imapsmtp) o desde el
panel; se prueba al guardarlo). El progreso de los jobs se ve en
Horizon (`http://localhost:8080/horizon`, cola `mail`).
