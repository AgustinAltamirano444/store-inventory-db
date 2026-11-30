# 07 · Rendimiento: EXPLAIN ANALYZE antes y después

```powershell
docker compose exec db bash /kiosco/performance/benchmark.sh
```

El script construye una base **aparte** (`kiosco_perf`, escala 5) y mide 7 consultas reales en 3 fases. La base principal no se toca.

| Fase | Índices | Consultas | `random_page_cost` |
|---|---|---|---|
| **antes** | Solo PK, UNIQUE y FK | Originales | 4 (default de PostgreSQL) |
| **índices** | + [performance/indices.sql](../performance/indices.sql) | Originales | 4 |
| **final** | + índices | Reescritas donde hizo falta | 1,1 (SSD) |

**Datos:** 219.446 ventas, 403.414 líneas, 415.863 movimientos (unos 130 MB).
**Método:** una ejecución de calentamiento y después **el mejor tiempo de 7** con `EXPLAIN (ANALYZE, BUFFERS)`. Se registran también las **páginas** leídas (8 kB cada una), una métrica más estable que el tiempo para comparar planes.

---

## 1. Resultados

| # | Consulta | Antes | Con índices | **Final** | Mejora | Páginas antes → final | Qué lo resolvió |
|---|---|---|---|---|---|---|---|
| 1 | Tablero: ventas de los últimos 7 días | 205,7 ms | 189,9 ms | **10,3 ms** | **20×** | 6.019 → 17.649 | **Reescritura** (`LATERAL`) + índice por fecha |
| 2 | Top 10 productos de 30 días | 47,0 ms | 37,9 ms | 38,7 ms | 1,2× | 4.499 → 3.464 | Nada: el plan ya era correcto (ver §3) |
| 3 | Ventas del mes de un vendedor | 34,4 ms | 30,1 ms | **10,1 ms** | **3,4×** | 3.602 → 15.761 | **`random_page_cost`** |
| 4 | Últimas 20 compras de un cliente | 0,76 ms | 0,01 ms | **0,01 ms** | **76×** | 1.078 → 16 | **Índice compuesto y parcial** |
| 5 | Kardex de un producto | 11,8 ms | 9,0 ms | 9,1 ms | 1,3× | 4.318 → **97** | **Índice cubriente** (Index Only Scan) |
| 6 | Ventas anuladas del mes | 8,0 ms | 0,02 ms | **0,02 ms** | **401×** | 1.509 → 50 | **Índice parcial** |
| 7 | Productos sin rotación (90 días) | 459,4 ms | 469,7 ms | **36,3 ms** | **12,7×** | **1.373.225 → 2.463** | **Reescritura** (CTE materializada) |
| — | **Escritura:** 50.000 ventas + 50.000 movimientos | 343 ms | 408 ms | 372 ms | **~10–20 % más lento** | | El precio de los índices |

Planes, antes → final:

| # | Antes | Final |
|---|---|---|
| 1 | Seq Scan `ventas` · Index Scan de **todo** `pk_detalle_ventas` | Index Scan `ixr_ventas_fecha` · Index Scan `pk_detalle_ventas` (solo esas ventas) |
| 3 | Bitmap `ix_ventas_empleado` · **Seq Scan `detalle_ventas`** | Index Scan `ixr_ventas_fecha` · Index Scan `pk_detalle_ventas` |
| 4 | Bitmap `ix_ventas_cliente` + ordenar | **Index Scan Backward** `ixr_ventas_cliente_fecha` (para en 20) |
| 5 | Bitmap Heap Scan `movimientos_stock` | **Index Only Scan** `ixr_movimientos_kardex` |
| 6 | **Seq Scan** `ventas` (220.000 filas) | Index Scan `ixr_ventas_anuladas` (40 kB) |
| 7 | Por cada producto: Index Scan de sus líneas + `pk_ventas` por línea | Index Scan `ixr_ventas_fecha` → Index Only Scan `pk_detalle_ventas`, **una vez** |

---

## 2. Los índices (y el que se descartó)

| Índice | Tipo | Tamaño | Para |
|---|---|---|---|
| `ixr_ventas_fecha` `(fecha_hora)` | Simple | 4,7 MB | Rangos de fecha (consultas 1, 2, 3 y 7) |
| `ixr_ventas_cliente_fecha` `(id_cliente, fecha_hora) WHERE id_cliente IS NOT NULL` | **Compuesto + parcial** | 2,0 MB | Historial de un cliente (4) |
| `ixr_movimientos_kardex` `(id_producto, fecha_hora, id_movimiento) INCLUDE (tipo, cantidad)` | **Compuesto + cubriente** | 23 MB | Kardex (5) |
| `ixr_ventas_anuladas` `(fecha_hora) WHERE estado = 'anulada'` | **Parcial** | **40 kB** | Control de anulaciones (6) |
| ~~`(id_empleado, fecha_hora)`~~ | Compuesto | ~~19 MB~~ | **Descartado**: nunca se usó |

### Compuesto: igualdad primero, rango después

En `(id_cliente, fecha_hora)` las ventas de **un** cliente quedan contiguas y ordenadas por fecha. `ORDER BY fecha_hora DESC LIMIT 20` lee el índice **hacia atrás y se detiene en 20 filas**, sin ordenar nada: 16 páginas en lugar de 1.078. Con el orden inverso, `(fecha_hora, id_cliente)`, habría que recorrer las ventas de todos los clientes.

Además, un compuesto sirve para cualquier **prefijo** de sus columnas: reemplaza al índice simple de la FK `id_cliente`, que se borra.

### Parcial: indexar solo lo que se busca

- **Anuladas:** son el 0,4 % de las ventas. El índice pesa **40 kB** (contra 4,7 MB de uno sobre todas las ventas), da 401× de mejora, y el 99,6 % de los INSERT (ventas confirmadas) ni lo tocan.
- **Cliente:** el 70 % de las ventas es consumidor final (`id_cliente` NULL) y nunca se busca "por cliente NULL". El índice parcial pasó de **18 MB a 2 MB** con el mismo plan. PostgreSQL lo usa para `id_cliente = 7` porque **deduce** que `= 7` implica `IS NOT NULL`.

### Cubriente (`INCLUDE`) e Index Only Scan

El kardex solo necesita fecha, tipo y cantidad. Si están en el índice, PostgreSQL responde **sin leer la tabla**: de 4.318 páginas a **97** (45× menos).

El tiempo apenas baja (11,8 → 9,1 ms) porque en el benchmark todo está en memoria: leer páginas de RAM es barato. La diferencia de páginas aparece de verdad **cuando los datos no entran en memoria** y cada página es una lectura de disco.

El costo: **23 MB**, 8 veces más que el índice simple que reemplaza. El *Index Only Scan* además necesita el **mapa de visibilidad** al día (lo actualiza `VACUUM`). Sin eso, PostgreSQL igual tendría que visitar la tabla para saber si cada fila es visible.

### El índice que sobraba: medir y quitar

`(id_empleado, fecha_hora)` parecía obvio para "ventas del mes de un vendedor". Después del benchmark, `pg_stat_user_indexes` mostró **`idx_scan = 0`**: el planificador prefería el índice por fecha (un mes son pocas filas) y filtrar por vendedor. Se probó también con el id literal, y tampoco lo usó. **Se quitó**: ocupaba 19 MB y encarecía cada venta sin ningún beneficio.

```sql
SELECT indexrelname, idx_scan FROM pg_stat_user_indexes WHERE schemaname = 'kiosco';
```

---

## 3. Lo que NO se resolvió con índices

### Consulta 1: la forma de la consulta (20×)

La versión original de `_resumen_diario()` agregaba **todo** el detalle y después filtraba por fecha:

```sql
JOIN (SELECT id_venta, sum(...) FROM detalle_ventas GROUP BY id_venta) t USING (id_venta)
WHERE v.fecha_hora >= p_desde
```

El filtro de fecha **no puede entrar** en una subconsulta agregada. Pedir 7 días costaba lo mismo que pedir el año, **con o sin índice** (190 ms en la fase de índices). Reescrita con `LATERAL`:

```sql
FROM ventas v
CROSS JOIN LATERAL (SELECT sum(...) FROM detalle_ventas d WHERE d.id_venta = v.id_venta) t
WHERE v.fecha_hora >= p_desde
```

Primero filtra las ventas por fecha y, para cada una, suma solo **sus** líneas (por la PK del detalle): **10 ms**.

**Costo aceptado:** para el año completo (el refresco nocturno de la vista materializada), `LATERAL` es un 38 % **más lento** (605 vs 439 ms), porque hace 220.000 búsquedas por índice en lugar de un hash. Se eligió optimizar el **camino caliente** (cada apertura del tablero) y no el que corre una vez por noche. Por eso la columna de páginas de la consulta 1 **sube**: hace más lecturas pequeñas, pero muchísimo más baratas.

### Consulta 7: subconsulta correlacionada → conjunto (12,7×)

Con `NOT EXISTS (... WHERE d.id_producto = p.id_producto AND fecha reciente)`, el planificador recorría, **por cada producto**, todas sus líneas buscando una reciente: **1,37 millones de páginas**. Reescrita para calcular **una sola vez** el conjunto "vendidos en 90 días":

```sql
WITH vendidos_90d AS MATERIALIZED (SELECT DISTINCT id_producto FROM ventas JOIN detalle_ventas ... WHERE fecha >= ...)
SELECT ... FROM productos p WHERE NOT EXISTS (SELECT 1 FROM vendidos_90d x WHERE x.id_producto = p.id_producto)
```

Pasa a 2.463 páginas y 36 ms. `MATERIALIZED` obliga a calcular la CTE una vez (desde PostgreSQL 12, una CTE usada una sola vez se "inlinea" por defecto y el planificador podía volver al plan malo). [reports/05_sin_rotacion.sql](../reports/05_sin_rotacion.sql) quedó con esta versión.

### Consulta 3: el planificador creía que el disco era mecánico (3,4×)

`random_page_cost = 4` (el valor por defecto) le dice al planificador que una lectura aleatoria cuesta 4 veces una secuencial, que es lo que pasa en un disco mecánico. Con ese costo, recorrer el detalle por índice "parecía" más caro que leerlo entero. En SSD, el acceso aleatorio cuesta casi lo mismo: con **1,1**, el planificador elige el índice y la consulta pasa de 30 a 10 ms. Quedó configurado por base en [schema/00_reset.sql](../schema/00_reset.sql) (`ALTER DATABASE ... SET random_page_cost = 1.1`).

### Consulta 2: el plan ya era el correcto (1,2×)

"Top 10 de los últimos 30 días" toca alrededor del 8 % de las líneas. Para esa proporción, leer el detalle completo con un hash join **es** el plan óptimo: ningún índice lo mejora significativamente. Para esto existe la **vista materializada** de la etapa 7: `mv_ranking_productos` responde en **0,03 ms**. Saber cuándo un índice no sirve también es parte del trabajo.

---

## 4. El precio de los índices

Insertar 50.000 ventas y 50.000 movimientos (sin triggers, para aislar el costo de los índices):

| Fase | ms |
|---|---|
| Sin índices nuevos | 343 |
| Con índices | 372 – 408 |

Entre **10 y 20 % más lento**. Cada índice se actualiza en cada `INSERT` y ocupa espacio (el cubriente, 23 MB). Para un kiosco que registra una venta por minuto, es un costo irrelevante frente a reportes 20 a 400 veces más rápidos. Por eso **cada índice tiene que justificarse con una consulta real**, y el que no se usa se borra.

**Lección del propio benchmark:** la primera versión del script medía la escritura sin hacer `VACUUM` entre corridas. Cada prueba termina en ROLLBACK y deja 100.000 filas muertas, así que la tercera medición salía un 27 % más lenta que la segunda **con exactamente los mismos índices**. El ruido era de la metodología, no de los índices.

---

## 5. Otras decisiones

- **Los índices se crean después de cargar los datos** (en `run_all.sql`, después de `data/`). Construir un índice de una vez sobre datos ya cargados es más rápido que mantenerlo fila por fila durante 400.000 inserciones.
- **`ANALYZE` después de la carga masiva** (en `99_fin_carga.sql`). Sin estadísticas, el planificador estima la cantidad de filas a ciegas.
- **Base aparte para medir.** El benchmark crea `kiosco_perf` con 5 veces más datos: con 44.000 ventas casi todo tarda menos de 10 ms y las diferencias se pierden en el ruido.

---

## 6. Preguntas probables de entrevista

**¿Cómo decidís qué índice crear?**
A partir de una consulta real y su `EXPLAIN ANALYZE`: veo qué tabla se recorre entera o qué paso consume el tiempo. Creo el índice, mido de nuevo y confirmo con `pg_stat_user_indexes` que se usa. Uno que había creado tenía `idx_scan = 0` y lo borré.

**¿En qué orden van las columnas de un índice compuesto?**
Primero las de igualdad y después la de rango u orden. `(id_cliente, fecha_hora)` deja las ventas de un cliente contiguas y ordenadas: un `LIMIT 20` se resuelve leyendo 20 entradas, sin ordenar.

**¿Qué es un índice parcial y cuándo conviene?**
Un índice con `WHERE` que solo incluye las filas que se consultan. El de ventas anuladas pesa 40 kB, mejora la consulta 400 veces y casi no cuesta mantenerlo, porque el 99,6 % de las ventas no entra en él.

**¿Qué es un Index Only Scan?**
Responder solo con el índice, sin leer la tabla, porque todas las columnas que pide la consulta están en él (con `INCLUDE`). Requiere el mapa de visibilidad al día, que mantiene `VACUUM`.

**¿Siempre se arregla con un índice?**
No. En este proyecto, las dos mayores mejoras (20× y 12,7×) vinieron de **reescribir la consulta**, otra de un **parámetro del planificador**, y en una el plan ya era el correcto y la respuesta era una vista materializada.

**¿Qué cuesta un índice?**
Espacio y escrituras: medí un 10 a 20 % más de tiempo de INSERT. Por eso cada uno tiene que justificarse.
