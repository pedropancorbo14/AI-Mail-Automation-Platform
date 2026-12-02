# Panel de administración

SPA de **Vue 3 + TypeScript + Naive UI** dentro de este mismo repositorio
([`resources/js/panel/`](../resources/js/panel/)), compilada con Vite y servida
por Laravel en `/`. Cada empresa ve y gestiona **solo lo suyo**.

| Sección | Qué hace | Permiso |
|---|---|---|
| **Resumen** | Emails del periodo (7/30/90 días), respondidos solos y % de automatización, los que esperan a una persona, con error, ignorados, respuesta media de la IA, intenciones más frecuentes, estados y "necesitan atención" | `emails.view` |
| **Revisión** | Bandeja de lo que espera a una persona (con su número en el menú) e historial de decisiones ([revisión humana](automatizacion.md#revisión-humana-human-in-the-loop)) | `emails.view` / `emails.review` |
| **Emails** | Listado con filtros (estado, intención, buzón, texto, fechas; guardados en la URL) | `emails.view` |
| Detalle del email | Mensaje (texto o formato original aislado), adjuntos, clasificación, **respuesta propuesta** con los motivos de revisión, **historial de estados** y **lo que hizo la IA** (cada paso y cada herramienta con lo que consultó y lo que vio) | `emails.view` |
| **Buzones** | Añadir IMAP (con **autodetección** y la opción de copia en «Enviados»), conectar Microsoft 365 / Gmail (OAuth), probar, editar, desactivar, eliminar, elegir las **carpetas** que se revisan y avisos de correos que no se pudieron importar | `mail_connections.view` / `.manage` |
| **Documentación** | Subir, reindexar y eliminar documentos (se refresca mientras indexa) y **probar la búsqueda**: lo que encontraría la IA, con su fuente | `documents.view` / `.manage` |
| **Pedidos** | Importar pedidos por CSV (plantilla, errores por fila, todo o nada), buscar y borrarlos ([pedidos por CSV](integraciones.md#pedidos-por-csv)) | `orders.view` / `.manage` |
| **Integraciones** | Conectar el sistema propio de la empresa (pedidos, facturas, citas) y la tienda WooCommerce, probar y desconectar; qué fuente de pedidos gana | `integrations.view` / `.manage` |
| **Ajustes de la IA** | Modo (`off` / `draft` / `auto`, con confirmación), intenciones que se responden solas, herramientas del agente | `tenant.view` / `automation.manage` |
| **Empresa y usuarios** | Nombre de la empresa, retención de los emails, usuarios y roles | `tenant.view`, `users.*` |
| **Auditoría** | Registro inmutable de lo que hizo cada persona, con filtros ([seguridad.md](seguridad.md#registro-de-auditoría)) | `audit.view` |
| **Plan y uso** | Plan, suscripción, uso del mes frente a los límites y contratación ([saas.md](saas.md)) | `tenant.view` / `billing.manage` |
| Mi cuenta | Cambiar la contraseña y cerrar las demás sesiones | — |

Lo que el rol no permite no se muestra; aun así, **la API comprueba
siempre los permisos** (la interfaz solo es comodidad).

**Costes y tokens de la IA no aparecen en el panel ni en su API**: son
información del operador de la plataforma (tu margen, tus proveedores), no
de las empresas cliente. Se consultan en **Grafana** (dashboard Costes) y,
por consola, en `ai:trace`. Un test recorre las respuestas
de la API del panel y falla si aparece cualquier campo de coste o tokens.

## Seguridad del panel

- **Sesión por cookie** de Sanctum (`POST /api/v1/auth/session`), httpOnly
  y con CSRF; nunca se guarda un token en el navegador (un XSS no podría
  llevárselo). Tras el login solo se vuelve a rutas internas del panel.
- El **HTML de los emails** (que escribe cualquiera) se limpia en el
  servidor con HTMLPurifier y se muestra en un `iframe` aislado
  (`sandbox` sin scripts ni acceso al panel, CSP que bloquea conexiones e
  **imágenes remotas**: píxeles de rastreo).
- Los **adjuntos** se descargan siempre como fichero, nunca se abren en el
  navegador.
- La **autodetección** de buzones consulta servidores de un dominio que
  escribe el usuario: solo HTTPS, IPs comprobadas por la protección
  anti-SSRF y fijadas en la conexión (sin *DNS rebinding*), sin
  redirecciones, con tiempo y tamaño máximos.

## Autodetección de buzones

Al escribir el email (o con "Detectar configuración") se proponen
servidor, puerto y cifrado de IMAP y SMTP, como hace Thunderbird:

1. Base de datos pública de Thunderbird (ISPDB).
2. Autoconfig del propio dominio.
3. Registros DNS SRV.
4. Nombres habituales (`imap.`, `smtp.`, `mail.`): es una suposición.

Si el dominio usa **Microsoft 365 o Google** (por sus MX) avisa de que es
mejor "Conectar Microsoft 365 / Gmail". El buzón se **prueba al guardarlo**.

## Desarrollo

```bash
docker compose logs -f vite                      # el servidor de Vite recompila al guardar
docker compose exec vite npm run typecheck       # tipos (vue-tsc)
docker compose exec vite npm test                # tests (Vitest + @vue/test-utils)
docker compose run --rm vite npm run build       # compilar para producción (public/build)
```

- Rutas en [`router.ts`](../resources/js/panel/router.ts) (con `meta.permission`)
  y entradas del menú en [`menu.ts`](../resources/js/panel/menu.ts).
- Cliente de la API en [`api/http.ts`](../resources/js/panel/api/http.ts)
  (cookie CSRF, errores `ApiError` con `fieldError()`, sesión caducada → login).
- Textos de estados, intenciones y herramientas en español en
  [`utils/labels.ts`](../resources/js/panel/utils/labels.ts).
