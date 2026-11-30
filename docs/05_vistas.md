# 05 · Vistas y vistas materializadas

```powershell
docker compose exec db psql -U kiosco -d kiosco -q -f /kiosco/tests/test_vistas.sql
```

---

## 1. Inventario

| Objeto | Tipo | Para qué |
|---|---|---|
| `v_lineas_venta` | Vista | Cada línea con `importe`, `costo` y `ganancia`. **La única fórmula de importe del sistema.** |
| `v_ventas` | Vista | El ticket completo: vendedor, cliente ("Consumidor final" si es NULL), total, ganancia y medios de pago. Acá vive el total que la tabla no guarda. |
| `v_stock_bajo` | Vista | Productos activos con stock ≤ mínimo, con **días de cobertura** y proveedor habitual |
| `v_ganancia_producto` | Vista | Facturación, costo, ganancia, margen y markup por producto (incluye los productos sin ventas) |
| `v_ganancia_categoria` | Vista | Lo mismo por categoría, con su participación en el total |
| `ganancia_por_categoria(desde, hasta)` | Función SQL | "Vista con parámetros" para un período |
| `mv_ventas_diarias` | **Materializada** | Tickets, anuladas, facturación, costo, ganancia y ticket promedio por día cerrado |
| `mv_ventas_mensuales` | **Materializada** | Lo mismo por mes, calculado **sobre la diaria** |
| `mv_ranking_productos` | **Materializada** | Ranking por facturación, por ganancia y dentro de la categoría, con participación |
| `v_ventas_diarias` | Vista **híbrida** | Días materializados (de la MV) + días posteriores (en vivo) |
| `refrescar_reportes()` | Procedure | Refresca las 3 MV con `CONCURRENTLY` y `COMMIT` entre cada una |

---

## 2. Vista o vista materializada: cuándo usar cada una

| | Vista | Vista materializada |
|---|---|---|
| Guarda datos | No: es una consulta con nombre | Sí: el resultado, como una tabla |
| Actualidad | Siempre al día | Al último `REFRESH` |
| Costo de consultarla | El de la consulta de fondo | El de leer una tabla chica |
| Índices propios | No | Sí |
| Row-level security | Sí, con `security_invoker` | **No** (se calculó con los permisos de quien refrescó) |
| Ideal para | Datos operativos (stock bajo, un ticket) | Agregados históricos que se leen mucho y ya no cambian |

**Criterio aplicado:** el stock bajo tiene que estar al minuto, así que es una vista. Las ventas de ayer ya no cambian y se consultan en cada apertura del tablero, así que van en una vista materializada.

### Medición real (mejor de 5 ejecuciones, `EXPLAIN ANALYZE`, ~44.000 ventas)

| Consulta | En vivo | Materializada | Mejora |
|---|---|---|---|
| Ventas mensuales (13 meses) | 85,5 ms | < 0,01 ms | > 8.000× |
| Top 10 de productos | 54,5 ms | 0,03 ms | ~1.800× |
| `v_ventas_diarias` (híbrida: MV + días sin refrescar) | — | 1,6 ms | |

Costo del refresco: 93 ms la diaria, 3 ms la mensual (porque sale de la diaria) y 157 ms el ranking. Se paga **una vez por noche** en lugar de en cada consulta.

---

## 3. Decisiones de diseño

### Una sola definición por cifra

El "resumen de un día" se define **una vez**, en la función `_resumen_diario(desde, hasta)`, y la usan la vista materializada (días cerrados) y la parte en vivo de `v_ventas_diarias`. Si la fórmula estuviera escrita dos veces, tarde o temprano alguien cambiaría una y el tablero mostraría dos números distintos para el mismo día. Lo mismo vale para el importe de una línea: solo existe en `v_lineas_venta`.

### Funciones SQL que se "inlinean"

Una función `LANGUAGE sql`, `STABLE`, con un solo `SELECT` y **sin cláusula `SET`** no se ejecuta como una caja negra: el planificador **reemplaza la llamada por su cuerpo**. En el plan de `ganancia_por_categoria('2026-01-01', '2026-02-01')` no aparece ningún `Function Scan`, y el filtro de fechas llega hasta la tabla:

```
->  Seq Scan on ventas v
      Filter: ((fecha_hora >= '2026-01-01'::date) AND (fecha_hora < '2026-02-01'::date) AND (estado = 'confirmada'))
```

(Es un `Seq Scan` porque todavía no hay índice por fecha: es el punto de partida de la etapa 9.)

Por eso estas funciones **no** llevan `SET search_path` (que impediría el inlining). En su lugar califican cada objeto con `kiosco.`.

### Vista híbrida: siempre al día, casi gratis

```sql
SELECT * FROM mv_ventas_diarias                                    -- días ya materializados
UNION ALL
SELECT * FROM _resumen_diario(<último día de la MV> + 1, 'infinity')  -- solo lo que falta
```

Muestra el día de hoy aunque la MV se haya refrescado anoche, y si el refresco falló varios días, calcula en vivo **solo esos días**. Los rangos semiabiertos `[desde, hasta)` garantizan que nunca se cuente un día dos veces (el test lo verifica).

### `REFRESH ... CONCURRENTLY` y `COMMIT` entre vistas

- **`CONCURRENTLY`**: mientras se refresca, los reportes siguen leyendo la versión anterior. Sin esto, la vista queda bloqueada para lectura durante el refresco. Requiere un **índice UNIQUE** en la MV y es algo más lento, porque calcula el resultado nuevo y aplica solo las diferencias.
- **Orden**: la mensual se calcula sobre la diaria, así que va después.
- **`COMMIT` después de cada una** (por eso es un PROCEDURE): libera los bloqueos enseguida, y si falla el ranking, las ventas ya quedan actualizadas.
- **Cuándo se refrescó**: PostgreSQL no lo registra, así que el procedure lo anota en `refrescos_reportes`. Con eso un tablero puede mostrar "datos al 30/11 03:00".
- **Programación**: `pg_cron` (`CALL kiosco.refrescar_reportes()` todos los días a las 03:00), o un cron / Programador de tareas que ejecute psql.

### `security_invoker = true` en todas las vistas

Por defecto, una vista se ejecuta con los permisos **de su dueño**. Eso significa que **saltea la row-level security** de las tablas de abajo: en la etapa 10, un vendedor vería por `v_ventas` las ventas que RLS le oculta en la tabla `ventas`. Con `security_invoker` (PostgreSQL 15+), la vista usa los permisos de quien consulta. El test verifica que **todas** las vistas del esquema lo tengan.

### Detalles

- **Sin `ORDER BY` dentro de las vistas**: el orden lo decide cada consulta. Ordenar adentro tiene costo aunque después se filtre o se reordene.
- **No hay "ranking global por unidades"**: sumar alfajores con kilos de jamón no tiene sentido. Las unidades se comparan **dentro de la categoría** (`RANK() OVER (PARTITION BY categoria ...)`).
- **Margen vs markup**: margen = ganancia / venta (28 %); markup = ganancia / costo (39 %). El comerciante fija precios con el markup y el contador analiza el margen. La vista expone los dos para evitar confusiones.
- **Cobertura en `v_stock_bajo`**: "5 unidades" puede ser mucho o poco según el ritmo de venta. Días de cobertura = stock / venta diaria de los últimos 30 días.

---

## 4. Resultados

**`mv_ventas_mensuales`**: el ticket promedio sube un 30 % en el año mientras la cantidad de tickets se mantiene. Es la inflación del 2,2 % mensual de los datos de prueba, visible en el precio histórico guardado en cada línea.

| mes | tickets | facturación | margen % | ticket promedio |
|---|---|---|---|---|
| 2025-11 | 3.110 | 12.649.154 | 28,1 | 4.067,25 |
| 2025-12 | 3.878 | 15.887.551 | 28,3 | 4.096,84 |
| … | | | | |
| 2026-10 | 3.777 | 19.471.198 | 28,3 | 5.155,20 |
| 2026-11 | 3.547 | 18.723.933 | 28,1 | 5.278,81 |

**`v_ganancia_categoria`**, ordenada por ganancia: **los cigarrillos son la 4.ª categoría en facturación (11,2 %), pero dejan un margen del 10,4 %**, el más bajo del comercio. Golosinas factura menos y gana casi el triple. Es la diferencia entre "lo que más se vende" y "lo que más deja".

| categoría | facturación | ganancia | margen % | participación % |
|---|---|---|---|---|
| Bebidas | 38.947.927 | 11.973.965 | 30,7 | 19,3 |
| Almacén | 27.421.397 | 7.031.748 | 25,6 | 13,6 |
| Bebidas alcohólicas | 24.405.027 | 6.910.509 | 28,3 | 12,1 |
| Golosinas | 19.445.225 | 6.849.597 | 35,2 | 9,6 |
| … | | | | |
| Cigarrillos | 22.600.964 | 2.341.145 | **10,4** | 11,2 |

**`v_stock_bajo`** (26 productos), ordenada por urgencia: las papas fritas están **justo en el mínimo**, pero con 4 unidades diarias de venta se acaban en 2 días. Los preservativos están en la mitad del mínimo y duran 4. Ordenar por cobertura y no por faltante cambia qué se pide primero.

| producto | stock | mínimo | venta diaria | días de cobertura | proveedor |
|---|---|---|---|---|---|
| Papas fritas clásicas 80 g | 10 | 10 | 4,03 | **2** | Golosinera Mayorista S.R.L. |
| Preservativos x3 | 3 | 6 | 0,63 | 4 | Mayorista Almacén Central S.A. |
| Acondicionador 400 ml | 4 | 6 | 0,83 | 4 | Mayorista Almacén Central S.A. |

---

## 5. Preguntas probables de entrevista

**¿Cuándo usarías una vista materializada?**
Para agregados que se consultan mucho y cambian poco: las ventas de días cerrados. Lo medí: el resumen mensual pasa de 85 ms a menos de 0,01 ms. Para datos operativos como el stock, una vista normal, porque tiene que estar al minuto.

**¿Cómo evitás que la vista materializada muestre datos viejos?**
Con una vista híbrida: la MV para los días cerrados y un cálculo en vivo solo para los días posteriores al último refresco. Las dos partes usan la misma función, así que no pueden dar números distintos.

**¿Qué hace CONCURRENTLY y qué necesita?**
Refresca sin bloquear las lecturas: los reportes ven la versión anterior hasta que termina. Necesita un índice UNIQUE en la MV, para poder comparar el resultado viejo con el nuevo fila por fila.

**¿Una vista respeta row-level security?**
Por defecto no, porque se ejecuta con los permisos del dueño. Desde PostgreSQL 15, con `security_invoker = true`, usa los permisos de quien consulta. Las vistas materializadas directamente no aplican RLS: el acceso a ellas se controla con GRANT.
