# Despliegue: staging y producción

Hay tres formas de levantar la plataforma:

| Entorno | Fichero | Para qué |
|---|---|---|
| **Local** | `docker-compose.yml` + `.env` | Desarrollar: el código entra por un volumen, Vite recompila al guardar, GreenMail hace de servidor de correo |
| **Staging** | `docker-compose.prod.yml` + `.env.staging` | El stack de producción entero en tu equipo o en el CI, en `https://localhost` (`scripts/staging-test.sh`) |
| **Producción** | `docker-compose.prod.yml` + `.env.production` | Un servidor con un dominio |

## Qué cambia en producción

- **El código va dentro de las imágenes** (`docker/php/Dockerfile`, etapas
  `production` y `web`): sin volúmenes del código, sin dependencias de
  desarrollo, OPcache sin comprobar ficheros y el panel ya compilado. Cada
  despliegue tiene **versión** (`aimail/app:<versión>`), así que se puede
  volver a la anterior sin construir nada.
- **Solo Caddy da a internet** (puertos 80 y 443): pide y renueva solo el
  certificado de Let's Encrypt, redirige `http://` a `https://` y bloquea
  `/internal` y `/metrics` (aunque tengan token). Laravel confía **solo** en
  la IP fija de Caddy para `X-Forwarded-For` (`TRUSTED_PROXIES`): la
  auditoría y los límites ven la IP real y nadie la puede falsear.
- **Prometheus, Alertmanager y Grafana solo en `127.0.0.1` del servidor**:
  se abren con un túnel SSH (`ssh -L 3000:localhost:3000 usuario@servidor`
  y `http://localhost:3000` en tu navegador). Horizon (`/horizon`) solo
  para los emails de `HORIZON_ALLOWED_EMAILS`.
- **Secretos obligatorios**: si falta uno, el compose no arranca. Lo que no
  se puede equivocar (`APP_ENV=production`, debug desactivado, cookies
  seguras, anti-SSRF de los buzones, IA real) va fijado en el compose, no en
  el `.env`. El token de `/metrics` ya no está escrito en la configuración
  de Prometheus: lo lee de un secreto.
- **Sin datos de demostración**: la primera empresa se crea con
  `tenant:create` (abajo).

## Variables

`scripts/init-env.sh <dominio>` crea `.env.production` a partir de
[`.env.production.example`](../.env.production.example) con **todos los
secretos aleatorios** y una `APP_KEY` nueva (nunca sobrescribe uno que ya
exista). Solo tienes que añadir `ANTHROPIC_API_KEY` y, si quieres avisos,
las `ALERT_*`. Guarda una copia del fichero en un gestor de contraseñas:
**sin la `APP_KEY` no se pueden descifrar las credenciales de los buzones**.

## Desplegar

En el servidor (Linux con Docker y Docker Compose, un dominio apuntando a
su IP y los puertos 80 y 443 abiertos):

```bash
git clone <repositorio> && cd AI-Mail-Automation-Platform
ANTHROPIC_API_KEY=sk-ant-... scripts/init-env.sh plataforma.tu-dominio.com
scripts/deploy.sh
docker compose -f docker-compose.prod.yml --env-file .env.production \
  run --rm app php artisan tenant:create "Mi Empresa" yo@mi-empresa.com --generate-password
```

Para actualizar: `git pull && scripts/deploy.sh`.
[`scripts/deploy.sh`](../scripts/deploy.sh) hace, en orden: construye las
imágenes de la versión nueva, pasa **`security:check --production`** con
ellas (no despliega una configuración insegura), hace una **copia de
seguridad verificada**, migra, arranca y espera a que todo esté sano, y pasa
[`scripts/smoke-test.sh`](../scripts/smoke-test.sh) (HTTPS, HSTS, cookies,
`/internal` y `/metrics` bloqueados, ai-service listo, Prometheus leyendo las
métricas). **Si la versión nueva no arranca o no pasa la comprobación,
vuelve sola a la anterior.** Se guardan las imágenes de las 3 últimas
versiones.

**Volver atrás:** `scripts/rollback.sh` (a la anterior) o
`scripts/rollback.sh <versión>` (ver `.deploy/history`). No toca la base de
datos: por eso **las migraciones tienen que funcionar con la versión
anterior del código** (añadir columnas o tablas; renombrar o borrar, en un
despliegue posterior). Si alguna vez no se puede, `.deploy/history` dice qué
copia se hizo justo antes de cada despliegue.

## Copias de seguridad

El contenedor `backup` ([`docker/backup/backup.sh`](../docker/backup/backup.sh))
copia cada día (`BACKUP_TIME`, 03:15 UTC) la base de datos (`pg_dump`) y los
ficheros (adjuntos y documentos), y **prueba cada copia restaurándola** en
una base de datos temporal (mismas tablas y migraciones que la original): una
copia que no se restaura bien se borra y no cuenta. Se guardan
`BACKUP_KEEP_DAYS` (14) días. Laravel publica la hora de la última copia
correcta y la alerta **`CopiaDeSeguridadAtrasada`** avisa si pasan más de
26 horas sin ninguna.

```bash
scripts/restore.sh                       # copias disponibles
scripts/restore.sh 20261031-031500       # restaurar (pide confirmación; antes hace una copia de lo actual)
scripts/backup-pull.sh usuario@servidor  # desde TU equipo: traerte las copias
```

Las copias se quedan en el servidor: si se pierde el servidor, se pierden
con él. Tráetelas con `scripts/backup-pull.sh` con regularidad y guárdalas
cifradas (llevan todos los datos de los clientes).

## Avisos de las alertas

Alertmanager manda las alertas de Prometheus por **email** (cualquier SMTP;
gratis con Gmail y una contraseña de aplicación) y/o **Telegram** (gratis:
un bot de @BotFather). Se configura con las `ALERT_*` de
`.env.production` ([`docker/alertmanager/start.sh`](../docker/alertmanager/start.sh)
escribe su configuración al arrancar; las contraseñas van en secretos). Agrupa
por alerta y empresa, repite las críticas cada hora y, si la app entera no
responde, no avisa además de todo lo que depende de ella. Sin `ALERT_*`
arranca igual y lo dice en el log (las alertas se siguen viendo en Grafana).

## Staging: probarlo todo sin servidor

```bash
scripts/staging-test.sh
```

Levanta el stack de producción en tu equipo (`https://localhost`, con el
certificado local de Caddy; necesita los puertos 80 y 443 libres, Docker,
`curl` y `python3`) y prueba de principio a fin: primer despliegue,
`tenant:create` y **login del panel por HTTPS**, **copia y restauración**
(lo creado después de la copia desaparece), **un aviso de Alertmanager que
llega por email** (a un GreenMail de pruebas), un segundo despliegue, el
**rollback** y un **despliegue roto que vuelve solo** a la versión anterior.
Al terminar lo borra todo (`STAGING_KEEP=1` para dejarlo levantado). Usa su
propio proyecto (`aimail-staging`): no toca tu entorno local. **El CI lo
ejecuta en cada push** (job `production`, unos 12 minutos: construye las imágenes desde cero).

## Pendiente: servidor real

Todo lo anterior está probado en staging y en el CI, pero la plataforma aún
no se ha desplegado en un servidor real. Requisitos y tareas pendientes para
hacerlo:

- VPS con al menos 4 GB de RAM (Ollama con bge-m3 usa ~1,5 GB) y un dominio.
- Cortafuegos con solo 22, 80 y 443; SSH solo con clave; actualizaciones
  automáticas del sistema.
- Copias de seguridad fuera del servidor, cifradas.
- Probar OAuth de Microsoft/Google y el webhook de Stripe con el dominio real.
