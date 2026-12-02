# Integraciones con los sistemas de la empresa

La IA consulta pedidos, facturas y citas **solo del cliente que escribe** y
**solo en modo lectura**, mediante las herramientas del servidor MCP
(`ai-mcp`). De dónde salen esos datos se configura por empresa en
**Integraciones** del panel (`integrations.view` para todos los roles,
`integrations.manage` para propietario y administrador).

Una empresa sin ninguna integración funciona igual: la IA responde con su
documentación y pasa a una persona lo que dependa de un dato que no tiene.

| Fuente | Para quién | Datos |
|---|---|---|
| **Sistema propio** (API estándar) | Empresas con ERP o programa a medida | Pedidos, facturas y/o citas |
| **WooCommerce** | Tiendas WordPress | Pedidos |
| **CSV** | Empresas sin sistema conectable (un Excel) | Pedidos |

Para los pedidos manda el **sistema propio**, después **WooCommerce** y por
último el **CSV**. Si la empresa no tiene nada configurado, el servidor MCP
usa los datos de demostración por el *slug* de la empresa
(`ai-service/src/ai_service/mcp_server/data/`), que existen para "Empresa
Demo" y "Clínica Demo".

## Reglas comunes

- **Solo el cliente que escribe:** empresa y remitente los pone el backend,
  nunca el modelo. Un pedido de otra persona se responde igual que uno que no
  existe, y el servidor MCP vuelve a comprobar que cada dato es del cliente
  aunque el sistema de la empresa no filtre bien.
- **Credenciales cifradas** con la `APP_KEY` (`tenant_integrations`), nunca en
  respuestas, auditoría ni logs. Solo las recibe el servidor MCP por una ruta
  interna con token (`AI_SERVICE_DATA_TOKEN`).
- **Anti-SSRF en los dos lados:** HTTPS obligatorio, sin usuario, parámetros
  ni `#` en la URL, y el host no puede resolver a la red interna (Laravel al
  guardar, con la IP fijada en la conexión; el servidor MCP antes de cada
  petición, por si cambia el DNS). Las direcciones de enlace local (metadatos
  de la nube) se rechazan siempre; HTTP y hosts privados solo en local.
- **Se prueba al guardar** (y con "Probar conexión") y el motivo de un fallo
  se ve en el panel ("rechazó la clave", "no tiene la ruta /v1/orders"…).
- **Un sistema caído no es "no encontrado":** la IA recibe un error legible y
  el email va a revisión humana.

## Sistema propio: la API estándar

El informático de la empresa publica una API de solo lectura que sigue el
contrato de [`contracts/integrations/`](../contracts/integrations/README.md)
(OpenAPI + JSON Schema, con ejemplos válidos e inválidos). La empresa guarda
la dirección y la clave en **Integraciones → Tu propio sistema** e indica qué
partes ofrece: pedidos, facturas y/o citas (una clínica conecta solo su
agenda).

## WooCommerce

**Integraciones → Tienda WooCommerce**: dirección de la tienda y unas claves
de API de **solo lectura** (WooCommerce → Ajustes → Avanzado → API REST). En el
panel solo se ve el final de la *consumer key*.

- Pedidos con estado, productos e importes; transportista y seguimiento si la
  tienda usa el plugin *Shipment Tracking*. WooCommerce no trae facturas.
- Estados: `pending`/`on-hold`/`failed` → pendiente de pago, `processing` →
  en preparación, `completed` → enviado (WooCommerce no sabe si se entregó),
  `cancelled`, `refunded` → devuelto.
- Un pedido se busca por su **número visible** entre los últimos 100 del
  cliente, siempre con su email exacto.

## Pedidos por CSV

**Pedidos → Importar CSV** (`orders.manage`; los agentes los consultan con
`orders.view`), con plantilla descargable.

- Pensado para un Excel en español: separador `;` o `,`, UTF-8 o
  Windows-1252, cabeceras en español o inglés ("Nº pedido", "Email",
  "Estado"…), decimales con coma, fechas `dd/mm/aaaa` y productos como
  `2x Silla roble; 1x Mesa`.
- **Todo o nada:** con una fila mal no se importa nada y se indica el error
  de cada fila. Volver a subir el fichero actualiza por número de pedido.
- Laravel los guarda en `customer_orders` y los sirve al servidor MCP con la
  misma API estándar, por una ruta interna.
- Importar y borrar quedan en la auditoría (sin datos de clientes);
  `data:forget-address` borra también los pedidos de esa persona.

## Probarlo en local

**Citas:** `php artisan db:seed --class=ClinicDemoSeeder` crea "Clínica Demo"
(`clinica@example.com` / `password`) con las herramientas de citas activadas
y sus citas de demostración. Un email de `maria@cliente.test` preguntando
"¿a qué hora es mi cita?" se contesta con su cita; pedir cambiarla o
cancelarla va a revisión humana.

**WooCommerce** (WordPress y WooCommerce reales en Docker; no arranca con el
stack):

```bash
docker compose -f docker-compose.yml -f docker-compose.woocommerce.yml up -d woocommerce
docker compose -f docker-compose.yml -f docker-compose.woocommerce.yml run --rm woocommerce-cli
```

El script ([`docker/woocommerce/setup.sh`](../docker/woocommerce/setup.sh),
idempotente) crea pedidos de prueba e imprime unas claves de API fijas. En el
panel: dirección `http://woocommerce` y esas claves (HTTP y host privado solo
valen en local).

**Herramientas a mano:**

```bash
docker compose exec app php artisan ai:tools 1 --enable=get_order --enable=get_customer_orders
docker compose exec ai-service ai-service-tool --list
docker compose exec ai-service ai-service-tool get_order --tenant 1 --customer cliente@cliente.test --args '{"order_number":"45821"}'
```
