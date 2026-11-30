-- =====================================================================
-- 03_indices_base.sql — Índices sobre claves foráneas.
--
-- PostgreSQL crea índices automáticamente para PRIMARY KEY y UNIQUE,
-- pero NO para las columnas de una FOREIGN KEY. Sin ellos:
--   * cada JOIN hijo->padre recorre la tabla hija entera;
--   * cada DELETE/UPDATE del padre hace un seq scan del hijo para
--     verificar el RESTRICT.
--
-- Criterio: se indexa una FK si la tabla hija es grande Y se hacen
-- JOINs o búsquedas por esa columna. Se omiten a propósito:
--   * FKs ya cubiertas por el primer campo de una PK compuesta
--     (detalle_ventas.id_venta, detalle_compras.id_compra);
--   * FKs de muy baja selectividad (pagos.id_medio_pago: ~4 valores);
--     un índice ahí nunca se usaría para leer, y el padre no se borra;
--   * FKs que no se consultan (ventas.anulada_por, compras.id_empleado).
--
-- Los índices orientados a REPORTES (por fecha, parciales, compuestos)
-- se agregan en la etapa 9, midiendo antes y después con EXPLAIN ANALYZE.
-- =====================================================================

CREATE INDEX ix_productos_categoria         ON kiosco.productos (id_categoria);
CREATE INDEX ix_compras_proveedor           ON kiosco.compras (id_proveedor);
CREATE INDEX ix_detalle_compras_producto    ON kiosco.detalle_compras (id_producto);
CREATE INDEX ix_ventas_cliente              ON kiosco.ventas (id_cliente);
CREATE INDEX ix_ventas_empleado             ON kiosco.ventas (id_empleado);
CREATE INDEX ix_detalle_ventas_producto     ON kiosco.detalle_ventas (id_producto);
CREATE INDEX ix_pagos_venta                 ON kiosco.pagos (id_venta);
CREATE INDEX ix_movimientos_producto        ON kiosco.movimientos_stock (id_producto);

-- No es FK, pero es LA consulta de auditoría: "historial de cambios del producto 42".
CREATE INDEX ix_auditoria_registro          ON kiosco.auditoria (tabla, id_registro);
