# Kubernetes

El microservicio (worker `ai-service` y servidor MCP `ai-mcp`) tiene
manifiestos de Kubernetes; Laravel se despliega con Docker Compose
([despliegue](../../docs/despliegue.md)). En producción ambos comparten Redis
y PostgreSQL. El CI despliega en un clúster **kind** en cada push y pasa una
prueba de humo de punta a punta.

```
deploy/k8s/
├── base/                 Namespace, ServiceAccounts, Deployments, Services, NetworkPolicies, ConfigMap
├── overlays/local/       kind / k3s / Docker Desktop: Redis y PostgreSQL de pruebas, IA simulada
├── overlays/production/  2 réplicas, PDB, reparto entre nodos, imagen versionada, secretos fuera del repo
└── smoke-test/           Job que hace de Laravel y comprueba el flujo completo
```

Se usa **Kustomize** (incluido en `kubectl`): YAML normal con overlays por
entorno, sin lenguaje de plantillas. Helm compensaría si el servicio se
distribuyera a terceros. Los overlays leen SQL compartido de `contracts/`,
fuera de su carpeta, por eso se renderizan con
`--load-restrictor LoadRestrictionsNone`.

## Qué fija la base

- **Pod Security `restricted`** en el namespace `aimail-ai`: el API server
  rechaza pods con root, capacidades o sin seccomp. Todos los pods (también
  Redis y PostgreSQL de pruebas) corren sin root, con el sistema de archivos
  de solo lectura y sin token de la API montado.
- **Sondas:** `startupProbe` y `livenessProbe` sobre `/health`;
  `readinessProbe` sobre `/ready` (Redis, latido de los consumidores,
  checkpoints).
- **Despliegues sin cortes:** `maxUnavailable: 0` y 60 s de gracia; lo que un
  pod deje a medias lo reclama otra réplica con `XAUTOCLAIM`.
- **Escalado horizontal sin coordinación:** cada réplica es un consumidor del
  mismo grupo de Redis Streams.
- **Red denegada por defecto:** `ai-mcp` solo recibe de `ai-service` y solo
  sale a Laravel; `ai-service` recibe de Prometheus y de Laravel (API interna)
  y sale a `ai-mcp`, Redis, PostgreSQL, Ollama y HTTPS (Anthropic). Redis,
  PostgreSQL y Ollama se permiten por puerto porque en producción están fuera
  del namespace.
- `ai-mcp` con una réplica (los tickets de demostración viven en memoria) y
  sin acceso a la clave de Anthropic ni a Redis.
- ConfigMap generado con hash (cambiar un valor reinicia los pods); los
  secretos, en `ai-service-secrets`, los pone cada overlay.

## Producción

`overlays/production`: 2 réplicas del worker repartidas entre nodos,
**PodDisruptionBudget** `minAvailable: 1`, imagen de un registro con versión
fija (`kustomize edit set image`) y el Ollama de la plataforma. El Secret no
está en el repositorio: se crea con las claves de `secrets.example.env` (o con
el gestor de secretos del clúster).

```bash
kubectl -n aimail-ai create secret generic ai-service-secrets --from-env-file=secrets.env
kubectl kustomize --load-restrictor LoadRestrictionsNone \
  ai-service/deploy/k8s/overlays/production | kubectl apply -f -
```

El escalado es manual (`replicas`): la CPU no sirve como señal porque el
worker casi siempre espera a la IA. Cuando haya volumen, lo adecuado es
**KEDA** escalando por los mensajes pendientes del stream.

## Probarlo en local con kind

Requisitos: Docker, [kind](https://kind.sigs.k8s.io/) y `kubectl` (en
Windows: `winget install Kubernetes.kind Kubernetes.kubectl`). Desde la raíz
del proyecto:

```bash
kind create cluster --name aimail --image kindest/node:v1.33.1
docker build -t aimail/ai-service:dev ai-service
kind load docker-image aimail/ai-service:dev --name aimail
kubectl kustomize --load-restrictor LoadRestrictionsNone ai-service/deploy/k8s/overlays/local | kubectl apply -f -
kubectl -n aimail-ai rollout status deploy/redis deploy/postgres deploy/ai-mcp deploy/ai-service
kubectl apply -k ai-service/deploy/k8s/smoke-test
kubectl -n aimail-ai wait --for=condition=complete job/ai-service-smoke-test --timeout=180s
kubectl -n aimail-ai logs job/ai-service-smoke-test
```

La prueba de humo publica un `email.received.v1` ("¿cuándo llega mi
pedido?") y espera su `email.processed.v1`: debe consultar la lista de
pedidos (plan), pedir el detalle del más reciente (redactor) y recomendar
`auto_send`. Es independiente de Docker Compose: el clúster trae su propio
Redis y PostgreSQL.

- Tras cambiar el código: `docker build`, `kind load` y
  `kubectl -n aimail-ai rollout restart deploy/ai-service deploy/ai-mcp`.
- Repetir la prueba: `kubectl -n aimail-ai delete job ai-service-smoke-test`
  y volver a aplicarla.
- Borrarlo todo: `kind delete cluster --name aimail`.
