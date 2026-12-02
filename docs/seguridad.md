# Seguridad

Resumen de las amenazas consideradas y cómo se mitigan. La mayor parte del
código está en [`app/Security/`](../app/Security/); el aislamiento entre
empresas, en [arquitectura.md](arquitectura.md#multi-tenant).

| Riesgo | Protección |
|---|---|
| Ver o modificar datos de otra empresa | Empresa siempre desde el usuario autenticado, consultas filtradas que fallan cerradas, 404 ante recursos ajenos y tests de aislamiento ([arquitectura.md](arquitectura.md#multi-tenant)) |
| Robo de credenciales de buzones e integraciones | Cifradas con la `APP_KEY`, nunca en respuestas, logs ni auditoría |
| SSRF: un usuario apunta un buzón o una integración a la red interna | Validación del host al guardar **y** al conectar, con la IP fijada (sin *DNS rebinding*); metadatos de la nube bloqueados **siempre**, también en local |
| *Prompt injection* en un email o un documento | El contenido va como dato delimitado y neutralizado; si se sospecha, el email va a una persona sin agente; la IA solo usa herramientas de lectura con empresa y cliente fijados por el backend |
| HTML malicioso en un email | Saneado en el servidor y mostrado en un `iframe` aislado sin scripts ni imágenes remotas |
| No saber quién cambió algo | **Registro de auditoría** inmutable (página "Auditoría" del panel) |
| Una sesión o un token robados | Cambiar la contraseña cierra **todas** las demás sesiones y tokens; "cerrar las demás sesiones" sin cambiarla |
| Contraseñas débiles o filtradas | Mínimo 10 caracteres y, en producción, rechazo de las que aparecen en filtraciones (Have I Been Pwned, k-anonimato) |
| Alguien inunda un buzón y dispara el gasto de IA | **Presupuesto diario por empresa** y **máximo de emails por remitente**; superados, el email va a una persona sin llamar a la IA |
| La IA envía algo que no debía | **Revisión del texto** antes de enviar sola: promesas falsas, detalles internos, enlaces o direcciones ajenos, pedidos o importes inventados |
| XSS, clickjacking, versiones expuestas | **Cabeceras de seguridad y CSP** en el panel y la API; nginx y PHP sin versión |
| Secretos en los logs | Contraseñas, tokens y claves ocultos (`[oculto]`) en todos los canales; trazas sin argumentos |
| Guardar datos personales para siempre | **Retención** (borrado automático cada noche) y **derecho de supresión** |
| Servicios internos accesibles desde la red | Todos los puertos solo en `127.0.0.1`; Grafana sin acceso anónimo |
| Una regresión futura | **Tests de arquitectura** y auditoría de dependencias en el CI |

## Registro de auditoría

Cada acción de una persona queda en la tabla `audit_logs`: quién (y una
copia de su email, por si después se borra el usuario), sobre qué, qué
cambió (antes → después), desde qué IP y navegador, y el `request_id` de
la petición (con él se encuentran sus logs en Loki). Se registran inicios
y cierres de sesión, **intentos fallidos** (en la empresa de la cuenta
atacada), usuarios, empresa, buzones (incluida la conexión por OAuth),
ajustes de la IA, documentación, emails borrados y la retención.

- **Nunca guarda secretos:** las contraseñas salen como `[oculto]` (se
  sabe que cambiaron, nunca cuál era).
- **Inmutable:** la aplicación no puede modificar ni borrar un registro, y
  un *trigger* de PostgreSQL rechaza cualquier `UPDATE`, también con SQL
  directo. Solo la retención borra lo antiguo (730 días).
- **Quién lo ve:** propietario y administrador (`audit.view`), solo de su
  empresa. Los intentos de login con un email que no existe no tienen
  empresa: solo los ve el operador en la BD.

## Cuentas

"Mi cuenta" (menú del usuario, arriba a la derecha) permite cambiar la
contraseña y cerrar la sesión en los demás dispositivos. Ambas cosas
piden la contraseña actual (una sesión robada no basta) y tienen un límite
de 6 intentos por minuto. Cada sesión del panel guarda una huella de la
contraseña: al cambiarla, las demás sesiones dejan de valer en su
siguiente petición y los tokens de API se revocan. Si un administrador
cambia la contraseña de otra persona, también se revocan sus tokens.

## Freno del gasto de IA

Antes de enviar un email a la IA se comprueba:

- **Presupuesto diario de la empresa** (10 $ por defecto,
  `AI_TENANT_DAILY_BUDGET_USD`): suma del coste de sus peticiones de IA
  desde las 00:00. Lo decide el operador, no la empresa:
  `php artisan ai:budget <empresa> --daily=25` (o `default`).
- **Emails de un mismo remitente que pasaron por la IA en 24 h** (20,
  `AI_MAX_EMAILS_PER_SENDER`), sin distinguir mayúsculas.

Si se supera alguno, el email va a revisión humana **sin llamar a la IA**
y con el motivo en su historial; la alerta `IAFrenadaPorLimites` avisa al
operador. Es un freno, no un tope exacto: un email que ya está en marcha
termina (y cada uno tiene su propio límite de gasto). Los límites del
[plan](saas.md#planes-y-límites) se aplican además, en el mismo punto.

## Revisión del texto antes de enviar sola

Además de las reglas de envío (intención, confianza, destinatario), el
texto que redactó la IA se compara con lo que realmente tenía delante (el
email y lo que devolvieron sus herramientas). La respuesta va a una persona
si:

- promete que **una persona revisará el caso** (sería falso si sale sola);
- contiene **detalles internos** (nombres de herramientas, etiquetas del prompt);
- incluye **enlaces** que no son de la empresa ni de sus datos. Los que
  venían en el email del cliente no cuentan: así un atacante no consigue
  que la empresa reenvíe su enlace de phishing;
- menciona **direcciones de email** ajenas al cliente y a la empresa;
- cita **números de pedido o importes** que no aparecen en ningún sitio
  (alucinaciones);
- está vacía o es demasiado larga.

Son comprobaciones sin coste (no llaman a la IA). Probadas con las
respuestas reales de Claude: paran las 5 que
prometían una revisión humana y dejan pasar las 5 que sí se enviaron.

## Retención y derecho de supresión

- **Cada noche (03:30)** `data:prune` borra los emails más antiguos que la
  retención de su empresa (365 días por defecto, `RETENTION_EMAILS_DAYS`;
  cada empresa elige entre 30 y 3650 en "Empresa y usuarios") y la
  auditoría de más de 730 días (`RETENTION_AUDIT_DAYS`).
- Borrar un email elimina también sus destinatarios, adjuntos (también
  **los ficheros del disco**), respuestas e historial. De los registros de
  IA se borra el contenido (respuesta, argumentos y resultados de
  herramientas) y se conservan tokens y costes. Nunca se borra un email
  que se está procesando o enviando.
- **Derecho de supresión:** `php artisan data:forget-address <empresa>
  <email> --force` borra todo lo de una persona (como remitente o
  destinataria). Sin `--force`, solo dice cuántos emails hay. En el panel,
  propietarios y administradores pueden borrar un email desde su detalle.
- En la auditoría de estos borrados no queda ningún dato del cliente: del
  email, solo el dominio del remitente; de la dirección olvidada, su hash.

## Infraestructura

- **Todos los puertos se publican solo en `127.0.0.1`.** Para abrir la app
  a la red local: `APP_BIND=0.0.0.0`. Prometheus y Loki no tienen usuario
  ni contraseña: no deben salir de la máquina.
- **Grafana** sin registro ni acceso anónimo, sin avatares externos ni
  llamadas a grafana.com. Su contraseña (`GRAFANA_PASSWORD`) solo se aplica
  la primera vez que arranca; para cambiarla después:
  `docker compose exec grafana grafana cli admin reset-admin-password <nueva>`.
- **Detrás de un proxy con HTTPS** (producción): `TRUSTED_PROXIES` con sus
  IPs, para que la auditoría y los límites vean la IP real del cliente.
  Sin eso, una cabecera `X-Forwarded-For` falsa se ignora.
- **Antes de desplegar:** `php artisan security:check --production`
  revisa debug, HTTPS, cookies, contraseñas por defecto, token de
  métricas, IA simulada, anti-SSRF, proxies y caducidad de tokens, y sale
  con error si algo falla.
- `MAIL_CONNECTIONS_ALLOW_PRIVATE_HOSTS=true` (necesario en local para
  GreenMail) **solo funciona en `local` y en los tests**, y ni siquiera
  así permite los metadatos de la nube (`169.254.169.254`).

## Prueba de ataques contra el stack

Con un script de `curl` contra nginx (como un navegador o un cliente de la
API), todo dio el resultado esperado:

| Ataque | Resultado |
|---|---|
| Un usuario de otra empresa lee, pide el HTML o borra un email | 404 (igual que si no existiera); su búsqueda no encuentra nada ajeno |
| Un agente consulta la auditoría | 403 |
| 6 intentos de contraseña en un minuto | 429 en el sexto; los fallidos, en la auditoría de la empresa |
| Buzón apuntando a `169.254.169.254`, `::ffff:169.254.169.254`, `fe80::1` o `0.0.0.0` | 422 "dirección interna" (**antes, en local, se aceptaba**: corregido) |
| `/metrics` sin token o con uno falso | 404 |
| Un intruso con la contraseña filtrada entra por el panel y por la API; la víctima cambia la contraseña | La sesión y el token del intruso dejan de valer; la de la víctima sigue |
| Contraseña de 8 caracteres | 422 |
| Cabeceras del panel | CSP, `X-Frame-Options: DENY`, sin `X-Powered-By` ni versión de nginx |
| `X-Forwarded-For` falso | Ignorado: la auditoría registra la IP real |
