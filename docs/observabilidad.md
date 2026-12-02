# Observabilidad: métricas, logs y alertas

Cómo está funcionando la plataforma, en Grafana (**http://localhost:3000**,
`admin`/`admin`, carpeta **AI Mail Automation**; al entrar se abre el
General).

```
App (PHP-FPM + Horizon) ──► métricas en Redis ──► GET /metrics ──► Prometheus ──► Grafana
          │                                         (token)          (alertas)
          └──► log JSON ──► Promtail ──► Loki ─────────────────────────────────────►┘
```

## Dashboards

| Dashboard | Qué responde |
|---|---|
| **General** | ¿Cuántos emails llegan, cuántos se responden solos (%), cuántos van a una persona, cuánto tiempo se ahorra y cuánto cuesta la IA? ¿Qué espera ahora mismo a una persona o tiene error? Intenciones y volumen por empresa. |
| **Emails** | Entrada (personas vs automáticos), decisiones, tiempo hasta la decisión (mediana y p95), estado actual, respuestas enviadas solas / por personas / fallidas y cada buzón (fallos seguidos, último éxito). |
| **IA** | Peticiones por uso (clasificación, agente, búsqueda, indexado), % de errores, latencia p95, tokens, intenciones, distribución de la confianza, herramientas y cómo terminan las ejecuciones del agente. |
| **Costes** | Gasto del periodo, de 24 h y de 30 días, por día, por uso, por modelo y por empresa; coste medio por email. Cuadra con `ai_requests.cost_usd`. |
| **Errores** | Alertas disparadas, errores ahora y su evolución, trabajos fallidos y reintentos, y los **logs** de error y aviso (Loki). |
| **Rendimiento** | HTTP (peticiones, duración, rutas más lentas), colas, duración de los trabajos, latencia de la IA, PostgreSQL y Redis. |
| **ai-service** | El microservicio: emails procesados y fallidos, reintentos, decisión recomendada, tiempo por email, latencia y tokens del modelo, mensajes sin leer, resultados aplicados en Laravel y sus logs. |
| **Planes y suscripciones** | Empresas por plan y estado, uso de cada límite, pruebas que terminan, altas y avisos de Stripe. |

Los dashboards de negocio se filtran por **Empresa**. El **tiempo ahorrado** es una estimación:
respuestas enviadas solas × "Minutos por respuesta manual" (variable del
General, 5 por defecto). Los dashboards están en
[`docker/grafana/dashboards/`](../docker/grafana/dashboards/): se pueden editar
en Grafana, pero al reiniciar manda el fichero (para guardar un cambio:
*Export → JSON* y sustituir el fichero).

## Métricas

La app expone sus métricas en `GET /metrics` (formato de Prometheus),
**solo con el token** de `METRICS_TOKEN` (`Authorization: Bearer …`; sin él,
404: las métricas revelan volumen y costes de cada empresa). Prometheus las
lee cada 15 s a través de nginx y guarda **400 días**.

- **Acumuladas** (prefijo `aimail_`, guardadas en Redis para que PHP-FPM y
  los workers de Horizon sumen en los mismos contadores): emails guardados,
  cambios de estado, tiempo hasta la decisión, respuestas enviadas/fallidas,
  sincronizaciones; peticiones a la IA con tokens, coste y latencia,
  clasificaciones (intención, confianza), herramientas, ejecuciones del
  agente; peticiones HTTP (por **plantilla** de ruta, nunca la URL) y
  trabajos de cola.
- **Estado actual** (se calcula en cada lectura): emails por estado, buzones
  y su sincronización, documentos, tamaño de las colas.
- Salen de los **mismos registros de auditoría** (`emails`, historial de
  estados, `ai_requests`, `ai_tool_calls`, `ai_agent_runs`…) mediante
  observers: el código de negocio no sabe nada de Prometheus. Todas están
  declaradas en un único catálogo
  ([`app/Observability/Metrics.php`](../app/Observability/Metrics.php)) y
  registrar una métrica **nunca rompe** el procesamiento (si Redis falla,
  aviso en el log y se sigue).

> `increase()` de Prometheus no cuenta la primera aparición de una serie:
> con datos de prueba recién creados, los totales pueden salir algo por
> debajo de la BD. La cifra exacta está siempre en el panel y en la BD.

## Logs

Además del log de texto (`storage/logs/laravel-AAAA-MM-DD.log`, para
`tail -f`), Laravel escribe el mismo log **en JSON** (canal `json`,
`LOG_STACK=daily,json`) y Promtail lo envía a Loki con el nivel como
etiqueta. Cada petición lleva un **`request_id`** (también en la cabecera
`X-Request-Id`) que aparece en todos sus logs y en los de los trabajos que
encola. En Grafana → *Explore* → Loki:

```
{job="laravel", level="ERROR"} | json
{job="laravel"} | json | extra_tenant_id="1"
{job="laravel"} | json | extra_request_id="<id>"
```

## Alertas

Reglas de Prometheus en
[`docker/prometheus/alerts.yml`](../docker/prometheus/alerts.yml), con
**pruebas** en `alerts.test.yml` (`promtool test rules`, también en el CI).
Se ven en http://localhost:9090/alerts y en el dashboard **Errores**.

| Grupo | Alertas | Qué vigila |
|---|---|---|
| Plataforma | `MetricasNoDisponibles`, `AlertmanagerCaido`, `CopiaDeSeguridadAtrasada`, `EstadoNoDisponible`, `TrabajosDeColaFallando`, `ColaAtascada`, `ErroresHttp5xx` | App caída o sin métricas, avisos y copias de seguridad, colas y errores 5xx. |
| Correo | `BuzonAtascado`, `BuzonSinSincronizar`, `CorreoApartado`, `EmailsConError`, `RevisionHumanaAcumulada`, `CasoSinAtender` | Buzones que no sincronizan, correos que no se pueden importar, emails con error y casos que esperan demasiado a una persona. |
| IA | `IAConErrores`, `GastoIAPorHoraAlto`, `IAFrenadaPorLimites` | Tasa de errores, gasto por hora y emails frenados por el control de gasto. |
| ai-service | `ServicioIANoResponde`, `ConsumidorIAParado`, `ColaIAAtascada`, `EmailsIAFallidos`, `ResultadoIAEmpresaIncorrecta`, `ReanudacionIARechazada`, `ResultadosIAEnColaDeErrores` | Disponibilidad del microservicio, mensajes atascados y cualquier resultado que no cuadre con su empresa (críticas). |
| SaaS | `PruebaTerminaPronto`, `EmpresaEnElLimiteDeIA`, `PagoDeSuscripcionFallido`, `AvisosDeStripeConFirmaMala` | Pruebas que terminan, cuotas agotadas, pagos fallidos y webhooks con firma inválida. |

Cada regla lleva su descripción (qué mirar) en `alerts.yml`. En local las
alertas se ven en Prometheus y Grafana; en producción **Alertmanager** las
envía por email o Telegram ([despliegue.md](despliegue.md#avisos-de-las-alertas)).
Al cambiar un umbral, actualiza también sus pruebas.

## Probarlo sin gastar en IA

Con `AI_SERVICE_LLM_PROVIDER=simulated` en `.env` (y `docker compose up -d
ai-service` para que lo lea) la IA responde con reglas por palabras clave,
sin API ni coste: clasifica, consulta pedidos y la plataforma decide y
envía como con Claude. Su modelo se llama `simulated` y tiene un **precio
ficticio** para que se vean costes en Grafana. Envía unos
cuantos correos por SMTP a `soporte@demo.test` (GreenMail, `127.0.0.1:3025`,
cada uno con su `Message-ID`, o se tomarán por duplicados) y en un par de
minutos los verás en los dashboards.
