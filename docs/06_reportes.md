# 06 · Reportes avanzados

Cada archivo de [reports/](../reports/) responde una **pregunta del negocio** y muestra una técnica de SQL. Los resultados de abajo son la salida real sobre los datos de prueba (`fecha_fin = 2026-11-29`).

```powershell
docker compose exec db psql -U kiosco -d kiosco -f /kiosco/reports/04_abc_pareto.sql
```

| Archivo | Pregunta | Técnicas |
|---|---|---|
| `01_mes_vs_mes.sql` | ¿Crecemos mes a mes? ¿En términos reales? | `LAG()`, `LAG(x, 12)`, `WINDOW` con nombre, normalización por día, deflactar |
| `02_acumulados.sql` | ¿Cuánto llevamos en el mes y en el año? | `SUM() OVER (PARTITION BY … ORDER BY …)`, promedio móvil con `RANGE` |
| `03_ranking.sql` | ¿Qué es lo más vendido de cada categoría? | Top N por grupo, `ROW_NUMBER` / `RANK` / `DENSE_RANK` |
| `04_abc_pareto.sql` | ¿Qué productos no pueden faltar nunca? | % acumulado con `ROWS UNBOUNDED PRECEDING`, pivot con `FILTER` |
| `05_sin_rotacion.sql` | ¿Qué no se vende y cuánta plata hay inmovilizada? | Anti-join con `NOT EXISTS`, `LATERAL`, `SUM() OVER ()` |
| `06_margenes_ticket.sql` | ¿Cuál es el ticket típico? ¿Qué deja menos margen? | `percentile_cont() WITHIN GROUP`, mediana vs promedio |
| `07_franja_vendedor.sql` | ¿Cuándo se vende? ¿Quién vende más, en serio? | Franjas con `CASE`, mapa de calor con `FILTER`, `mode()`, deflactar |

---

## 1. Mes contra mes (`LAG`)

```sql
round(100 * (venta_diaria_promedio / LAG(venta_diaria_promedio) OVER w - 1), 1)            AS var_diaria_pct,
round(100 * (venta_diaria_promedio / LAG(venta_diaria_promedio) OVER w / :inflacion - 1), 1) AS var_real_pct
...
WINDOW w AS (ORDER BY mes)
```

| mes | tickets | venta diaria | var. diaria % | **var. real %** | var. tickets/día % | interanual % | nota |
|---|---|---|---|---|---|---|---|
| 2025-12 | 3.878 | 512.502 | +21,6 | +18,9 | +20,7 | | |
| 2026-01 | 3.521 | 492.086 | −4,0 | **−6,1** | −9,2 | | |
| 2026-02 | 3.078 | 467.015 | −5,1 | −7,1 | −3,2 | | |
| 2026-07 | 3.356 | 516.270 | +12,0 | +9,6 | +8,0 | | |
| 2026-08 | 3.359 | 527.226 | +2,1 | **−0,1** | +0,1 | | |
| 2026-10 | 3.777 | 628.103 | +9,2 | +6,8 | +4,9 | | |
| 2026-11 | 3.547 | 645.653 | +2,8 | +0,6 | +0,4 | +53,1 | parcial (29 días) |

**Decisiones:**
- **Se compara la venta diaria promedio, no el total del mes.** Febrero tiene 28 días y noviembre está incompleto: comparar totales mostraría caídas que son puro calendario. Noviembre 2026 tiene 6 % menos tickets que octubre en total, pero en tickets por día está igual (+0,4 %).
- **Variación real:** en agosto se vendió un 2,1 % más en pesos, pero con 2,2 % de inflación mensual **en realidad se vendió un 0,1 % menos**. En un país con inflación alta, un reporte solo nominal engaña.
- **Interanual con `LAG(x, 12)`:** solo noviembre tiene un año de historia. El +53 % nominal combina inflación (~30 % anual) y crecimiento.

## 2. Acumulados y promedio móvil

| día | facturación | acumulado mes | acumulado año | promedio móvil 7 d |
|---|---|---|---|---|
| sáb 2026-11-21 | 778.374 | 13.701.759 | 168.190.445 | 631.063 |
| dom 2026-11-22 | 501.609 | 14.203.368 | 168.692.054 | 626.374 |
| … | | | | |
| dom 2026-11-29 | 645.740 | 18.723.933 | 173.212.619 | 645.795 |

- La suma acumulada se **reinicia** en cada mes y en cada año gracias a `PARTITION BY date_trunc('month', dia)`.
- **`RANGE BETWEEN INTERVAL '6 days' PRECEDING`** y no `ROWS BETWEEN 6 PRECEDING`: si un feriado no hubo ventas, "las 6 filas anteriores" abarcarían 8 días. `RANGE` mira el valor de la fecha y siempre son 7 días calendario.
- **El filtro de las últimas 2 semanas va en la consulta externa.** Si estuviera en el `WHERE` interno, las funciones de ventana solo verían esas 2 semanas y el acumulado del año empezaría de cero.
- El promedio móvil suaviza el patrón semanal: el sábado vende 55 % más que el domingo.

## 3. Top 3 por categoría: `ROW_NUMBER` vs `RANK` vs `DENSE_RANK`

En Perfumería hay un **empate real** que muestra la diferencia entre las tres funciones:

| producto | cantidad | `ROW_NUMBER` | `RANK` | `DENSE_RANK` |
|---|---|---|---|---|
| Acondicionador 400 ml | 68 | 1 | 1 | 1 |
| Preservativos x3 | 53 | 2 | 2 | 2 |
| Jabón de tocador pack x3 | 53 | **3** | **2** | **2** |
| Pañuelos descartables x10 | 46 | 4 | **4** | **3** |

- `ROW_NUMBER` desempata **arbitrariamente**: con "top 3" quedaría afuera uno de los empatados, sin criterio.
- `RANK` repite el puesto y **saltea** el siguiente (1, 2, 2, 4): con "top 3" dejaría afuera a los pañuelos.
- `DENSE_RANK` repite el puesto **sin saltear** (1, 2, 2, 3). Es el que se usa: "los 3 primeros niveles de venta".

El filtro `WHERE dense_rank <= 3` va en una consulta externa porque **las funciones de ventana se evalúan después del `WHERE`**: no se pueden filtrar en el mismo nivel.

## 4. Análisis ABC (Pareto)

| clase | productos | % productos | % facturación |
|---|---|---|---|
| **A** | 53 | 23,5 % | **80,1 %** |
| B | 49 | 21,7 % | 15,0 % |
| C | 124 | **54,9 %** | 4,9 % |

**El 23,5 % de los productos genera el 80 % de la facturación, y más de la mitad del catálogo aporta menos del 5 %.** Son los 53 productos que no pueden faltar nunca: es la lista para revisar el stock todos los días. Los 124 de clase C son candidatos a reducir surtido.

Pivot por categoría (`count(*) FILTER (WHERE clase = 'A')`): **Perfumería y Congelados no tienen ningún producto A**, mientras que Cigarrillos tiene 4 de sus 7 productos en A.

Detalle técnico clave:

```sql
100 * SUM(facturacion) OVER (ORDER BY facturacion DESC, id_producto ROWS UNBOUNDED PRECEDING)
    / SUM(facturacion) OVER ()  AS pct_acumulado
...
CASE WHEN pct_acumulado - pct < 80 THEN 'A' ...
```

- **`ROWS` + desempate por `id_producto`:** el marco por defecto con `ORDER BY` es `RANGE`, que da **el mismo acumulado a los empatados**. Dos productos con igual facturación podrían quedar los dos en A aunque solo "entre" uno.
- **`pct_acumulado - pct < 80`:** se mira el acumulado **antes** de sumar el producto. Así, el que cruza la línea del 80 % también es A (forma parte de ese 80 %).

## 5. Productos sin rotación (90 días)

**24 productos sin ventas en 90 días, con $944.889 inmovilizados** (stock × costo).

| producto | estado | última venta | días sin vender | stock | capital inmovilizado |
|---|---|---|---|---|---|
| Fernet 750 ml | **baja** | 2026-03-19 | 256 | 28 | 231.291 |
| Manteca 200 g | activo | 2026-06-27 | 156 | 45 | 96.597 |
| Vino blanco Torrontés 750 ml | activo | 2026-08-20 | 102 | 20 | 79.451 |
| Obleas rellenas frutilla | activo | 2025-11-21 | **374** | 59 | 40.328 |

El primer hallazgo es accionable: **un producto dado de baja que todavía tiene 28 unidades** (un 24 % de todo lo inmovilizado). Hay que liquidarlo o devolverlo al proveedor. Además, hay lácteos (perecederos) sin rotación desde hace meses: es probable que ese stock ya no exista y haga falta un conteo.

**`NOT EXISTS` y no `NOT IN`:** si la subconsulta de un `NOT IN` devuelve un solo `NULL`, la condición da `NULL` para todas las filas y **el reporte sale vacío** (lógica de tres valores, la misma trampa del CHECK de la etapa 2). `NOT EXISTS` no tiene ese problema y PostgreSQL lo ejecuta como un *anti-join*.

## 6. Ticket: el promedio engaña

| mes | tickets | promedio | **mediana** | percentil 90 |
|---|---|---|---|---|
| 2025-11 | 3.110 | 4.067 | 2.940 | 8.743 |
| 2026-11 | 3.547 | 5.279 | 3.860 | 11.497 |

El **promedio queda un 38 % por encima de la mediana**: unos pocos tickets grandes lo empujan hacia arriba. El ticket típico es la mediana (~$3.900). El P90 muestra que 1 de cada 10 tickets supera los $11.500. Se calculan con `percentile_cont(0.5) WITHIN GROUP (ORDER BY total)`.

**Cliente identificado vs consumidor final:** ticket promedio de $4.606 vs $4.622, prácticamente igual. Es honesto aclararlo: **el generador de datos no asume diferencias**, así que el reporte no encuentra ninguna. Con datos reales, esta es la pregunta clave antes de invertir en un programa de fidelización.

**Margen:** los 4 productos de menor margen son de Cigarrillos (~10 %); el siguiente grupo es Almacén (~25 %). El control "líneas vendidas por debajo del costo" da **0**: ningún descuento llevó una venta a pérdida.

## 7. Franjas horarias y vendedores

| franja | % tickets | ticket promedio | **tickets por hora** |
|---|---|---|---|
| Mañana (8 a 12) | 25,0 | 4.646 | 6,9 |
| Mediodía (12 a 15) | 21,3 | 4.613 | 7,9 |
| Tarde (15 a 19) | 21,7 | 4.637 | 6,0 |
| **Noche (19 a 23)** | **31,9** | 4.583 | **8,9** |

Las franjas tienen distinta cantidad de horas: se compara en **tickets por hora**. El mapa de calor (hora × día de la semana, armado con `FILTER`) muestra los picos: **viernes y sábado de 19 a 21 h (~14,5 tickets/hora) y el mediodía de las 13 h**. Las 11, las 14 y de 15 a 16 h son valles: el momento para reponer góndolas.

### Vendedores: un ranking ingenuo engaña

| # | vendedor | turno | días | tickets/día | fact. nominal/día | **fact. real/día** |
|---|---|---|---|---|---|---|
| 1 | Valentina Ruiz | tarde-noche | 76 | 57,3 | 292.762 | **308.285** |
| 2 | Camila Díaz | tarde-noche | 197 | 54,5 | 249.609 | **286.172** |
| 3 | Diego Sosa (baja) | tarde-noche | 121 | 53,8 | 230.494 | 280.911 |
| 4 | Lucía Fernández | mañana | 197 | 47,7 | 221.329 | 253.978 |
| 5 | Martín López | mañana | 197 | 46,6 | 216.303 | 248.010 |

Este reporte muestra que **un número correcto puede llevar a una conclusión equivocada**:

1. **Por total facturado**, Camila sería la mejor y Valentina, de las peores: trabajó solo 76 días. → Se divide **por día trabajado**.
2. **Por día trabajado (nominal)**, Valentina le saca un **17 %** a Camila. Pero Valentina entró hace 5 meses, cuando los precios ya eran más altos. → Se lleva cada ticket **a pesos de hoy**, y la diferencia cae al **8 %**.
3. **Por turno**, los tres primeros trabajan a la tarde y a la noche, que tiene los picos. → Solo es justo comparar dentro del mismo turno. La diferencia que queda entre Valentina y Camila (57 vs 54 tickets por día) coincide con el **crecimiento de la cantidad de clientes en los últimos meses**, no necesariamente con mejor desempeño.

`mode() WITHIN GROUP (ORDER BY …)` devuelve el turno más frecuente de cada vendedor. Es un agregado de conjunto ordenado, como `percentile_cont`.

---

## Preguntas probables de entrevista

**¿Qué diferencia hay entre RANK y DENSE_RANK?**
Ante un empate los dos repiten el puesto. `RANK` saltea los siguientes (1, 2, 2, 4) y `DENSE_RANK` no (1, 2, 2, 3). Para un "top 3" uso `DENSE_RANK`, para no dejar afuera a los empatados del tercer puesto.

**¿Por qué no podés filtrar por una función de ventana en el WHERE?**
Porque se evalúan después del `WHERE` y del `GROUP BY`. Se calcula en una CTE o subconsulta y se filtra afuera.

**¿Qué es el marco de una ventana y por qué te importó?**
Es el conjunto de filas sobre el que opera la función. Con `ORDER BY`, el marco por defecto es `RANGE UNBOUNDED PRECEDING`, que trata a los empatados como una sola fila. En el ABC eso daba el mismo acumulado a productos empatados, por eso usé `ROWS`. En el promedio móvil hice lo contrario: `RANGE` con un intervalo, para contar días calendario y no filas.

**¿Por qué NOT EXISTS y no NOT IN?**
Por los NULL: si la subconsulta de un `NOT IN` devuelve un NULL, no sale ninguna fila. `NOT EXISTS` es seguro y además el planificador lo resuelve como anti-join.

**¿Qué aprendiste del reporte de vendedores?**
Que antes de rankear hay que normalizar: por días trabajados, por inflación y por turno. Sin eso, el ranking mide cuándo trabajó cada uno y no cuánto vendió.
