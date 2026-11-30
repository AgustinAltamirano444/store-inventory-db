# 02 · Transacciones y concurrencia

Todo lo de este documento se reproduce con un comando, sobre una base descartable (`kiosco_demo`) que no toca los datos del portfolio:

```powershell
docker compose exec db bash /kiosco/tests/transacciones/demo.sh
```

---

## 1. Una venta es una transacción

Registrar una venta toca **cinco tablas**: `ventas`, `detalle_ventas`, `productos` (stock), `movimientos_stock` y `pagos`. Si se corta la luz entre el paso 3 y el 4, no puede quedar un ticket cobrado con el stock sin descontar. Por eso todo va entre `BEGIN` y `COMMIT`: **se graba todo o no se graba nada**.

Flujo ([tests/transacciones/_registrar_venta.sql](../tests/transacciones/_registrar_venta.sql)):

| Paso | Sentencia | Por qué |
|---|---|---|
| 1 | `SELECT ... FROM productos ... ORDER BY id_producto FOR UPDATE` | Bloquea las filas de los productos del ticket hasta el final de la transacción. |
| 2 | Validar existencia, `activo` y `stock_actual >= cantidad` | Gracias al lock, lo validado sigue siendo cierto en el paso 5. |
| 3 | `INSERT INTO ventas ... RETURNING id_venta` | Cabecera. |
| 4 | `INSERT INTO detalle_ventas` con `precio_venta` y `precio_costo` vigentes | Snapshot del precio histórico. |
| 5 | `UPDATE productos SET stock_actual = stock_actual - cantidad` | Descuento **relativo** (ver §3, escenario 1). |
| 6 | `INSERT INTO movimientos_stock` | Historial: stock = suma de movimientos. |
| 7 | `INSERT INTO pagos` por el total exacto | |
| 8 | `COMMIT`, o `ROLLBACK` si falló la validación | |

### Resultado real

```
== Caso 1: 2 gaseosas + 3 alfajores (hay stock) ==
   -> COMMIT: venta 1 registrada (cabecera + detalle + stock + movimientos + pago).

== Caso 2: 1 gaseosa + 50 alfajores (NO hay stock de alfajores) ==
   -> ROLLBACK: stock insuficiente o producto inválido. No se grabó NADA.
   La gaseosa SÍ tenía stock, pero no se descontó: todo o nada (atomicidad).
```

### Defensa en profundidad: el CHECK como última barrera

El caso 3 simula un programa con un bug que **se saltea la validación**: inserta la cabecera y descuenta 100 alfajores habiendo 2.

```
ERROR:  new row for relation "productos" violates check constraint "ck_productos_stock"
ERROR:  current transaction is aborted, commands ignored until end of transaction block
```

`CHECK (stock_actual >= 0)` rechaza el UPDATE, y PostgreSQL marca la transacción entera como abortada: **la cabecera que ya se había insertado tampoco queda**. La validación en el código da un mensaje claro; el CHECK garantiza que ni siquiera un código con errores corrompa los datos.

### Las secuencias no son transaccionales

```
 ventas_grabadas | max_id_venta | id_usado_por_la_venta_fallida | ultimo_valor_secuencia
               1 |            1 |                             2 |                      2
```

El `ROLLBACK` deshizo la fila, pero **no devolvió el número 2**. Es a propósito: si las secuencias fueran transaccionales, cada venta tendría que esperar a que la anterior terminara para saber qué número tomar. Consecuencia práctica: **un número de comprobante fiscal correlativo y sin huecos no se toma de un `IDENTITY`**, sino de una tabla de numeración bloqueada con `FOR UPDATE`.

---

## 2. Niveles de aislamiento en PostgreSQL

El aislamiento define **qué ve una transacción de lo que hacen las demás mientras ella corre**.

| Nivel | Lectura sucia | Lectura no repetible | Fantasmas | Anomalía de serialización | Comportamiento en PostgreSQL |
|---|---|---|---|---|---|
| Read Uncommitted | ✗ | ✓ | ✓ | ✓ | Se comporta igual que Read Committed |
| **Read Committed** (default) | ✗ | ✓ | ✓ | ✓ | Cada **sentencia** ve lo confirmado hasta su inicio |
| Repeatable Read | ✗ | ✗ | ✗ * | ✓ | Toda la **transacción** ve una foto (snapshot) fija |
| Serializable | ✗ | ✗ | ✗ | ✗ | Como si las transacciones hubieran corrido de a una |

✓ = puede ocurrir · ✗ = no ocurre · \* el estándar SQL los permite en Repeatable Read; PostgreSQL, gracias a MVCC con snapshots, no.

- **Lectura sucia**: leer datos de otra transacción que todavía no hizo COMMIT. **Nunca** pasa en PostgreSQL.
- **Lectura no repetible**: leer la misma fila dos veces en una transacción y obtener valores distintos.
- **Fantasma**: repetir un `WHERE` y que aparezcan filas nuevas.
- **Anomalía de serialización**: un resultado que no se podría obtener ejecutando las transacciones de a una, en ningún orden.

**MVCC** (*Multi-Version Concurrency Control*): un `UPDATE` no pisa la fila, crea una versión nueva. Por eso **los lectores no bloquean a los escritores ni al revés**. Solo dos escrituras sobre la misma fila se esperan entre sí.

---

## 3. La condición de carrera: dos ventas, una sola unidad

Dos cajas venden al mismo tiempo el **último** alfajor. Cada escenario de la demo lanza **dos sesiones reales** de `psql` en paralelo; B arranca 0,5 s después de A. Los tiempos de abajo son la salida real (minuto:segundo).

### Escenario 1: ingenuo (el bug clásico)

```sql
SELECT stock_actual FROM productos WHERE ...;      -- lee 1
-- ... la cajera termina de cobrar ...
UPDATE productos SET stock_actual = <lo que leí - 1>;   -- valor ABSOLUTO
```

```
49:26.955 [A] lee stock = 1.000
49:27.454 [B] lee stock = 1.000
49:28.967 [A] COMMIT: vendió 1 (escribió stock = 0.000)
49:29.464 [B] COMMIT: vendió 1 (escribió stock = 0.000)
Resultado: stock_actual = 0 | unidades vendidas = 2 | stock según movimientos = -1 | *** INCONSISTENTE ***
```

**Se vendieron 2 unidades teniendo 1, y el sistema dice que el stock es 0.** Es una *actualización perdida* (lost update): B pisó el cambio de A con un valor calculado a partir de un dato viejo.

Ni siquiera el `CHECK (stock_actual >= 0)` lo detecta, porque **0 es un valor válido**. Lo único que delata el error es la conciliación contra los movimientos (−1). Esto muestra por qué vale la pena tener el historial de movimientos.

### Escenario 2: `SELECT ... FOR UPDATE` (bloqueo pesimista) ✅

```
49:29.528 [A] obtiene el lock, lee stock = 1.000
49:30.028 [B] pide el lock (SELECT ... FOR UPDATE)        <- B queda ESPERANDO
49:31.540 [A] COMMIT: vendió 1 (libera el lock)
49:31.540 [B] obtiene el lock, lee stock = 0.000           <- mismo milisegundo
49:33.544 [B] ROLLBACK: sin stock
Resultado: stock_actual = 0 | unidades vendidas = 1 | CONSISTENTE
```

B se bloquea en el `SELECT` y se despierta **en el mismo milisegundo** del COMMIT de A, leyendo el valor ya actualizado.

### Escenario 3: UPDATE condicional atómico ✅

```sql
UPDATE productos SET stock_actual = stock_actual - 1
WHERE id_producto = $1 AND stock_actual >= 1;    -- 1 fila = vendido, 0 filas = sin stock
```

```
49:33.609 [A] filas actualizadas: 1
49:34.108 [B] UPDATE ... WHERE stock_actual >= 1          <- espera la fila
49:35.619 [A] COMMIT: vendió 1
49:35.619 [B] filas actualizadas: 0                         <- re-evaluó el WHERE
Resultado: stock_actual = 0 | unidades vendidas = 1 | CONSISTENTE
```

Validar y descontar en **una sola sentencia**. Cuando A confirma, PostgreSQL **vuelve a evaluar el `WHERE` de B sobre la versión nueva de la fila** (en Read Committed), y ya no se cumple.

### Escenario 4: el mismo código ingenuo, en REPEATABLE READ ✅ (con reintento)

```
49:35.683 [A] lee stock = 1.000 (REPEATABLE READ)
49:36.188 [B] lee stock = 1.000 (REPEATABLE READ)
49:37.694 [A] COMMIT: vendió 1
49:38.191 [B] intenta UPDATE stock = 0.000
49:38.196 [B] ERROR 40001: could not serialize access due to concurrent update -> la aplicación reintenta
49:38.328 [B-reintento] lee stock = 0.000 (REPEATABLE READ)
49:40.332 [B-reintento] ROLLBACK: sin stock
Resultado: stock_actual = 0 | unidades vendidas = 1 | CONSISTENTE
```

Sin cambiar el código, el aislamiento más alto **detecta** el conflicto y aborta B con `SQLSTATE 40001`. El costo: **la aplicación está obligada a reintentar** la transacción completa (acá lo hace `demo.sh`).

---

## 4. ¿Qué estrategia usa el sistema y por qué?

| Estrategia | Ventaja | Costo | Cuándo |
|---|---|---|---|
| `FOR UPDATE` (pesimista) | Simple, sin reintentos, el flujo "validar y después actuar" se lee claro | Los otros esperan; hay que cuidar el orden de bloqueo | **Varias filas calientes** con lógica entre la lectura y la escritura: **una venta** |
| UPDATE condicional | Una sola sentencia, el menor tiempo de bloqueo | Solo sirve si la regla entra en un `WHERE` | Descontar un único contador |
| Repeatable Read / Serializable (optimista) | Protege también lo que uno se olvidó de bloquear | Reintentos obligatorios; con mucha contención, muchos abortos | Lógica compleja con pocos conflictos |

**Decisión: `registrar_venta()` (etapa 6) usa Read Committed + `FOR UPDATE` ordenado por `id_producto`.**

- En un kiosco los productos "calientes" (cigarrillos, gaseosas) se venden todo el tiempo. Con el enfoque optimista habría muchos reintentos justo en la hora pico.
- Una venta tiene lógica entre leer y escribir (validar activo, precio, stock de varias líneas). Bloquear primero hace que todo lo validado siga siendo cierto hasta el COMMIT.
- El UPDATE condicional queda como **segunda red**: el trigger de la etapa 5 descuenta con `stock - cantidad`, nunca con un valor absoluto.

### Deadlocks: bloquear siempre en el mismo orden

El ticket 1 lleva {alfajor, gaseosa} y el ticket 2 {gaseosa, alfajor}. Si cada uno bloquea en el orden en que se escanearon los productos, 1 toma el alfajor, 2 toma la gaseosa y cada uno espera al otro para siempre. PostgreSQL lo detecta (después de `deadlock_timeout`, 1 s por defecto) y aborta a uno con `40P01`. La prevención es **bloquear siempre en el mismo orden**: `ORDER BY id_producto FOR UPDATE`. Así nunca se forma un ciclo de espera.

### Otras herramientas que conviene conocer

- `FOR UPDATE NOWAIT`: falla de inmediato si la fila está bloqueada, en lugar de esperar.
- `SET lock_timeout = '3s'`: espera como máximo 3 segundos. En una caja es mejor un "reintente" que una pantalla congelada.
- `FOR UPDATE SKIP LOCKED`: saltea las filas bloqueadas. Sirve para colas de trabajo, **no** para stock.
- `FOR NO KEY UPDATE`: un lock más liviano que no bloquea los INSERT de tablas hijas que referencian la fila por FK.

---

## 5. Preguntas probables de entrevista

**¿Qué es una actualización perdida y cómo la evitás?**
Dos transacciones leen el mismo valor y ambas escriben un resultado calculado a partir de él; la segunda pisa a la primera. Se evita bloqueando la fila (`FOR UPDATE`), escribiendo de forma relativa con la condición en el `WHERE`, o subiendo el aislamiento y reintentando. Tengo una demo que la reproduce con dos sesiones reales.

**¿Por qué no usás SERIALIZABLE y listo?**
Porque traslada el problema a la aplicación: hay que reintentar ante `40001`, y en productos muy vendidos los reintentos aumentan justo en la hora pico. Para un punto de contención conocido (el stock), el bloqueo pesimista es más simple y predecible.

**Si tenés `CHECK (stock >= 0)`, ¿para qué el `FOR UPDATE`?**
Porque el CHECK no detecta una actualización perdida: en el escenario 1 el valor final es 0, que es válido. El CHECK protege contra valores imposibles; el lock protege contra la intercalación de transacciones.

**¿Por qué hay huecos en los números de venta?**
Porque las secuencias no se revierten con un ROLLBACK, a propósito, por rendimiento. Si se necesita numeración correlativa sin huecos (fiscal), se usa una tabla de numeración bloqueada dentro de la transacción.
