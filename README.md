# Kiosco DB: sistema de ventas y control de stock en PostgreSQL

Base de datos completa para un kiosco/almacén argentino: ventas, compras, stock, pagos, auditoría, reportes analíticos y seguridad por roles. Está construida en PostgreSQL 18 y se reproduce con **un comando**.

El foco no es "que funcione", sino **poder demostrar que funciona**: cada regla tiene un test, cada índice una medición, y cada backup se restaura y se compara automáticamente.

| | |
|---|---|
| **Datos** | 230 productos · 50 clientes · **43.890 ventas** en 13 meses · 81.033 líneas · 87.675 movimientos de stock (generados, reproducibles byte a byte) |
| **Lógica** | 13 tablas · 29 triggers · 9 funciones y procedimientos de API · 3 vistas materializadas · RLS en 3 tablas |
| **Calidad** | **146 tests** + prueba de concurrencia real · verificación automática de backups |
| **Rendimiento** | Mejoras de **3× a 401×** medidas con `EXPLAIN ANALYZE` sobre 220.000 ventas |

---

## Inicio rápido

Requisito: Docker. Python 3.10+ es opcional (solo para el Excel y los gráficos).

```powershell
docker compose up -d
```

Ese comando construye todo: esquema, funciones, triggers, vistas, datos de prueba, índices y seguridad. El contenedor pasa a *healthy* (unos 11 s) recién cuando todo está construido. Después:

| Para | Comando |
|---|---|
| Consola SQL | `docker compose exec db psql -U kiosco -d kiosco` |
| Entrar como vendedora (ve solo sus ventas) | `docker compose exec db psql -U vend_lucia -d kiosco` |
| **Suite completa de tests** | `docker compose exec db bash /kiosco/tests/run_tests.sh` |
| Demo de transacciones y concurrencia | `docker compose exec db bash /kiosco/tests/transacciones/demo.sh` |
| Un reporte | `docker compose exec db psql -U kiosco -d kiosco -f /kiosco/reports/04_abc_pareto.sql` |
| Benchmark de índices | `docker compose exec db bash /kiosco/performance/benchmark.sh` |
| Backup / restore | `.\scripts\backup.ps1` · `.\scripts\restore.ps1 -Archivo <archivo>` |
| **Verificar un backup** | `docker compose exec db bash /kiosco/scripts/verificar_backup.sh` |
| Reconstruir desde cero | `docker compose down -v` y después `docker compose up -d` |
| Excel + gráficos | ver [Reportes en Python](#reportes-en-python) |

La base queda en `localhost:5433` (solo en loopback), usuario `kiosco`, contraseña de desarrollo `kiosco_dev` (ver `.env.example`).

---

## Modelo de datos

```mermaid
erDiagram
    CATEGORIAS ||--o{ PRODUCTOS : clasifica
    PROVEEDORES ||--o{ COMPRAS : emite
    COMPRAS ||--|{ DETALLE_COMPRAS : contiene
    PRODUCTOS ||--o{ DETALLE_COMPRAS : "se compra en"
    CLIENTES |o--o{ VENTAS : realiza
    EMPLEADOS ||--o{ VENTAS : vende
    VENTAS ||--|{ DETALLE_VENTAS : contiene
    PRODUCTOS ||--o{ DETALLE_VENTAS : "se vende en"
    VENTAS ||--|{ PAGOS : "se cobra con"
    MEDIOS_PAGO ||--o{ PAGOS : tipo
    PRODUCTOS ||--o{ MOVIMIENTOS_STOCK : registra
    VENTAS |o--o{ MOVIMIENTOS_STOCK : origina
    COMPRAS |o--o{ MOVIMIENTOS_STOCK : origina
    EMPLEADOS ||--o{ MOVIMIENTOS_STOCK : responsable

    PRODUCTOS {
        int id_producto PK
        varchar codigo UK "EAN-13 o PLU"
        int id_categoria FK
        numeric precio_costo
        numeric precio_venta
        numeric stock_actual "cache de SUM(movimientos)"
        numeric stock_minimo
    }
    VENTAS {
        bigint id_venta PK
        timestamptz fecha_hora
        int id_cliente FK "NULL = consumidor final"
        int id_empleado FK
        estado_venta estado "confirmada | anulada"
    }
    DETALLE_VENTAS {
        bigint id_venta PK, FK
        int id_producto PK, FK
        numeric cantidad
        numeric precio_unitario "snapshot historico"
        numeric costo_unitario "snapshot historico"
        numeric descuento
    }
    PAGOS {
        bigint id_pago PK
        bigint id_venta FK
        smallint id_medio_pago FK
        numeric monto
        smallint cuotas
    }
    MOVIMIENTOS_STOCK {
        bigint id_movimiento PK
        int id_producto FK
        tipo_movimiento tipo "compra | venta | anulacion_venta | ajuste | merma"
        numeric cantidad "con signo"
    }
    EMPLEADOS {
        int id_empleado PK
        varchar usuario UK "rol de PostgreSQL"
        rol_empleado rol
    }
```

El diagrama completo, con todos los atributos y la tabla de auditoría, y la normalización paso a paso están en [docs/01_modelo_er.md](docs/01_modelo_er.md).

**Tres decisiones del modelo:**
- **El precio y el costo se copian en cada línea de venta.** No es redundancia: el precio de hoy y el precio al que se vendió son hechos distintos. Sin esa copia, una suba de precios reescribiría la facturación del año pasado.
- **`stock_actual` es una redundancia controlada.** La fuente de verdad es `movimientos_stock`. La columna existe para poder bloquear la fila con `FOR UPDATE`, para el `CHECK (stock >= 0)` y porque se lee en cada venta. La mantiene **un único trigger**, y una consulta de conciliación verifica que coincidan.
- **El total de la venta no se guarda:** se deriva en una vista. Criterio: un dato derivado se guarda solo si hace falta para integridad o concurrencia.

---

## Cómo funciona una venta

```sql
SELECT kiosco.registrar_venta(
    '[{"codigo": "7790001047292", "cantidad": 2}, {"id_producto": 15, "cantidad": 1}]',
    '[{"medio": "Efectivo", "monto": 2000}, {"medio": "Tarjeta de débito"}]');
```

```mermaid
flowchart LR
    F["registrar_venta()<br/>valida, bloquea productos<br/>ORDER BY id FOR UPDATE"] --> DV["INSERT detalle_ventas"]
    DV -->|trigger BEFORE| P["completa precio y costo vigentes"]
    DV -->|trigger AFTER| M["INSERT movimientos_stock (-cantidad)"]
    M -->|trigger AFTER| S{"UPDATE productos<br/>stock = stock + cantidad<br/>WHERE resultado >= 0"}
    S -->|0 filas| E["ERROR K0001: stock insuficiente"]
    S -->|1 fila| A["auditoría: stock antes → después"]
    F --> C["COMMIT: constraint trigger diferido<br/>verifica que pagos = total"]
```

- **Concurrencia:** dos cajas que venden la última unidad no pueden venderla las dos. La demo lo reproduce con dos sesiones reales y compara 4 estrategias ([docs/02](docs/02_transacciones.md)).
- **Un solo lugar modifica el stock:** el trigger de movimientos. Ventas, compras, anulaciones y ajustes solo insertan movimientos ([docs/03](docs/03_triggers.md)).
- **Errores con código propio:** `K0001` stock insuficiente, `K0002` stock modificado sin movimiento, `K0003` registro inmutable, `K0004` regla de negocio, `K0005` venta descuadrada.

---

## Ejemplos de consultas (resultados reales)

**Mes contra mes con `LAG`, descontando la inflación** ([reports/01](reports/01_mes_vs_mes.sql)):

| mes | venta diaria | var. nominal | **var. real** |
|---|---|---|---|
| 2026-07 | $516.270 | +12,0 % | +9,6 % |
| 2026-08 | $527.226 | +2,1 % | **−0,1 %** |
| 2026-09 | $575.374 | +9,1 % | +6,8 % |

En agosto se vendió un 2,1 % más en pesos, pero en términos reales se vendió menos.

**Análisis ABC (Pareto)** con `SUM() OVER (… ROWS UNBOUNDED PRECEDING)` ([reports/04](reports/04_abc_pareto.sql)):

| clase | productos | % productos | % facturación |
|---|---|---|---|
| A | 53 | 23,5 % | **80,1 %** |
| B | 49 | 21,7 % | 15,0 % |
| C | 124 | 54,9 % | 4,9 % |

**Top 3 por categoría:** un empate real muestra la diferencia entre `ROW_NUMBER`, `RANK` y `DENSE_RANK` ([reports/03](reports/03_ranking.sql)):

| producto | cantidad | ROW_NUMBER | RANK | DENSE_RANK |
|---|---|---|---|---|
| Preservativos x3 | 53 | 2 | 2 | 2 |
| Jabón de tocador pack x3 | 53 | 3 | 2 | 2 |
| Pañuelos descartables x10 | 46 | 4 | **4** | **3** |

**Stock bajo ordenado por días de cobertura**, no por faltante ([views/01](views/01_vistas.sql)):

| producto | stock | mínimo | venta diaria (30 d) | días de cobertura |
|---|---|---|---|---|
| Papas fritas clásicas 80 g | 10 | 10 | 4,03 | **2** |
| Preservativos x3 | 3 | 6 | 0,63 | 4 |

**Sin rotación en 90 días** (anti-join con `NOT EXISTS`): 24 productos con **$944.889 inmovilizados**; el mayor es un producto dado de baja que todavía tiene 28 unidades.

**Vendedores:** un ranking ingenuo engaña. Por día trabajado, Valentina le saca un 17 % a Camila, pero entró cuando los precios ya eran más altos. **Llevando cada venta a pesos de hoy, la diferencia cae al 8 %**, y trabajan el mismo turno ([docs/06](docs/06_reportes.md)).

Los 7 reportes, con sus técnicas y hallazgos, están en [docs/06_reportes.md](docs/06_reportes.md).

---

## Rendimiento

`performance/benchmark.sh` construye una base de **219.446 ventas** y mide cada consulta en 3 fases. Cada tiempo es el mejor de 7 ejecuciones con `EXPLAIN ANALYZE`.

| Consulta | Antes | Después | Mejora | Qué lo resolvió |
|---|---|---|---|---|
| Ventas anuladas del mes | 8,0 ms | 0,02 ms | **401×** | Índice **parcial** (40 kB) |
| Últimas 20 compras de un cliente | 0,76 ms | 0,01 ms | **76×** | Índice **compuesto + parcial** (18 MB → 2 MB) |
| Tablero de los últimos 7 días | 205,7 ms | 10,3 ms | **20×** | **Reescritura** con `LATERAL` |
| Productos sin rotación | 459,4 ms | 36,3 ms | **12,7×** | **Reescritura** (1,37 millones → 2.463 páginas) |
| Ventas del mes de un vendedor | 34,4 ms | 10,1 ms | **3,4×** | `random_page_cost` = 1,1 (SSD) |
| Kardex de un producto | 11,8 ms | 9,1 ms | 1,3× (45× menos páginas) | Índice **cubriente** → Index Only Scan |
| Top 10 de 30 días | 47,0 ms | 38,7 ms | 1,2× | El plan ya era correcto: para eso está la vista materializada (0,03 ms) |
| **Escritura** (50.000 inserts) | 343 ms | 372–408 ms | **~10–20 % más lento** | El precio de los índices |

Las dos mayores mejoras **no vinieron de índices** sino de reescribir consultas. Un índice compuesto que parecía obvio tuvo `idx_scan = 0` y se eliminó. Análisis completo en [docs/07_rendimiento.md](docs/07_rendimiento.md).

---

## Seguridad

| | Vendedor | Encargado | Admin |
|---|---|---|---|
| Ver ventas | **solo las suyas** (RLS) | todas | todas |
| Ver costos y ganancia | ❌ (permiso por columna) | ✅ | ✅ |
| Vender / anular | ✅ por la API (anula solo lo suyo, dentro de 15 min) | ✅ | ✅ |
| Compras, ajustes, reportes | ❌ (solo mermas) | ✅ | ✅ |
| Gestionar maestros y precios | ❌ | ❌ | ✅ |
| Auditoría | ❌ | ❌ | solo lectura |
| `INSERT` directo en ventas · `UPDATE` de stock · `DELETE` de auditoría | ❌ | ❌ | ❌ |

Nadie tiene `INSERT` sobre las ventas: se escribe solo por funciones `SECURITY DEFINER` que validan. Las vistas usan `security_invoker` para respetar la RLS, y la auditoría registra `session_user` (la persona real, no el dueño de la función). [docs/08_seguridad.md](docs/08_seguridad.md)

---

## Decisiones técnicas

| Decisión | Por qué |
|---|---|
| `NUMERIC` para el dinero, nunca `float` | En punto flotante, `0.1 + 0.2 ≠ 0.3` |
| `GENERATED ALWAYS AS IDENTITY` + `OVERRIDING SYSTEM VALUE` en la carga | Impide cargar IDs a mano por error; en una migración el override es explícito |
| Restricciones **con nombre** | El error dice `ck_productos_precio_venta`, no `productos_check1` |
| `run_all.sql` en **una transacción** | El DDL de PostgreSQL es transaccional: nunca queda un esquema a medias |
| Carga masiva con triggers desactivados + **verificación final** | Triggers: 0,75 ms por venta (bien para OLTP, lento para 81.000 líneas). La carga se valida: stock = movimientos, kardex nunca negativo, pagos = total |
| Read Committed + `FOR UPDATE` ordenado por id | Sin reintentos en la hora pico y sin deadlocks; `SERIALIZABLE` obligaría a reintentar |
| **Constraint trigger diferido** para "pagos = total" | Una venta se arma en varias sentencias: la regla solo vale al COMMIT |
| Registros **inmutables** (detalle, pagos, movimientos, auditoría) | Un error se corrige con un registro nuevo, como en contabilidad |
| Auditoría con **diff jsonb** | Un cambio de precio ocupa unos 60 bytes, no la fila entera |
| Una sola definición por cifra (`_resumen_diario`) | La vista materializada y la vista en vivo no pueden dar números distintos |
| SQLSTATE estándar + propios (`K0001`…) | La aplicación reacciona según el código, no según el texto |
| Semilla fija (`setseed`) y `fecha_fin` | Mismos datos en cada build: los números de esta documentación son reproducibles |
| Healthcheck por **TCP**, no por socket | Durante la inicialización, la imagen oficial levanta un servidor temporal solo por socket: un `pg_isready` por socket diría *healthy* con la base todavía vacía. Lo detectó la verificación final desde cero |

---

## Tests

```
docker compose exec db bash /kiosco/tests/run_tests.sh

  [OK]    run_all.sql (2196 ventas de prueba)
  [OK]    test_restricciones: 19 casos
  [OK]    test_triggers: 27 casos
  [OK]    test_funciones: 48 casos
  [OK]    test_vistas: 13 casos
  [OK]    test_seguridad: 39 casos
  [OK]    B esperó 1535 ms al lock de A y luego recibió: Stock insuficiente: "Última unidad" (disponible 0, pedido 1)
SUITE OK
```

Construye una base descartable desde cero y sale con código distinto de 0 si algo falla, así que sirve tal cual para CI. Los tests verifican sobre todo **lo que se rechaza**: el primer test del proyecto encontró un bug en un `CHECK`, porque `btrim(NULL) <> ''` da `NULL` y un CHECK con `NULL` **acepta** la fila.

---

## Backup y restore

```
BACKUP VERIFICADO: kiosco_20261130_155457.dump restaura una base idéntica y funcional.
  [IDÉNTICO] tablas (md5 de cada una) · secuencias · objetos · 330 permisos · configuración
  [OK] test_triggers y test_seguridad sobre la base restaurada
```

`pg_dump` en formato custom (2,6 MB, 0,5 s), más los roles con `pg_dumpall --globals-only`. La verificación restaura en otra base y compara todo. En el camino encontró una trampa: una restauración "a secas" pierde el `search_path` y los permisos de la base, y **el DBA no lo nota** porque su usuario se llama igual que el esquema. [docs/09_backup_restore.md](docs/09_backup_restore.md)

---

## Reportes en Python

```powershell
python -m venv .venv
.\.venv\Scripts\pip install -r scripts\requirements.txt
.\.venv\Scripts\python scripts\reportes.py
```

Genera `salida/reportes_kiosco_AAAAMMDD.xlsx` (hoja de resumen con KPIs y gráficos, más una hoja por reporte con formato, filtros y un mapa de calor nativo de Excel) y 4 gráficos. El script **solo consulta**: los cálculos viven en la base, así que el Excel y `psql` siempre coinciden. Se conecta en modo de solo lectura (`default_transaction_read_only`).

| | |
|---|---|
| ![Venta diaria nominal vs real](docs/img/01_venta_mensual_nominal_vs_real.png) | ![Curva ABC](docs/img/02_pareto_abc.png) |
| ![Margen por categoría](docs/img/03_margen_por_categoria.png) | ![Mapa de calor](docs/img/04_mapa_de_calor.png) |

---

## Estructura

```
kiosco-db/
├── docker-compose.yml        PostgreSQL 18, puerto 127.0.0.1:5433
├── run_all.sql               construye todo, en una transacción
├── schema/                   tipos, dominios, 13 tablas, índices de FK
├── functions/                registrar_venta, anular_venta, ajustar_stock, registrar_compra, conteo
├── triggers/                 stock, ventas, compras, auditoría, inmutabilidad
├── views/                    vistas, vistas materializadas, refresco
├── data/                     generador de datos (semilla fija) y verificación de la carga
├── performance/              índices, benchmark de 3 fases
├── security/                 roles, permisos, RLS
├── reports/                  7 reportes SQL
├── tests/                    5 suites, runner y demo de concurrencia
├── scripts/                  backup / restore / verificación · reportes.py
└── docs/                     un documento por etapa (01 a 09) + gráficos
```

## Documentación por etapa

| | |
|---|---|
| [01 · Modelo y normalización](docs/01_modelo_er.md) | [06 · Reportes avanzados](docs/06_reportes.md) |
| [02 · Transacciones y concurrencia](docs/02_transacciones.md) | [07 · Rendimiento](docs/07_rendimiento.md) |
| [03 · Triggers](docs/03_triggers.md) | [08 · Seguridad](docs/08_seguridad.md) |
| [04 · Funciones y procedimientos](docs/04_funciones.md) | [09 · Backup y restore](docs/09_backup_restore.md) |
| [05 · Vistas y vistas materializadas](docs/05_vistas.md) | |

Cada documento termina con **preguntas probables de entrevista** y sus respuestas.

---

*Datos ficticios generados por el propio proyecto (nombres, CUIT, códigos EAN y emails `@example.com`). Productos genéricos, sin marcas.*
