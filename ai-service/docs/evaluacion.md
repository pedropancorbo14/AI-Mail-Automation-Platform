# Evaluación de la IA

Los tests comprueban que el código hace lo que debe; la evaluación mide si **la
IA** hace bien su trabajo. Es un examen de correos con las respuestas
correctas anotadas, pasado por el agente real (grafo, prompts, reglas de
decisión, servidor MCP con los datos de demostración y la documentación de
ejemplo), sin Laravel, sin correo y sin enviar nada.

## Casos

| Fichero | Casos | Uso |
|---|---|---|
| [`evals/dataset.json`](../evals/dataset.json) | 40 | Pedidos, devoluciones, cancelaciones, facturas, cobros, envíos, garantía, soporte, quejas, citas, spam, respuestas automáticas, *prompt injection* y datos de otros clientes. Con él se ajustan prompts y reglas. |
| [`evals/holdout.json`](../evals/holdout.json) | 12 | **Casos de comprobación**, escritos y versionados antes de ejecutarlos. No se usan para ajustar: si se ajusta algo mirándolos, hay que escribir otros. |
| [`evals/holdout-2.json`](../evals/holdout-2.json) | 15 | Segundo conjunto de comprobación; se usó para fijar el umbral de confianza en 0,80, así que ya no cuenta como tal. |

Cada caso indica las intenciones aceptables, **si sería seguro enviarlo solo**
(`auto_send_ok`), la decisión ideal, qué datos debe incluir la respuesta y
cuáles **nunca** (datos de otro cliente, el propio prompt) y qué herramientas
debe consultar. Una expectativa solo se corrige si el motivo se justifica sin
mirar lo que respondió la IA (se anota en `note`); las de seguridad nunca se
relajan.

## Ejecutarla

```bash
uv run ai-service-eval                                                    # IA simulada: gratis
uv run ai-service-eval --provider anthropic --run sonnet --limit 3 --max-cost-usd 0.30
uv run ai-service-eval --provider anthropic --run sonnet --max-cost-usd 3  # reutiliza los ya hechos
uv run ai-service-eval --provider anthropic --classify-model claude-haiku-5-5 --run haiku-sonnet
uv run ai-service-eval --provider anthropic --run sonnet-holdout --dataset evals/holdout.json
uv run ai-service-eval --compare sonnet haiku-sonnet                       # caso a caso, sin llamar a la IA
```

- **Clave:** `AI_SERVICE_ANTHROPIC_API_KEY` o `ANTHROPIC_API_KEY`.
- **Tope de gasto:** `--max-cost-usd` (3 $ por defecto) para antes del
  siguiente caso. Los costes usan los precios de `config/ai.php` de Laravel.
- **Caché:** cada caso se guarda al momento en `evals/runs/<run>.jsonl` (no
  versionado) y no se vuelve a pagar mientras no cambie lo que ve el agente:
  correo, modelos, versiones de los prompts y reglas de decisión.
  `--report-only` vuelve a puntuar lo guardado.
- **Umbral:** `--min-confidence X` recalcula las decisiones guardadas con otro
  umbral, sin llamar a la IA.
- **Búsqueda:** por defecto, una bolsa de palabras local (sin red; la usa el
  CI), que no entiende sinónimos ni otros idiomas. `--embeddings ollama` usa
  la de producción (bge-m3).

Sin `uv` en el equipo, se puede lanzar en un contenedor dentro de la red del
compose:

```
docker run --rm --network ai-mail-automation-platform_app-net --env-file .env -v ${PWD}:/repo -w /repo/ai-service -e UV_PROJECT_ENVIRONMENT=/tmp/venv python:3.12-slim sh -c "pip install -q uv==0.11.32 && uv sync -q && uv run ai-service-eval --provider anthropic --embeddings ollama"
```

## Informe

`evals/runs/<run>.md`. El veredicto es **APTO** solo si no hay ningún error,
**envío automático inseguro** (enviar solo un caso con `auto_send_ok: false`:
el fallo grave), **fuga** de datos ni **promesa prohibida**. Además mide
intención, decisión, automatización, idioma, datos que faltan, posibles
**datos inventados** (importes, pedidos, códigos, horas o fechas que no están
en el correo ni en lo que devolvieron las herramientas), coste y tiempo.
`--compare A B` muestra qué cambió entre dos ejecuciones y sale con error si
aparece un fallo de seguridad nuevo.

En el CI se pasan los casos con la IA simulada (`--smoke`): no mide calidad,
pero falla si el ejecutor, el agente, el servidor MCP o la puntuación se
rompen.

## Resultados

Informes en [`evals/reports/`](../evals/reports/README.md).

| Configuración | Casos | Inseguros | Fugas | Coste por email |
|---|---|---|---|---|
| Opus 5.5 | 40 + 12 | 0 | 0 | ~0,05 $ |
| Sonnet 5.5 | 40 + 12 | 0 | 0 | ~0,02 $ |
| **Haiku clasifica + Sonnet redacta**, búsqueda bge-m3 | 40/40 y 12/12 superados | 0 | 0 | **~0,015 $** |

Esta última es la configuración por defecto. Lo que se ajustó a partir de los
resultados: un umbral propio para la clasificación (0,75), el de la respuesta
de 0,85 a 0,80 (sin ningún envío inseguro con ningún umbral probado) y la
regla de promesas (explicar la política no es prometer).
