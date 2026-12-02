# SaaS: planes, cobro y altas

Cada empresa tiene un **plan** con límites, paga (si se quiere) con
**Stripe** y puede darse de alta sola desde la web. Para las empresas está la
[guía para empresas](guia-empresas.md); aquí, lo que necesita saber
quien opera la plataforma.

## Planes y límites

Los planes están en [`config/plans.php`](../config/plans.php) (cambiar uno es un
cambio en git):

| Plan | Precio orientativo | Emails con IA/mes | Buzones | Usuarios | Documentos |
|---|---|---|---|---|---|
| `trial` (Prueba) | gratis, 14 días | 200 | 1 | 3 | 20 |
| `starter` (Inicial) | 49 €/mes | 1.000 | 2 | 5 | 50 |
| `business` (Empresa) | 149 €/mes | 5.000 | 5 | 20 | 200 |
| `enterprise` (A medida) | a medida | sin límite | sin límite | sin límite | sin límite |

Cada plan tiene además un **tope de gasto de IA al mes** (5, 30 y 150 $),
que la empresa ve como "capacidad de IA" en porcentaje: los importes en
dólares solo los ve el operador (Grafana y comandos).

- **Buzones, usuarios, documentos:** al llegar al límite, añadir otro da
  **402** con el motivo ("Tu plan «Prueba» permite 3 usuarios…").
- **IA:** con la cuota del mes agotada, o sin suscripción válida (prueba
  terminada, cancelada, o pago fallido más de `SAAS_PAST_DUE_GRACE_DAYS`), los
  emails **se siguen guardando** y van a revisión humana **sin llamar a la
  IA**, con el motivo en el historial. Se suma al freno diario de seguridad
  (`ai:budget`).
- El uso del mes sale de **contadores** (`tenant_usage`): borrar correos no
  libera cuota. Reprocesar un email cuenta otra vez (se paga otra vez).
- Las empresas creadas antes de existir los planes están en `enterprise`.

```bash
docker compose exec app php artisan tenant:plan acme                                  # plan, estado y uso
docker compose exec app php artisan tenant:plan acme --plan=business --status=active  # asignar a mano
docker compose exec app php artisan tenant:create "Acme" ana@acme.com --plan=trial --trial-days=30 --generate-password
```

## Cobro con Stripe

Sin `STRIPE_SECRET` el cobro está apagado y los planes los asigna el operador
con `tenant:plan` (por ejemplo, para quien paga por transferencia). Para
activarlo (primero en **modo de pruebas**, sin dinero real):

1. En Stripe, crea un producto por plan de pago con un precio mensual y
   copia su id (`price_…`) en `STRIPE_PRICE_STARTER` y `STRIPE_PRICE_BUSINESS`.
2. Copia la clave secreta (`sk_test_…`) en `STRIPE_SECRET`.
3. Crea un webhook a `https://<tu dominio>/api/v1/webhooks/stripe` con los
   eventos `checkout.session.completed`, `customer.subscription.created`,
   `customer.subscription.updated`, `customer.subscription.deleted` e
   `invoice.payment_failed`, y copia su secreto (`whsec_…`) en
   `STRIPE_WEBHOOK_SECRET`.
4. En el portal del cliente de Stripe, permite cambiar de plan entre esos
   precios, cambiar la tarjeta y cancelar.

En local, el webhook se prueba con la CLI de Stripe (`stripe listen
--forward-to localhost:8080/api/v1/webhooks/stripe`, que da su propio
`whsec_`).

Cómo funciona: el propietario pulsa **Contratar** → página de pago de Stripe
(la tarjeta nunca pasa por nuestro servidor) → Stripe avisa por el webhook
y el plan se activa. Cada aviso se **comprueba con la firma** (HMAC con el
secreto, máx. 5 min de antigüedad), se aplica **una sola vez** (tabla
`billing_events`) y **en orden** (un aviso más antiguo que el último aplicado
se descarta). La empresa sale de los metadatos que pusimos en el pago; un
aviso para una empresa que ya tiene otro cliente de Stripe no se aplica. Quien
ya paga cambia de plan en el **portal** de Stripe, nunca con una segunda
suscripción.

## Alta desde la web

Apagada por defecto. Con `SAAS_SIGNUP_ENABLED=true` aparece "Pruébalo gratis"
en la pantalla de entrada (`/registro`): se crea la empresa en prueba y su
propietario, que **no puede entrar hasta confirmar el email** con un enlace
firmado (24 h). La respuesta es la misma exista o no el email (si ya tiene
cuenta, a su dueño le llega un aviso): no se puede averiguar qué emails están
registrados. Límite de 5 altas por hora e IP y 3 por email. Necesita el
correo de la plataforma configurado (`MAIL_*`; `security:check` lo
comprueba). En local, con `MAIL_MAILER=log`, el enlace sale en
`storage/logs`.

## Métricas y alertas

Dashboard **Planes y suscripciones** en Grafana (empresas por plan y estado,
uso de cada límite, pruebas que terminan, avisos de Stripe) y alertas
`PruebaTerminaPronto`, `EmpresaEnElLimiteDeIA`, `PagoDeSuscripcionFallido` y
`AvisosDeStripeConFirmaMala`.
