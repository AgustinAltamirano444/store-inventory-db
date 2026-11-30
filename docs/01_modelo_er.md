# 01 · Modelo de datos

Sistema de ventas y stock para un kiosco/almacén. PostgreSQL 18, esquema `kiosco`, moneda ARS.

---

## 1. Del ticket a las tablas: normalización

El punto de partida es lo que haría un comercio sin sistema: una planilla donde cada fila es "algo que pasó en una venta".

| ticket | fecha | vendedor | cliente | dni | producto | categoría | cant. | precio | medio_pago | monto |
|---|---|---|---|---|---|---|---|---|---|---|
| 1001 | 03/02 10:15 | Ana | Juan Pérez | 30111222 | Coca 500 | Bebidas | 2 | 1800 | Efectivo | 2000 |
| 1001 | 03/02 10:15 | Ana | Juan Pérez | 30111222 | Coca 500 | Bebidas | 2 | 1800 | Débito | 1600 |
| 1001 | 03/02 10:15 | Ana | Juan Pérez | 30111222 | Alfajor | Golosinas | 1 | 900 | Efectivo | 2000 |
| 1001 | 03/02 10:15 | Ana | Juan Pérez | 30111222 | Alfajor | Golosinas | 1 | 900 | Débito | 1600 |

Esta planilla tiene las tres **anomalías** clásicas:

- **De actualización**: si "Golosinas" pasa a llamarse "Kiosco", hay que cambiar miles de filas, y si falta una quedan datos inconsistentes.
- **De inserción**: no se puede dar de alta un producto nuevo hasta que alguien lo compre.
- **De borrado**: si se borra la única venta de un producto, el producto desaparece.

### 1FN: valores atómicos y sin grupos repetidos

Un ticket tiene **N productos** y también **N pagos**. Son dos listas independientes, y al meterlas en la misma fila se obtiene su producto cartesiano: 2 productos × 2 pagos = 4 filas. Por eso en la tabla de arriba el ticket 1001 parece haber cobrado $7.200 cuando cobró $3.600. **Cualquier `SUM()` sobre esa planilla da mal.**

→ Cada lista va a su propia tabla: `detalle_ventas` (las líneas) y `pagos`.

> Técnicamente esto es una *dependencia multivaluada* y su eliminación corresponde a la 4FN, pero en la práctica aparece en este primer paso.

### 2FN: sin dependencias parciales de la clave

En `detalle_ventas` la clave es `(id_venta, id_producto)`.

- `nombre_producto` y `categoría` dependen **solo de `id_producto`** (de una parte de la clave) → van a `productos`.
- `fecha`, `vendedor` y `cliente` dependen **solo de `id_venta`** → van a la cabecera `ventas`.

En el detalle queda únicamente lo que depende de la clave completa: **cuántas unidades de ese producto se llevaron en ese ticket y a qué precio**.

### 3FN: sin dependencias transitivas

- En `productos`: `id_producto → id_categoria → nombre_categoria`. El nombre de la categoría depende de algo que no es clave → tabla `categorias`.
- En `ventas`: `id_venta → id_cliente → nombre, dni` → tabla `clientes`. Lo mismo con el vendedor → `empleados`.
- En `pagos`: `id_pago → id_medio_pago → nombre_medio` → `medios_pago`.

---

## 2. Decisiones donde *parece* que se rompe la 3FN

En una entrevista lo interesante es poder justificar las excepciones a las reglas.

### 2.1 `precio_unitario` y `costo_unitario` en `detalle_ventas`: **no** es redundancia

Parece duplicar `productos.precio_venta`, pero son **hechos distintos**:

- `productos.precio_venta` = el precio **de hoy**.
- `detalle_ventas.precio_unitario` = el precio **al que se vendió en ese ticket**.

Si el detalle leyera el precio desde `productos`, la suba de precios de mañana cambiaría la facturación del año pasado. Con el costo pasa lo mismo: sin `costo_unitario` histórico es imposible calcular la ganancia real de una venta pasada.

### 2.2 `productos.stock_actual`: redundancia **controlada**

La fuente de verdad del stock es `movimientos_stock`: el stock de un producto es la suma de todos sus movimientos. `stock_actual` es un valor derivado que se guarda igual por tres razones:

1. **Es el dato más leído del sistema**, porque se consulta en cada venta. Sumar todo el historial cada vez no escala.
2. **Es el punto de bloqueo para la concurrencia.** `SELECT ... FOR UPDATE` bloquea *filas*. Si el stock fuera una suma, no habría una fila que bloquear para que dos ventas simultáneas no vendan la misma última unidad (etapa 4).
3. **Permite un `CHECK (stock_actual >= 0)`**. Un CHECK solo puede validar columnas, no una suma sobre otra tabla.

La redundancia es aceptable porque **solo la modifican triggers dentro de la misma transacción** que inserta el movimiento, y porque existe una consulta de conciliación que debe devolver 0 filas:

```sql
SELECT p.id_producto, p.stock_actual, COALESCE(SUM(m.cantidad), 0) AS segun_movimientos
FROM kiosco.productos p
LEFT JOIN kiosco.movimientos_stock m USING (id_producto)
GROUP BY p.id_producto, p.stock_actual
HAVING p.stock_actual <> COALESCE(SUM(m.cantidad), 0);
```

Para que esto funcione, **el stock inicial también entra como movimiento** (vía compras), nunca con un `UPDATE` directo.

### 2.3 El total de la venta **no** se guarda

En cambio, `ventas` no tiene columna `total`: se calcula a partir del detalle en una vista.

**Criterio único** que explica ambas decisiones: *un dato derivado se guarda solo si se necesita para integridad o concurrencia y puede mantenerse de forma atómica*. `stock_actual` cumple las dos condiciones. `total` no cumple ninguna: sumar las líneas de un ticket es barato y guardarlo agregaría una fuente posible de inconsistencia.

### 2.4 `productos.precio_costo` = último costo de compra

Cada compra actualiza el costo del producto al último precio pagado (etapa 5). La alternativa es el **costo promedio ponderado (PPP)**, más preciso contablemente. Se eligió el último costo porque es lo que usa un comercio chico para fijar precios. Igual se puede mencionar que existe la otra opción.

---

## 3. Otras decisiones de diseño

| Decisión | Por qué |
|---|---|
| **Claves sustitutas** (`GENERATED ALWAYS AS IDENTITY`) + clave natural `UNIQUE` (`productos.codigo`) | El código de barras puede cambiar o reutilizarse, y el fiambre suelto no tiene EAN. Las FK numéricas son más chicas y rápidas. `IDENTITY` es el estándar SQL y, a diferencia de `SERIAL`, impide insertar IDs a mano por error. |
| **Consumidor final = `id_cliente NULL`** | La alternativa es una fila "Consumidor final" en `clientes`. Se eligió `NULL` porque expresa exactamente "cliente no identificado" y no mete datos falsos en una tabla maestra. El costo es usar `LEFT JOIN` + `COALESCE` en los reportes. |
| **`medios_pago` como tabla, no ENUM** | Es un catálogo que el negocio amplía (QR, Mercado Pago). Con una tabla basta un `INSERT`; un ENUM obliga a hacer `ALTER TYPE`. Los **ENUM se usan solo para valores fijos de los que depende el código**: estado de venta, rol, tipo de movimiento, unidad de medida. |
| **`NUMERIC(12,2)` para dinero, nunca `float`** | `0.1 + 0.2 = 0.30000000000000004` en punto flotante. Con dinero, los errores de redondeo son inaceptables. |
| **Cantidades `NUMERIC(12,3)` + `unidad_medida`** | Un almacén vende fiambre y queso por kg (0,250 kg). Para productos por unidad, un trigger exige que la cantidad sea entera. |
| **`timestamptz`** con zona `America/Argentina/Buenos_Aires` | Guarda instantes absolutos y evita ambigüedades si el servidor está en otra zona horaria. |
| **PK compuesta `(id_venta, id_producto)` en los detalles** | Un producto aparece **una sola vez** por ticket: si se escanea dos veces, se suma la cantidad. Evita líneas duplicadas que confunden los reportes. |
| **`UNIQUE (id_proveedor, nro_comprobante)` en compras** | Impide cargar dos veces la misma factura del proveedor, lo que duplicaría el stock. Error real y frecuente. |
| **Anulación lógica, nunca `DELETE`** | Una venta anulada conserva estado, quién, cuándo y por qué. Las ventas no se borran (auditoría y requisitos fiscales). Las FK quedan en `ON DELETE RESTRICT`. |
| **Cantidad con signo en `movimientos_stock`** | Entradas positivas y salidas negativas. El stock es un simple `SUM(cantidad)`, y el kardex (stock después de cada movimiento) se obtiene con `SUM() OVER (ORDER BY fecha)`, sin guardarlo. |
| **`auditoria` sin FKs, con `jsonb`** | Es genérica (un solo trigger sirve para cualquier tabla) y tiene que sobrevivir aunque el registro auditado deje de existir. Guarda el antes y el después completos. |
| **`empleados.usuario` = nombre del rol de PostgreSQL** | Conecta la sesión de base de datos con el empleado. Así *row-level security* puede filtrar "cada vendedor ve solo sus ventas" usando `current_user` (etapa 10). |

---

## 4. Diagrama entidad-relación

```mermaid
erDiagram
    CATEGORIAS ||--o{ PRODUCTOS : "clasifica"
    PROVEEDORES ||--o{ COMPRAS : "emite"
    EMPLEADOS ||--o{ COMPRAS : "recibe"
    COMPRAS ||--|{ DETALLE_COMPRAS : "contiene"
    PRODUCTOS ||--o{ DETALLE_COMPRAS : "se compra en"
    CLIENTES |o--o{ VENTAS : "realiza"
    EMPLEADOS ||--o{ VENTAS : "vende"
    EMPLEADOS |o--o{ VENTAS : "anula"
    VENTAS ||--|{ DETALLE_VENTAS : "contiene"
    PRODUCTOS ||--o{ DETALLE_VENTAS : "se vende en"
    VENTAS ||--|{ PAGOS : "se cobra con"
    MEDIOS_PAGO ||--o{ PAGOS : "tipo"
    PRODUCTOS ||--o{ MOVIMIENTOS_STOCK : "registra"
    VENTAS |o--o{ MOVIMIENTOS_STOCK : "origina"
    COMPRAS |o--o{ MOVIMIENTOS_STOCK : "origina"
    EMPLEADOS ||--o{ MOVIMIENTOS_STOCK : "responsable"

    CATEGORIAS {
        int id_categoria PK
        varchar nombre UK
        text descripcion
    }
    PRODUCTOS {
        int id_producto PK
        varchar codigo UK "EAN o codigo interno"
        varchar nombre
        int id_categoria FK
        unidad_medida unidad "unidad | kg"
        numeric precio_costo "mayor o igual a 0"
        numeric precio_venta "mayor a 0"
        numeric stock_actual "mayor o igual a 0, cache"
        numeric stock_minimo "mayor o igual a 0"
        boolean activo
        timestamptz creado_en
        timestamptz actualizado_en
    }
    PROVEEDORES {
        int id_proveedor PK
        varchar razon_social
        char cuit UK "NN-NNNNNNNN-N"
        varchar telefono
        varchar email
        varchar direccion
        boolean activo
    }
    CLIENTES {
        int id_cliente PK
        varchar dni UK "opcional"
        varchar nombre
        varchar apellido
        varchar email
        varchar telefono
        date fecha_alta
    }
    EMPLEADOS {
        int id_empleado PK
        varchar legajo UK
        varchar nombre
        varchar apellido
        varchar usuario UK "rol de PostgreSQL"
        rol_empleado rol "vendedor | encargado | administrador"
        date fecha_ingreso
        boolean activo
    }
    MEDIOS_PAGO {
        smallint id_medio_pago PK
        varchar nombre UK
        boolean permite_cuotas
        boolean activo
    }
    VENTAS {
        bigint id_venta PK
        timestamptz fecha_hora
        int id_cliente FK "NULL = consumidor final"
        int id_empleado FK
        estado_venta estado "confirmada | anulada"
        timestamptz anulada_en
        int anulada_por FK
        text motivo_anulacion
    }
    DETALLE_VENTAS {
        bigint id_venta PK, FK
        int id_producto PK, FK
        numeric cantidad "mayor a 0"
        numeric precio_unitario "precio historico"
        numeric costo_unitario "costo historico"
        numeric descuento "0 a subtotal de linea"
    }
    PAGOS {
        bigint id_pago PK
        bigint id_venta FK
        smallint id_medio_pago FK
        numeric monto "mayor a 0"
        smallint cuotas "1 o mas"
        varchar referencia "nro de operacion"
    }
    COMPRAS {
        int id_compra PK
        int id_proveedor FK
        int id_empleado FK
        varchar nro_comprobante
        timestamptz fecha_hora
    }
    DETALLE_COMPRAS {
        int id_compra PK, FK
        int id_producto PK, FK
        numeric cantidad "mayor a 0"
        numeric costo_unitario "mayor o igual a 0"
    }
    MOVIMIENTOS_STOCK {
        bigint id_movimiento PK
        int id_producto FK
        timestamptz fecha_hora
        tipo_movimiento tipo "compra | venta | anulacion_venta | ajuste | merma"
        numeric cantidad "con signo"
        bigint id_venta FK "si tipo es venta o anulacion"
        int id_compra FK "si tipo es compra"
        int id_empleado FK
        text motivo "obligatorio en ajuste y merma"
    }
    AUDITORIA {
        bigint id_auditoria PK
        varchar tabla
        text id_registro "PK de la fila auditada"
        varchar operacion "INSERT | UPDATE | DELETE"
        jsonb datos_antes
        jsonb datos_despues
        varchar usuario_db
        timestamptz fecha_hora
        bigint id_transaccion
    }
```

**Cómo leer la cardinalidad:** `||--o{` = "uno a cero-o-muchos"; `||--|{` = "uno a uno-o-muchos" (una venta tiene **al menos** una línea y un pago); `|o--o{` = el lado izquierdo es **opcional** (una venta puede no tener cliente).

---

## 5. Restricciones por tabla

| Tabla | Restricción | Para qué |
|---|---|---|
| `productos` | `UNIQUE (codigo)` | No se pueden tener dos productos con el mismo código de barras. |
| | `CHECK (precio_venta > 0)`, `CHECK (precio_costo >= 0)` | No hay precios negativos ni productos gratis por error. |
| | `CHECK (stock_actual >= 0)` | **Última barrera** contra el stock negativo, aunque fallen los triggers. |
| | `CHECK (stock_minimo >= 0)` | |
| | `nombre`, `codigo`, `id_categoria`, precios: `NOT NULL` | |
| `proveedores` | `UNIQUE (cuit)`, `CHECK (cuit ~ '^\d{2}-\d{8}-\d$')` | Formato de CUIT argentino. |
| `clientes`, `proveedores` | `CHECK (email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$')` | Validación mínima del email; la real se hace enviando un mail. |
| `clientes` | `UNIQUE (dni)` (admite varios NULL) | El DNI es opcional pero, si se carga, no puede repetirse. |
| `empleados` | `UNIQUE (legajo)`, `UNIQUE (usuario)` | |
| `ventas` | estado `confirmada` ⇒ campos de anulación en `NULL`; `anulada` ⇒ los tres completos | Una venta anulada siempre informa quién, cuándo y por qué. |
| | `CHECK (anulada_en >= fecha_hora)` | No se puede anular antes de vender. |
| `detalle_ventas` | `CHECK (cantidad > 0)`, `CHECK (precio_unitario >= 0)` | |
| | `CHECK (descuento BETWEEN 0 AND cantidad * precio_unitario)` | El descuento no puede dejar una línea en negativo. |
| `pagos` | `CHECK (monto > 0)`, `CHECK (cuotas >= 1)` | |
| `compras` | `UNIQUE (id_proveedor, nro_comprobante)` | No se puede cargar dos veces la misma factura. |
| `detalle_compras` | `CHECK (cantidad > 0)`, `CHECK (costo_unitario >= 0)` | |
| `movimientos_stock` | `CHECK (cantidad <> 0)` | Un movimiento de cero no tiene sentido. |
| | signo según tipo: `compra`/`anulacion_venta` > 0; `venta`/`merma` < 0; `ajuste` cualquiera | Una merma nunca suma stock. |
| | `CHECK ((tipo IN ('venta','anulacion_venta')) = (id_venta IS NOT NULL))` | El movimiento referencia la venta **si y solo si** viene de una venta. |
| | `CHECK ((tipo = 'compra') = (id_compra IS NOT NULL))` | Lo mismo para las compras. |
| | `CHECK (tipo NOT IN ('ajuste','merma') OR motivo IS NOT NULL)` | Todo ajuste manual tiene que estar justificado. |

---

## 6. Reglas que un CHECK **no** puede expresar

Un `CHECK` solo ve **la fila que se está escribiendo**. Las reglas que cruzan tablas o filas viven en triggers y funciones:

| Regla | Dónde vive | Etapa |
|---|---|---|
| No vender más que el stock disponible, con un mensaje claro | Trigger en `detalle_ventas` (el CHECK de `stock_actual` queda como respaldo) | 5 |
| La suma de los pagos tiene que igualar el total de la venta | `registrar_venta()` | 6 |
| Cantidad entera si el producto se vende por unidad | Trigger en `detalle_ventas` | 5 |
| Cuotas > 1 solo con un medio que lo permita | Trigger en `pagos` | 5 |
| Solo vende un empleado activo, un producto activo | `registrar_venta()` | 6 |
| No se puede anular dos veces la misma venta | `anular_venta()` | 6 |

---

## 7. Fuera de alcance (y cómo se extendería)

- **Facturación electrónica ARCA (ex AFIP)**: tablas `comprobantes` y CAE, vinculadas 1:1 con `ventas`.
- **IVA discriminado**: hoy los precios son finales al consumidor. Se agregaría `alicuota_iva` a `productos` y su snapshot al detalle.
- **Devoluciones parciales**: hoy se anula la venta completa. Se agregaría una tabla `devoluciones` con su propio tipo de movimiento.
- **Multi-sucursal**: `id_sucursal` en ventas, compras y movimientos; el stock pasaría a una tabla `stock (id_producto, id_sucursal)`.
- **Fiado / cuenta corriente** de clientes: tabla `cuenta_corriente` con un medio de pago "a cuenta".

---

## 8. Preguntas probables en una entrevista

**¿Por qué guardás el precio en el detalle si ya está en productos?**
Porque son hechos distintos: el precio actual y el precio al que se vendió. Si no lo guardo, cambiar un precio reescribe la historia.

**¿`stock_actual` no viola la 3FN?**
Es una redundancia deliberada y controlada. La fuente de verdad son los movimientos; la columna es un caché que mantienen triggers en la misma transacción, la necesito para bloquear con `FOR UPDATE` y tengo una consulta que verifica que coincidan.

**¿Por qué no borrás ventas?**
Por trazabilidad y requisitos fiscales. Una anulación es un evento nuevo, con responsable y motivo, que además devuelve el stock con un movimiento propio.

**¿Por qué el cliente es NULL y no una fila "Consumidor final"?**
`NULL` significa exactamente "no identificado". Una fila centinela mezcla datos falsos con reales y hay que acordarse de excluirla en cada reporte de clientes.
