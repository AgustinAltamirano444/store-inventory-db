# 03 · Triggers

Los triggers hacen que las reglas del negocio se cumplan **sin importar qué programa escriba en la base**: la app de caja, un script de carga o alguien con `psql`. En la etapa 4 la venta "a mano" tenía 7 pasos; con los triggers, la aplicación solo inserta la cabecera, las líneas y el pago. El stock, los movimientos y la auditoría quedan garantizados.

```powershell
docker compose exec db psql -U kiosco -d kiosco -q -f /kiosco/tests/test_triggers.sql
```

---

## 1. Idea central: un solo lugar modifica el stock

```mermaid
flowchart TD
    DV["INSERT detalle_ventas"] -->|"BEFORE: valida y completa precio/costo"| DV2["fila de detalle"]
    DV2 -->|"AFTER"| MV
    DC["INSERT detalle_compras"] -->|"AFTER (+ actualiza precio_costo)"| MV
    AN["UPDATE ventas SET estado = 'anulada'"] -->|"AFTER, una fila por línea"| MV
    AJ["ajustar_stock() — etapa 6"] --> MV
    MV["INSERT movimientos_stock<br/>(CHECK: signo, referencias, motivo)"] -->|"AFTER: trg_movimiento_aplicar"| UP
    UP{"UPDATE productos<br/>SET stock = stock + cantidad<br/>WHERE stock + cantidad >= 0"}
    UP -->|"0 filas"| ERR["ERROR K0001<br/>Stock insuficiente"]
    UP -->|"1 fila"| AUD["trg_auditoria:<br/>guarda stock antes → después"]
```

Ventas, compras, anulaciones y ajustes **no tocan `stock_actual`**: solo insertan un movimiento. El único código que suma o resta stock es `trg_movimiento_aplicar`. Consecuencias:

- **"stock_actual = SUM(movimientos)" se cumple por construcción**, no por disciplina.
- El bloqueo de stock negativo, con un mensaje claro, está escrito **una sola vez**.
- El `UPDATE` es relativo y condicional (escenario 3 de la etapa 4), así que es correcto ante concurrencia aunque quien llama se olvide del `FOR UPDATE`.

---

## 2. Inventario de triggers

| Tabla | Trigger | Momento | Qué hace |
|---|---|---|---|
| `movimientos_stock` | `trg_movimiento_aplicar` | AFTER INSERT | Aplica el movimiento al stock; rechaza si quedaría negativo (K0001) |
| `productos` | `trg_productos_guardia` | BEFORE INSERT/UPDATE | Impide tocar `stock_actual` a mano y crear productos con stock (K0002); mantiene `actualizado_en` |
| `detalle_ventas` | `trg_detalle_venta_validar` | BEFORE INSERT | Venta no anulada, producto activo, cantidad entera si se vende por unidad (K0004); completa precio y costo vigentes |
| `detalle_ventas` | `trg_detalle_venta_movimiento` | AFTER INSERT | Genera el movimiento `venta` (−cantidad) |
| `detalle_compras` | `trg_detalle_compra_ingresar` | AFTER INSERT | Genera el movimiento `compra` (+cantidad) y actualiza `precio_costo` |
| `ventas` | `trg_ventas_guardia` | BEFORE UPDATE | Solo se permite anular, una vez (K0003) |
| `ventas` | `trg_venta_anulada_devolver_stock` | AFTER UPDATE OF estado **WHEN** confirmada→anulada | Devuelve el stock: un movimiento `anulacion_venta` por línea |
| `pagos` | `trg_pago_validar` | BEFORE INSERT | Medio activo; cuotas solo si el medio las admite; no cobra ventas anuladas (K0004) |
| `ventas`, `detalle_ventas`, `pagos` | `trg_venta_cuadra` | **CONSTRAINT TRIGGER diferido** | Al COMMIT: la venta tiene líneas y los pagos suman exactamente el total (K0005) |
| 9 tablas modificables | `trg_auditoria` | AFTER I/U/D | Auditoría genérica |
| detalles, pagos, movimientos, auditoría (+ DELETE de ventas y compras) | `trg_inmutable` | BEFORE U/D, BEFORE TRUNCATE | Registros inmutables (K0003) |

### Códigos de error propios

Los triggers lanzan errores con un `SQLSTATE` propio (clase `K0`, que PostgreSQL no usa). Así la aplicación decide qué hacer **por código**, sin interpretar el texto del mensaje:

| SQLSTATE | Significado | Ejemplo real de la salida de los tests |
|---|---|---|
| `K0001` | Stock insuficiente | Stock insuficiente para "Producto trigger": disponible 7, se intentó descontar 50 |
| `K0002` | Stock modificado sin movimiento | stock_actual no se modifica directamente (producto 231) |
| `K0003` | Registro inmutable / operación no permitida | La tabla "auditoria" no admite TRUNCATE: sus registros son inmutables |
| `K0004` | Regla de negocio de venta o pago | "Producto trigger" se vende por unidad: la cantidad debe ser entera (se indicó 1.5) |
| `K0005` | Venta descuadrada (al COMMIT) | La venta 43893 no cuadra: total $150.00, pagado $100.00 |

---

## 3. Decisiones de diseño

### BEFORE vs AFTER

- **BEFORE** sirve para **validar y modificar la fila que se está escribiendo** (`NEW.precio_unitario := ...`). Los `NOT NULL` y `CHECK` de la tabla se evalúan **después** de los BEFORE triggers. Por eso la aplicación puede omitir el precio y el trigger lo completa antes de que se exija el `NOT NULL`.
- **AFTER** sirve para **efectos en otras tablas**. En `movimientos_stock` el trigger es AFTER a propósito: primero se validan los CHECK del propio movimiento (una merma con cantidad positiva se rechaza ahí) y solo un movimiento válido llega a tocar el stock.

### Constraint trigger diferido: reglas que solo valen al final

"Los pagos suman el total" **siempre es falso a mitad de camino**: después de la cabecera no hay líneas, y después de las líneas no hay pagos. Un CHECK o un trigger normal lo rechazaría. `CREATE CONSTRAINT TRIGGER ... DEFERRABLE INITIALLY DEFERRED` posterga la verificación **hasta el COMMIT**. Si en ese momento no cuadra, se deshace toda la transacción. Los tests la fuerzan antes con `SET CONSTRAINTS ALL IMMEDIATE`.

### Anular devuelve el stock, siempre

La devolución del stock está en un trigger `AFTER UPDATE OF estado ... WHEN (OLD.estado = 'confirmada' AND NEW.estado = 'anulada')`. La cláusula `WHEN` evita invocar la función cuando no corresponde. Como vive en la base, **no existe forma de anular una venta sin devolver la mercadería**. `anular_venta()` (etapa 6) solo valida permisos y motivo.

### Inmutabilidad: el pasado no se reescribe

Los detalles, los pagos, los movimientos y la auditoría no admiten `UPDATE` ni `DELETE`, y las ventas y compras no se borran. Un error se corrige con un **registro nuevo** (una anulación, un ajuste), como en contabilidad. Hace falta un trigger aparte para `TRUNCATE`, porque `TRUNCATE` no dispara los triggers de fila: si no, `TRUNCATE auditoria` borraría todo sin aviso.

### Auditoría: solo lo que cambió

Para un `UPDATE`, el trigger compara `to_jsonb(OLD)` con `to_jsonb(NEW)` y guarda **solo las claves que difieren**:

```
tabla = productos, id_registro = 231, operacion = UPDATE
datos_antes   = {"stock_actual": 10.000}
datos_despues = {"stock_actual": 7.000}
```

Guardar la fila entera ocuparía unos 400 bytes por cambio; el diff, unos 60. Además, se lee mejor: muestra directamente qué cambió. Un `UPDATE` que no cambia nada no genera registro. El nombre de la PK se pasa como argumento del trigger (`fn_auditoria('id_producto')`), así **una sola función sirve para las 9 tablas**.

### `SECURITY DEFINER` y `session_user`

Las funciones que escriben en `auditoria` y `movimientos_stock` son `SECURITY DEFINER`: corren con los permisos de su dueño. En la etapa 10 esto permite que **ningún rol de aplicación tenga permiso de escritura sobre la auditoría**; solo los triggers pueden escribirla.

Hay una trampa: dentro de una función `SECURITY DEFINER`, `current_user` es **el dueño de la función**, no la persona conectada. Si la auditoría guardara `current_user`, todos los cambios aparecerían hechos por el administrador. Por eso guarda `session_user`, el usuario real de la conexión.

Llevan además `SET search_path = kiosco, pg_temp`: sin eso, un usuario podría crear una tabla `auditoria` en su propio esquema y "desviar" la escritura.

### `pg_trigger_depth()` como guardia

`stock_actual` solo puede cambiar desde dentro de otro trigger: profundidad 2 o más. Un `UPDATE` escrito por una persona tiene profundidad 1 y se rechaza con K0002. Es una protección contra **errores de programación**. La protección de **seguridad** son los permisos por columna de la etapa 10: un usuario sin permiso de `UPDATE` sobre `stock_actual` no puede tocarlo por ningún camino.

---

## 4. ¿Cuánto cuestan?

Medido sobre la base cargada con 2.000 ventas de 2 líneas + 1 pago cada una (no incluye el chequeo diferido del COMMIT):

| Modo | ms por venta |
|---|---|
| Con triggers | **0,75** |
| Sin triggers (`session_replication_role = replica`) | 0,08 |

Los triggers hacen la venta **unas 9 veces más lenta**: cada venta genera además 2 movimientos, 2 actualizaciones de stock y 4 filas de auditoría. En términos absolutos son **menos de 1 ms**, cuando una caja registra una venta cada uno o dos minutos. En OLTP el costo es despreciable.

En una **carga masiva**, en cambio, sí pesa: 43.000 ventas tardarían unos 32 s solo en triggers. Por eso la carga de `data/` desactiva los triggers, calcula todo con SQL por conjuntos y **verifica** el resultado al final (etapa 3).

---

## 5. Cuándo NO usar triggers

Los triggers tienen un costo de mantenimiento: **la lógica queda "escondida"**. Un `INSERT` en una tabla termina modificando otras tres, y quien lee el código de la aplicación no lo ve. El criterio usado:

- **Sí, en un trigger**: invariantes que **ningún camino** puede saltearse (stock = movimientos, inmutabilidad, auditoría, devolución de stock al anular).
- **No, en una función** (etapa 6): orquestación de un caso de uso (registrar una venta completa con su pago, decidir quién puede anular). Es lógica que se llama explícitamente y se lee de corrido.

---

## 6. Preguntas probables de entrevista

**¿Por qué el stock se descuenta en el trigger de movimientos y no en el de detalle de ventas?**
Para que haya un único punto que modifica el stock. Ventas, compras, anulaciones y ajustes generan un movimiento, y el movimiento aplica el cambio. La regla "stock = suma de movimientos" no depende de que cada camino lo haga bien.

**¿Qué es un constraint trigger diferido y para qué lo usaste?**
Es un trigger que se ejecuta al COMMIT en lugar de en cada sentencia. Lo uso para validar que los pagos sumen el total de la venta: una regla que a mitad de la transacción siempre es falsa y solo tiene sentido al final.

**¿Qué diferencia hay entre current_user y session_user?**
`session_user` es quien se conectó; `current_user` es con qué permisos se está ejecutando en este momento. Dentro de una función `SECURITY DEFINER` son distintos, y para auditar importa el primero.

**¿Los triggers no hacen lento el sistema?**
Lo medí: 0,75 ms por venta contra 0,08 ms sin triggers. Es 9 veces más, pero menos de 1 ms por operación, irrelevante para una caja. Para cargas masivas los desactivo y verifico al final.
