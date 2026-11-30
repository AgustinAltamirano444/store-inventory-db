"""
reportes.py — Ejecuta los reportes del kiosco y genera un Excel y gráficos.

    python -m venv .venv
    .venv\\Scripts\\pip install -r scripts\\requirements.txt
    .venv\\Scripts\\python scripts\\reportes.py                 # -> salida\\

Salida:
    salida/reportes_kiosco_AAAAMMDD.xlsx   una hoja por reporte + "Resumen" con KPIs y gráficos
    salida/graficos/*.png                  los 4 gráficos

Decisiones:
  * La lógica vive en la BASE (vistas, vistas materializadas, reports/*.sql);
    Python solo consulta, da formato y grafica. Un número se calcula en un
    único lugar: el Excel y psql siempre coinciden.
  * Conexión de SOLO LECTURA (default_transaction_read_only): aunque se
    conecte con un usuario con más permisos, el script no puede modificar nada.
  * Conexión por variables de entorno estándar de PostgreSQL (PGHOST, PGPORT,
    PGUSER, PGPASSWORD, PGDATABASE). Ninguna contraseña en el código.
"""
from __future__ import annotations

import argparse
import os
from datetime import date
from pathlib import Path

import matplotlib

matplotlib.use("Agg")                       # sin ventana: genera archivos
import matplotlib.pyplot as plt
import pandas as pd
import psycopg
from matplotlib.colors import LinearSegmentedColormap
from matplotlib.ticker import FuncFormatter
from openpyxl.drawing.image import Image as XLImage
from openpyxl.formatting.rule import ColorScaleRule
from openpyxl.styles import Alignment, Font, PatternFill
from openpyxl.utils import get_column_letter
from psycopg.types.numeric import FloatLoader

RAIZ = Path(__file__).resolve().parent.parent
INFLACION_MENSUAL = 1.022                   # el mismo parámetro de la simulación (data/00)

# --- Paleta (referencia validada del skill de visualización) ------------------
SUPERFICIE = "#fcfcfb"
TINTA = "#0b0b0b"
TINTA_2 = "#52514e"
TINTA_TENUE = "#898781"
GRILLA = "#e1e0d9"
EJE = "#c3c2b7"
SERIE_1 = "#2a78d6"                         # azul
SERIE_2 = "#eb6834"                         # naranja
RAMPA_AZUL = ["#cde2fb", "#9ec5f4", "#6da7ec", "#3987e5", "#256abf", "#184f95", "#0d366b"]


# =============================================================================
# Consultas
# =============================================================================
CONSULTAS: dict[str, str] = {
    "mensual": """
        SELECT mes, dias_con_ventas, tickets, facturacion, ganancia, margen_pct,
               ticket_promedio, venta_diaria_promedio,
               round(100 * (venta_diaria_promedio / LAG(venta_diaria_promedio) OVER (ORDER BY mes) - 1), 1)
                   AS var_diaria_pct
        FROM mv_ventas_mensuales
        ORDER BY mes""",

    "abc": """
        WITH f AS (
            SELECT p.id_producto, p.nombre, c.nombre AS categoria,
                   COALESCE(sum(l.importe), 0) AS facturacion
            FROM productos p
            JOIN categorias c USING (id_categoria)
            LEFT JOIN v_lineas_venta l
                   ON l.id_producto = p.id_producto AND l.estado = 'confirmada'
                  AND l.fecha_hora >= current_date - INTERVAL '12 months'
            WHERE p.activo
            GROUP BY p.id_producto, p.nombre, c.nombre
        ),
        a AS (
            SELECT f.*,
                   100 * facturacion / SUM(facturacion) OVER () AS pct,
                   100 * SUM(facturacion) OVER (ORDER BY facturacion DESC, id_producto ROWS UNBOUNDED PRECEDING)
                       / SUM(facturacion) OVER () AS pct_acumulado
            FROM f
        )
        SELECT row_number() OVER (ORDER BY pct_acumulado) AS puesto, nombre, categoria, facturacion,
               round(pct, 2) AS pct, round(pct_acumulado, 2) AS pct_acumulado,
               CASE WHEN pct_acumulado - pct < 80 THEN 'A'
                    WHEN pct_acumulado - pct < 95 THEN 'B' ELSE 'C' END AS clase
        FROM a
        ORDER BY pct_acumulado""",

    "categorias": """
        SELECT categoria, productos, facturacion, costo, ganancia, margen_pct, participacion_pct
        FROM v_ganancia_categoria
        ORDER BY ganancia DESC""",

    "vendedores": f"""
        WITH t AS (
            SELECT v.id_empleado, v.estado, v.fecha_hora,
                   extract(HOUR FROM v.fecha_hora) AS hora,
                   x.total
            FROM ventas v
            CROSS JOIN LATERAL (SELECT sum(importe) AS total FROM v_lineas_venta l
                                WHERE l.id_venta = v.id_venta) x
        )
        SELECT e.nombre || ' ' || e.apellido AS vendedor, e.rol::TEXT AS rol,
               mode() WITHIN GROUP (ORDER BY CASE WHEN t.hora < 15 THEN 'mañana' ELSE 'tarde-noche' END) AS turno,
               count(DISTINCT t.fecha_hora::DATE) AS dias_trabajados,
               count(*) FILTER (WHERE t.estado = 'confirmada') AS tickets,
               round(sum(t.total) FILTER (WHERE t.estado = 'confirmada')
                     / count(DISTINCT t.fecha_hora::DATE)) AS fact_nominal_por_dia,
               round(sum(t.total * power({INFLACION_MENSUAL}, (current_date - t.fecha_hora::DATE) / 30.4))
                     FILTER (WHERE t.estado = 'confirmada') / count(DISTINCT t.fecha_hora::DATE)) AS fact_real_por_dia,
               round(100.0 * count(*) FILTER (WHERE t.estado = 'anulada') / count(*), 2) AS pct_anuladas
        FROM t JOIN empleados e USING (id_empleado)
        GROUP BY e.id_empleado, e.nombre, e.apellido, e.rol
        ORDER BY fact_real_por_dia DESC""",

    "stock_bajo": """
        SELECT codigo, nombre, categoria, stock_actual, stock_minimo, venta_diaria_30d,
               dias_de_cobertura, proveedor_habitual
        FROM v_stock_bajo
        ORDER BY dias_de_cobertura NULLS LAST, faltante DESC""",

    # Reutiliza el archivo del reporte tal cual (SQL puro, sin comandos de psql).
    "sin_rotacion": (RAIZ / "reports" / "05_sin_rotacion.sql").read_text(encoding="utf-8"),

    "mapa_calor": """
        WITH dias AS (
            SELECT extract(ISODOW FROM d)::INT AS dow, count(*) AS n
            FROM generate_series((SELECT min(fecha_hora)::DATE FROM ventas),
                                 (SELECT max(fecha_hora)::DATE FROM ventas), INTERVAL '1 day') d
            GROUP BY 1
        )
        SELECT extract(HOUR FROM v.fecha_hora)::INT AS hora,
               extract(ISODOW FROM v.fecha_hora)::INT AS dow,
               round(count(*)::NUMERIC / min(d.n), 2) AS tickets_promedio
        FROM ventas v
        JOIN dias d ON d.dow = extract(ISODOW FROM v.fecha_hora)::INT
        WHERE v.estado = 'confirmada'
        GROUP BY 1, 2""",

    "kpis": """
        SELECT (SELECT min(dia) FROM mv_ventas_diarias)                       AS desde,
               (SELECT max(dia) FROM mv_ventas_diarias)                       AS hasta,
               (SELECT sum(tickets) FROM mv_ventas_diarias)                   AS tickets,
               (SELECT sum(facturacion) FROM mv_ventas_diarias)               AS facturacion,
               (SELECT sum(ganancia) FROM mv_ventas_diarias)                  AS ganancia,
               (SELECT count(*) FROM v_stock_bajo)                            AS productos_stock_bajo,
               (SELECT max(refrescada_en) FROM refrescos_reportes)            AS datos_al""",
}


def conectar() -> psycopg.Connection:
    conn = psycopg.connect(
        host=os.environ.get("PGHOST", "localhost"),
        port=os.environ.get("PGPORT", "5433"),            # puerto publicado en docker-compose.yml
        dbname=os.environ.get("PGDATABASE", "kiosco"),
        user=os.environ.get("PGUSER", "kiosco"),
        # Por defecto, la contraseña de desarrollo de docker-compose.yml.
        password=os.environ.get("PGPASSWORD", os.environ.get("POSTGRES_PASSWORD", "kiosco_dev")),
        options="-c default_transaction_read_only=on -c search_path=kiosco",
    )
    # NUMERIC -> float: para pandas y matplotlib alcanza (el dinero exacto
    # se calcula en la base; acá solo se muestra).
    conn.adapters.register_loader("numeric", FloatLoader)
    return conn


def consultar(conn: psycopg.Connection, sql: str) -> pd.DataFrame:
    with conn.cursor() as cur:
        cur.execute(sql)
        return pd.DataFrame(cur.fetchall(), columns=[c.name for c in cur.description])


# =============================================================================
# Gráficos
# =============================================================================
def estilo_base() -> None:
    plt.rcParams.update({
        "font.family": ["Segoe UI", "DejaVu Sans"],
        "font.size": 10,
        "figure.facecolor": SUPERFICIE,
        "axes.facecolor": SUPERFICIE,
        "axes.edgecolor": EJE,
        "axes.labelcolor": TINTA_2,
        "axes.titlecolor": TINTA,
        "axes.titlesize": 13,
        "axes.titleweight": "bold",
        "axes.titlelocation": "left",
        "axes.spines.top": False,
        "axes.spines.right": False,
        "axes.grid": True,
        "grid.color": GRILLA,
        "grid.linewidth": 0.8,
        "xtick.color": TINTA_TENUE,
        "ytick.color": TINTA_TENUE,
        "legend.frameon": False,
        "savefig.dpi": 150,
        "savefig.bbox": "tight",
    })


def subtitulo(ax, texto: str) -> None:
    ax.text(0, 1.02, texto, transform=ax.transAxes, color=TINTA_2, fontsize=9.5, va="bottom")


def pesos(x: float, _=None) -> str:
    return f"${x / 1000:,.0f} mil".replace(",", ".")


def num(x: float, decimales: int = 1) -> str:
    """Formato argentino: coma decimal."""
    return f"{x:.{decimales}f}".replace(".", ",")


def grafico_mensual(df: pd.DataFrame, destino: Path) -> Path:
    """Venta diaria promedio: nominal vs real (en pesos del último mes)."""
    d = df.copy()
    d["mes"] = pd.to_datetime(d["mes"])
    n = len(d)
    # Llevar cada mes a pesos del último mes: × inflación ^ (meses que faltan).
    d["real"] = d["venta_diaria_promedio"] * INFLACION_MENSUAL ** (n - 1 - pd.Series(range(n)))
    ultimo = d["mes"].iloc[-1].strftime("%m/%Y")

    fig, ax = plt.subplots(figsize=(9, 4.6))
    ax.plot(d["mes"], d["venta_diaria_promedio"], color=SERIE_1, lw=2, label="Nominal (pesos de cada mes)")
    ax.plot(d["mes"], d["real"], color=SERIE_2, lw=2, label=f"Real (pesos de {ultimo})")
    # Etiquetas directas donde las líneas están más separadas: al final
    # coinciden por construcción (el peso del último mes ES el peso de hoy).
    i = n // 2                                   # centro: lejos del título y de la leyenda
    ax.annotate("Real", (d["mes"].iloc[i], d["real"].iloc[i]), xytext=(0, 10),
                textcoords="offset points", color=TINTA_2, ha="center", fontsize=9)
    ax.annotate("Nominal", (d["mes"].iloc[i], d["venta_diaria_promedio"].iloc[i]), xytext=(0, -18),
                textcoords="offset points", color=TINTA_2, ha="center", fontsize=9)
    ax.yaxis.set_major_formatter(FuncFormatter(pesos))
    ax.set_ylim(0, d[["real", "venta_diaria_promedio"]].max().max() * 1.12)
    ax.grid(axis="x", visible=False)
    ax.xaxis.set_major_formatter(matplotlib.dates.DateFormatter("%m/%y"))
    ax.legend(loc="lower right")
    crec_nom = 100 * (d["venta_diaria_promedio"].iloc[-1] / d["venta_diaria_promedio"].iloc[0] - 1)
    crec_real = 100 * (d["real"].iloc[-1] / d["real"].iloc[0] - 1)
    ax.set_title("Venta diaria promedio por mes", pad=22)
    subtitulo(ax, f"En pesos crece {crec_nom:.0f} %; descontando la inflación ({num((INFLACION_MENSUAL - 1) * 100)} % mensual), "
                  f"{crec_real:.0f} %. Las dos coinciden en el último mes.")
    ruta = destino / "01_venta_mensual_nominal_vs_real.png"
    fig.savefig(ruta)
    plt.close(fig)
    return ruta


def grafico_pareto(df: pd.DataFrame, destino: Path) -> Path:
    """Curva ABC: % acumulado de facturación vs % de productos."""
    n = len(df)
    x = 100 * df["puesto"] / n
    y = df["pct_acumulado"]
    a = df[df["clase"] == "A"]
    pct_prod_a = 100 * len(a) / n

    fig, ax = plt.subplots(figsize=(9, 4.6))
    ax.plot(x, y, color=SERIE_1, lw=2)
    for nivel in (80, 95):
        ax.axhline(nivel, color=EJE, lw=1, ls="--", zorder=0)
    ax.axvline(pct_prod_a, color=EJE, lw=1, ls="--", zorder=0)
    ax.annotate(f"Clase A: {len(a)} productos ({num(pct_prod_a)} %)\nsuman el 80 % de la facturación",
                (pct_prod_a, 80), xytext=(14, -42), textcoords="offset points", color=TINTA_2, fontsize=9,
                arrowprops=dict(arrowstyle="-", color=TINTA_TENUE, lw=0.8))
    c = df[df["clase"] == "C"]
    pct_c = 100 * c["facturacion"].sum() / df["facturacion"].sum()
    ax.annotate(f"Clase C: {len(c)} productos ({100 * len(c) / n:.0f} %)\naportan el {num(pct_c)} %",
                (100, 100), xytext=(-150, -60), textcoords="offset points", color=TINTA_2, fontsize=9)
    ax.set_xlim(0, 100)
    ax.set_ylim(0, 102)
    ax.xaxis.set_major_formatter(FuncFormatter(lambda v, _: f"{v:.0f} %"))
    ax.yaxis.set_major_formatter(FuncFormatter(lambda v, _: f"{v:.0f} %"))
    ax.set_xlabel("Productos (ordenados de mayor a menor facturación)")
    ax.set_title("Análisis ABC (Pareto): facturación acumulada", pad=22)
    subtitulo(ax, "Últimos 12 meses, productos activos. Líneas: 80 % (A) y 95 % (B).")
    ruta = destino / "02_pareto_abc.png"
    fig.savefig(ruta)
    plt.close(fig)
    return ruta


def grafico_margenes(df: pd.DataFrame, destino: Path) -> Path:
    """Margen % por categoría, ordenado."""
    d = df.sort_values("margen_pct")
    fig, ax = plt.subplots(figsize=(9, 5.2))
    barras = ax.barh(d["categoria"], d["margen_pct"], color=SERIE_1, height=0.72,
                     edgecolor=SUPERFICIE, linewidth=2)
    for b, m, part in zip(barras, d["margen_pct"], d["participacion_pct"]):
        ax.text(b.get_width() + 0.6, b.get_y() + b.get_height() / 2,
                f"{m:.1f} %   ·   {part:.1f} % de la facturación".replace(".", ","),
                va="center", color=TINTA_2, fontsize=8.5)
    ax.set_xlim(0, d["margen_pct"].max() * 1.75)
    ax.xaxis.set_visible(False)
    ax.grid(False)
    ax.spines["bottom"].set_visible(False)
    ax.tick_params(axis="y", colors=TINTA_2, length=0)
    ax.set_title("Margen de ganancia por categoría", pad=22)
    subtitulo(ax, "Cigarrillos: mucha facturación, el margen más bajo del comercio.")
    ruta = destino / "03_margen_por_categoria.png"
    fig.savefig(ruta)
    plt.close(fig)
    return ruta


def grafico_mapa_calor(df: pd.DataFrame, destino: Path) -> Path:
    """Tickets promedio por hora × día de la semana (rampa secuencial de un solo tono)."""
    tabla = df.pivot(index="hora", columns="dow", values="tickets_promedio").sort_index()
    cmap = LinearSegmentedColormap.from_list("azul", RAMPA_AZUL)

    fig, ax = plt.subplots(figsize=(7.5, 6))
    malla = ax.pcolormesh(tabla.columns, tabla.index, tabla.values, cmap=cmap,
                          edgecolors=SUPERFICIE, linewidth=2, shading="nearest")
    ax.invert_yaxis()
    ax.set_xticks(range(1, 8), ["lun", "mar", "mié", "jue", "vie", "sáb", "dom"])
    ax.set_yticks(tabla.index, [f"{h:02d} h" for h in tabla.index])
    ax.tick_params(length=0, colors=TINTA_2)
    ax.grid(False)
    for s in ax.spines.values():
        s.set_visible(False)
    barra = fig.colorbar(malla, ax=ax, shrink=0.6, pad=0.02)
    barra.outline.set_visible(False)
    barra.ax.tick_params(colors=TINTA_TENUE, length=0)
    barra.set_label("tickets por hora (promedio)", color=TINTA_2)
    pico = df.loc[df["tickets_promedio"].idxmax()]
    dias = ["", "lunes", "martes", "miércoles", "jueves", "viernes", "sábado", "domingo"]
    ax.set_title("¿Cuándo se vende?", pad=22)
    subtitulo(ax, f"Pico: {dias[int(pico['dow'])]} a las {int(pico['hora'])} h "
                  f"({num(pico['tickets_promedio'])} tickets/hora).")
    ruta = destino / "04_mapa_de_calor.png"
    fig.savefig(ruta)
    plt.close(fig)
    return ruta


# =============================================================================
# Excel
# =============================================================================
FORMATOS = [   # (sufijo o nombre de columna, formato de Excel)
    (("facturacion", "costo", "ganancia", "total", "capital_inmovilizado", "total_inmovilizado",
      "ticket_promedio", "venta_diaria_promedio", "fact_nominal_por_dia", "fact_real_por_dia"), '"$"#,##0'),
    (("_pct", "pct", "pct_acumulado"), '0.0" %"'),
    (("tickets", "productos", "dias_con_ventas", "dias_trabajados", "puesto", "dias_sin_vender",
      "dias_de_cobertura"), "#,##0"),
]


def formato_de(columna: str) -> str | None:
    for claves, fmt in FORMATOS:
        if columna in claves or any(columna.endswith(c) for c in claves if c.startswith("_")):
            return fmt
    return None


def dar_formato(ws, df: pd.DataFrame) -> None:
    encabezado = PatternFill("solid", fgColor=RAMPA_AZUL[0].lstrip("#"))
    for celda in ws[1]:
        celda.font = Font(bold=True, color=TINTA.lstrip("#"))
        celda.fill = encabezado
        celda.alignment = Alignment(vertical="center")
    for i, col in enumerate(df.columns, start=1):
        letra = get_column_letter(i)
        fmt = formato_de(col)
        if fmt:
            for celda in ws[letra][1:]:
                celda.number_format = fmt
        largo = max([len(str(col))] + [len(str(v)) for v in df[col].head(200)])
        ws.column_dimensions[letra].width = min(max(10, largo + 2), 45)
    ws.freeze_panes = "A2"
    ws.auto_filter.ref = ws.dimensions


def hoja_resumen(wb, kpis: pd.Series, abc: pd.DataFrame, sin_rot: pd.DataFrame, graficos: list[Path]) -> None:
    ws = wb.create_sheet("Resumen", 0)
    ws["A1"] = "Kiosco — Resumen de gestión"
    ws["A1"].font = Font(bold=True, size=16)
    ws["A2"] = f"Período {kpis['desde']:%d/%m/%Y} – {kpis['hasta']:%d/%m/%Y} · datos al {kpis['datos_al']:%d/%m/%Y %H:%M}"
    ws["A2"].font = Font(color=TINTA_2.lstrip("#"))
    filas = [
        ("Facturación", kpis["facturacion"], '"$"#,##0'),
        ("Ganancia", kpis["ganancia"], '"$"#,##0'),
        ("Margen", kpis["ganancia"] / kpis["facturacion"], "0.0%"),
        ("Tickets", kpis["tickets"], "#,##0"),
        ("Ticket promedio", kpis["facturacion"] / kpis["tickets"], '"$"#,##0'),
        ("Productos clase A (80 % de la facturación)", int((abc["clase"] == "A").sum()), "#,##0"),
        ("Productos con stock bajo", kpis["productos_stock_bajo"], "#,##0"),
        ("Productos sin ventas en 90 días", len(sin_rot), "#,##0"),
        ("Capital inmovilizado en esos productos",
         float(sin_rot["capital_inmovilizado"].sum()) if len(sin_rot) else 0, '"$"#,##0'),
    ]
    for i, (nombre, valor, fmt) in enumerate(filas, start=4):
        ws.cell(row=i, column=1, value=nombre).font = Font(color=TINTA_2.lstrip("#"))
        c = ws.cell(row=i, column=2, value=float(valor))
        c.number_format = fmt
        c.font = Font(bold=True, size=12)
    ws.column_dimensions["A"].width = 44
    ws.column_dimensions["B"].width = 18
    fila = 4 + len(filas) + 2
    for ruta in graficos:
        img = XLImage(str(ruta))
        img.width, img.height = img.width * 0.55, img.height * 0.55
        ws.add_image(img, f"A{fila}")
        fila += int(img.height / 20) + 2


def main() -> None:
    p = argparse.ArgumentParser(description="Reportes del kiosco a Excel y gráficos.")
    p.add_argument("--salida", default=str(RAIZ / "salida"), help="carpeta de salida (default: salida/)")
    args = p.parse_args()
    salida = Path(args.salida)
    (salida / "graficos").mkdir(parents=True, exist_ok=True)

    with conectar() as conn:
        datos = {nombre: consultar(conn, sql) for nombre, sql in CONSULTAS.items()}

    estilo_base()
    graficos = [
        grafico_mensual(datos["mensual"], salida / "graficos"),
        grafico_pareto(datos["abc"], salida / "graficos"),
        grafico_margenes(datos["categorias"], salida / "graficos"),
        grafico_mapa_calor(datos["mapa_calor"], salida / "graficos"),
    ]

    mapa = (datos["mapa_calor"].pivot(index="hora", columns="dow", values="tickets_promedio")
            .rename(columns=dict(enumerate(["", "lun", "mar", "mié", "jue", "vie", "sáb", "dom"])))
            .reset_index())
    hojas = {
        "Mensual": datos["mensual"],
        "ABC": datos["abc"],
        "Categorías": datos["categorias"],
        "Vendedores": datos["vendedores"],
        "Stock bajo": datos["stock_bajo"],
        "Sin rotación": datos["sin_rotacion"],
        "Hora x día": mapa,
    }
    archivo = salida / f"reportes_kiosco_{date.today():%Y%m%d}.xlsx"
    with pd.ExcelWriter(archivo, engine="openpyxl") as xl:
        for nombre, df in hojas.items():
            df.to_excel(xl, sheet_name=nombre, index=False)
            dar_formato(xl.sheets[nombre], df)
        ws = xl.sheets["Hora x día"]                     # mapa de calor nativo de Excel
        ws.conditional_formatting.add(
            f"B2:H{len(mapa) + 1}",
            ColorScaleRule(start_type="min", start_color=RAMPA_AZUL[0].lstrip("#"),
                           end_type="max", end_color=RAMPA_AZUL[3].lstrip("#")))
        kpis = datos["kpis"].iloc[0]
        hoja_resumen(xl.book, kpis, datos["abc"], datos["sin_rotacion"], graficos)

    print(f"Excel:    {archivo}")
    for g in graficos:
        print(f"Gráfico:  {g}")
    print(f"Hojas:    {', '.join(['Resumen'] + list(hojas))}")


if __name__ == "__main__":
    main()
