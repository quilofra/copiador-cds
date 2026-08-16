#!/usr/bin/env python3
"""
Copiador de CDs con panel web.

Vigila el lector óptico. Cada disco que se monta lo copia a
~/Desktop/CDs/<nombre del CD> (con sufijo 2, 3... si ya existe),
verifica, lo expulsa y espera al siguiente.

El panel se abre solo en http://127.0.0.1:8787
"""

import http.server
import json
import os
import re
import shutil
import socketserver
import subprocess
import threading
import time
import webbrowser
from collections import deque
from pathlib import Path

# ---------------------------------------------------------------- ajustes

DESTINO_BASE = Path(os.environ.get("CDS_DESTINO", Path.home() / "Desktop" / "CDs"))
CARPETA = Path.home() / "Documents" / "copiar-cds"
REGISTRO = CARPETA / "registro.log"
PUERTO = 8787

ESPERA_MONTAJE = 35        # segundos antes de dar un disco por "atascado"
REINTENTOS_MONTAJE = 3
REINTENTOS_LECTURA = 3     # reintentos por fichero ilegible
TROZO = 1024 * 1024        # 1 MB por lectura

IGNORAR = {
    ".Spotlight-V100", ".fseventsd", ".Trashes", ".TemporaryItems",
    ".DS_Store", ".DocumentRevisions-V100", ".apDisk",
}

# ---------------------------------------------------------------- estado

CANDADO = threading.Lock()

ESTADO = {
    "fase": "arrancando",      # arrancando|esperando|analizando|copiando|verificando|expulsando|rescatando|atascado
    "mensaje": "Arrancando…",
    "auto_eject": True,
    "disco": None,             # dict con el disco en curso
    "sesion": {
        "inicio": time.time(),
        "cds": 0,
        "bytes": 0,
        "ficheros": 0,
        "errores": 0,
    },
    "historial": [],           # discos ya terminados, el último primero
    "libre": 0,
    "destino_base": str(DESTINO_BASE),
}

MUESTRAS = deque(maxlen=60)    # (momento, bytes acumulados) para velocidad/ETA


def registrar(texto):
    linea = time.strftime("%Y-%m-%d %H:%M:%S") + "  " + texto
    try:
        with open(REGISTRO, "a", encoding="utf-8") as f:
            f.write(linea + "\n")
    except OSError:
        pass
    print(linea, flush=True)


def fase(nombre, mensaje):
    with CANDADO:
        ESTADO["fase"] = nombre
        ESTADO["mensaje"] = mensaje


def sonar(nombre):
    ruta = f"/System/Library/Sounds/{nombre}.aiff"
    subprocess.Popen(["afplay", ruta],
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def sh(orden, tiempo=30):
    try:
        return subprocess.run(orden, capture_output=True, text=True,
                              timeout=tiempo).stdout
    except (subprocess.SubprocessError, OSError):
        return ""


# ---------------------------------------------------------------- lector

def hay_disco_dentro():
    """¿Hay un disco físico en el lector, montado o no?"""
    salida = sh(["drutil", "status"])
    return bool(salida) and "No Media" not in salida


def volumen_optico():
    """Ruta del volumen óptico montado, o None. Ignora pendrives y discos externos."""
    for linea in sh(["mount"]).splitlines():
        if " on /Volumes/" not in linea:
            continue
        punto = linea.split(" on ", 1)[1].rsplit(" (", 1)[0]
        opciones = linea.rsplit("(", 1)[-1].rstrip(")")
        tipos = [t.strip() for t in opciones.split(",")]
        if tipos and tipos[0] in ("cd9660", "udf"):
            return Path(punto)
        if "read-only" in tipos and Path(punto).is_dir():
            return Path(punto)
    return None


def expulsar(volumen=None):
    if volumen is not None:
        sh(["diskutil", "eject", str(volumen)], tiempo=60)
    else:
        sh(["drutil", "tray", "eject"], tiempo=60)


def rescatar():
    """Disco dentro que no monta: forzar montaje, si no sacar y volver a meter."""
    for intento in range(1, REINTENTOS_MONTAJE + 1):
        fase("rescatando", f"El disco no monta — intento {intento} de {REINTENTOS_MONTAJE}")

        disco = None
        actual = None
        for linea in sh(["diskutil", "list"]).splitlines():
            m = re.match(r"^(/dev/disk\d+) \(external, physical\)", linea)
            if m:
                actual = m.group(1)
            elif actual and ("CD_partition_scheme" in linea or "CD_ROM" in linea):
                disco = actual
                break

        if disco:
            sh(["diskutil", "mountDisk", disco], tiempo=60)
            time.sleep(4)
            if volumen_optico():
                return True

        expulsar()
        time.sleep(4)
        sh(["drutil", "tray", "close"], tiempo=60)
        for _ in range(ESPERA_MONTAJE):
            time.sleep(1)
            if volumen_optico():
                return True
    return False


# ---------------------------------------------------------------- copia

def carpeta_libre(nombre):
    candidato = DESTINO_BASE / nombre
    n = 2
    while candidato.exists():
        candidato = DESTINO_BASE / f"{nombre} {n}"
        n += 1
    return candidato


def limpiar_nombre(nombre):
    nombre = nombre.replace("/", "-").replace("\n", " ").strip()
    return nombre or "CD sin nombre"


def listar(origen):
    """Recorre el disco. Devuelve (lista de (ruta, tamaño), bytes totales)."""
    ficheros, total = [], 0
    for raiz, dirs, nombres in os.walk(origen):
        dirs[:] = [d for d in dirs if d not in IGNORAR]
        for nombre in nombres:
            if nombre in IGNORAR:
                continue
            ruta = Path(raiz) / nombre
            try:
                tam = ruta.lstat().st_size
            except OSError:
                tam = 0
            ficheros.append((ruta, tam))
            total += tam
    return ficheros, total


def copiar_fichero(origen, destino):
    """Copia con reintentos. Devuelve bytes copiados; lanza si no hay manera."""
    ultimo_fallo = None
    for intento in range(REINTENTOS_LECTURA):
        try:
            copiados = 0
            with open(origen, "rb") as f_in, open(destino, "wb") as f_out:
                while True:
                    trozo = f_in.read(TROZO)
                    if not trozo:
                        break
                    f_out.write(trozo)
                    copiados += len(trozo)
                    with CANDADO:
                        d = ESTADO["disco"]
                        if d:
                            d["bytes_hechos"] += len(trozo)
            try:
                shutil.copystat(origen, destino)
            except OSError:
                pass
            return copiados
        except OSError as e:
            ultimo_fallo = e
            # deshacer el avance parcial de este intento
            with CANDADO:
                d = ESTADO["disco"]
                if d:
                    d["bytes_hechos"] -= copiados
            time.sleep(1.5)
    raise ultimo_fallo


def copiar_disco(volumen):
    nombre = limpiar_nombre(volumen.name)
    fase("analizando", f"Leyendo el índice de «{nombre}»…")

    ficheros, total = listar(volumen)
    destino = carpeta_libre(nombre)

    solo_audio = bool(ficheros) and all(r.suffix.lower() == ".aiff" for r, _ in ficheros)

    with CANDADO:
        ESTADO["disco"] = {
            "nombre": nombre,
            "destino": str(destino),
            "bytes_total": total,
            "bytes_hechos": 0,
            "ficheros_total": len(ficheros),
            "ficheros_hechos": 0,
            "fichero_actual": "",
            "inicio": time.time(),
            "fallidos": [],
            "audio": solo_audio,
        }
    MUESTRAS.clear()

    registrar(f"INICIO {nombre} -> {destino} ({total/1e9:.2f} GB, {len(ficheros)} ficheros)")
    if solo_audio:
        registrar(f"AVISO {nombre}: parece un CD de audio")

    fase("copiando", f"Copiando «{nombre}»")
    destino.mkdir(parents=True, exist_ok=True)

    fallidos = []
    for ruta, _tam in ficheros:
        relativa = ruta.relative_to(volumen)
        salida = destino / relativa
        with CANDADO:
            ESTADO["disco"]["fichero_actual"] = str(relativa)
        try:
            salida.parent.mkdir(parents=True, exist_ok=True)
            copiar_fichero(ruta, salida)
        except OSError as e:
            fallidos.append({"fichero": str(relativa), "motivo": str(e)})
            registrar(f"ERROR {nombre}: {relativa} — {e}")
            try:
                salida.unlink()
            except OSError:
                pass
        with CANDADO:
            ESTADO["disco"]["ficheros_hechos"] += 1
            ESTADO["disco"]["fallidos"] = fallidos

    # ---- verificación
    fase("verificando", f"Comprobando «{nombre}»…")
    copiados = sum(1 for _ in destino.rglob("*") if _.is_file())
    esperados = len(ficheros) - len(fallidos)
    segundos = time.time() - ESTADO["disco"]["inicio"]
    bien = not fallidos and copiados == esperados

    if bien:
        registrar(f"OK {nombre}: {copiados} ficheros en {segundos:.0f}s")
        sonar("Glass")
    else:
        registrar(f"AVISO {nombre}: esperados {esperados}, copiados {copiados}, "
                  f"{len(fallidos)} ilegibles, {segundos:.0f}s")
        sonar("Basso")

    with CANDADO:
        d = ESTADO["disco"]
        ESTADO["historial"].insert(0, {
            "nombre": nombre,
            "destino": str(destino),
            "ficheros": copiados,
            "esperados": len(ficheros),
            "bytes": d["bytes_hechos"],
            "segundos": round(segundos),
            "fallidos": fallidos,
            "bien": bien,
            "hora": time.strftime("%H:%M"),
        })
        ESTADO["sesion"]["cds"] += 1
        ESTADO["sesion"]["bytes"] += d["bytes_hechos"]
        ESTADO["sesion"]["ficheros"] += copiados
        ESTADO["sesion"]["errores"] += len(fallidos)
        ESTADO["disco"] = None

    return bien


# ---------------------------------------------------------------- bucle

PARAR = threading.Event()


def vigilante():
    fase("esperando", "Esperando disco…")
    while not PARAR.is_set():
        try:
            with CANDADO:
                ESTADO["libre"] = shutil.disk_usage(Path.home()).free

            volumen = volumen_optico()

            if volumen:
                time.sleep(1.5)                     # que acabe de montar
                copiar_disco(volumen)
                if ESTADO["auto_eject"]:
                    fase("expulsando", "Expulsando… ya puedes meter el siguiente")
                    expulsar(volumen)
                else:
                    fase("esperando", "Copiado. Saca el disco y mete el siguiente")
                esperado = 0
                while volumen_optico() and esperado < 90 and not PARAR.is_set():
                    time.sleep(2)
                    esperado += 2
                fase("esperando", "Esperando disco…")
                continue

            if hay_disco_dentro():
                fase("analizando", "Disco detectado, esperando a que monte…")
                esperado = 0
                while (esperado < ESPERA_MONTAJE and not volumen_optico()
                       and hay_disco_dentro() and not PARAR.is_set()):
                    time.sleep(2)
                    esperado += 2
                if not volumen_optico() and hay_disco_dentro():
                    if not rescatar():
                        fase("atascado", "Este disco no hay manera. Sácalo, límpialo "
                                         "y déjalo para el final.")
                        registrar("FALLO montaje tras varios intentos")
                        sonar("Basso")
                        expulsar()
                        time.sleep(12)
                continue

            fase("esperando", "Esperando disco…")
            time.sleep(2)

        except Exception as e:                      # nunca morir por un disco raro
            registrar(f"EXCEPCIÓN en el vigilante: {e!r}")
            fase("esperando", "Me he tropezado con algo, sigo esperando…")
            time.sleep(3)


# ---------------------------------------------------------------- panel

PAGINA = r"""<!doctype html>
<html lang="es"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Copiador de CDs</title>
<style>
  :root{
    --fondo:#0d0b09; --panel:#17130f; --borde:#2b231b;
    --texto:#f2ece4; --tenue:#9a8d7c; --ambar:#f0a53a; --verde:#57c98a; --rojo:#e2604a;
  }
  *{box-sizing:border-box}
  body{margin:0;background:var(--fondo);color:var(--texto);
       font:15px/1.5 -apple-system,BlinkMacSystemFont,"SF Pro Text",sans-serif;
       padding:28px 20px 60px}
  .caja{max-width:860px;margin:0 auto}
  h1{font-size:15px;font-weight:600;letter-spacing:.14em;text-transform:uppercase;
     color:var(--tenue);margin:0 0 22px}
  .tarjeta{background:var(--panel);border:1px solid var(--borde);border-radius:16px;
           padding:22px 24px;margin-bottom:16px}
  .fase{display:flex;align-items:center;gap:12px;font-size:22px;font-weight:600;margin-bottom:6px}
  .punto{width:11px;height:11px;border-radius:50%;background:var(--tenue);flex:none}
  .punto.vivo{background:var(--ambar);animation:late 1.4s ease-in-out infinite}
  .punto.bien{background:var(--verde)} .punto.mal{background:var(--rojo)}
  @keyframes late{0%,100%{opacity:1}50%{opacity:.25}}
  .sub{color:var(--tenue);font-size:14px}
  .barra{height:12px;background:#241d16;border-radius:99px;overflow:hidden;margin:18px 0 10px}
  .relleno{height:100%;background:linear-gradient(90deg,#c2761d,var(--ambar));
           border-radius:99px;width:0;transition:width .4s ease}
  .fila{display:flex;justify-content:space-between;gap:14px;font-variant-numeric:tabular-nums}
  .fichero{color:var(--tenue);font-size:13px;margin-top:10px;white-space:nowrap;
           overflow:hidden;text-overflow:ellipsis;direction:rtl;text-align:left}
  .rejilla{display:grid;grid-template-columns:repeat(4,1fr);gap:14px}
  .dato{background:var(--panel);border:1px solid var(--borde);border-radius:14px;padding:16px 18px}
  .dato b{display:block;font-size:26px;font-weight:600;font-variant-numeric:tabular-nums}
  .dato span{color:var(--tenue);font-size:12px;letter-spacing:.06em;text-transform:uppercase}
  table{width:100%;border-collapse:collapse;font-size:14px}
  td{padding:9px 0;border-top:1px solid var(--borde);vertical-align:top}
  td.n{text-align:right;color:var(--tenue);font-variant-numeric:tabular-nums;white-space:nowrap}
  .ok{color:var(--verde)} .mal{color:var(--rojo)}
  button{background:#241d16;color:var(--texto);border:1px solid var(--borde);
         border-radius:10px;padding:9px 16px;font-size:14px;cursor:pointer;margin-right:8px}
  button:hover{border-color:var(--ambar);color:var(--ambar)}
  .vacio{color:var(--tenue);font-size:14px}
  @media(max-width:640px){.rejilla{grid-template-columns:repeat(2,1fr)}}
</style></head><body><div class="caja">
<h1>Copiador de CDs</h1>

<div class="tarjeta">
  <div class="fase"><span class="punto" id="punto"></span><span id="titulo">…</span></div>
  <div class="sub" id="mensaje"></div>
  <div id="progreso" style="display:none">
    <div class="barra"><div class="relleno" id="relleno"></div></div>
    <div class="fila"><span id="izq"></span><span id="der"></span></div>
    <div class="fichero" id="fichero"></div>
  </div>
  <div style="margin-top:18px">
    <button onclick="accion('expulsar')">⏏ Expulsar</button>
    <button onclick="accion('auto')" id="btnauto">Auto-expulsar: sí</button>
    <button onclick="accion('carpeta')">📁 Abrir carpeta</button>
  </div>
</div>

<div class="rejilla">
  <div class="dato"><b id="ncds">0</b><span>CDs copiados</span></div>
  <div class="dato"><b id="ngb">0</b><span>GB copiados</span></div>
  <div class="dato"><b id="ntiempo">0m</b><span>Tiempo</span></div>
  <div class="dato"><b id="nlibre">—</b><span>GB libres</span></div>
</div>

<div class="tarjeta" style="margin-top:16px">
  <div class="sub" style="margin-bottom:6px">Discos de esta sesión</div>
  <table id="tabla"></table>
  <div class="vacio" id="sinhistorial">Todavía ninguno.</div>
</div>
</div>

<script>
const gb = b => (b/1073741824).toFixed(2);
const mb = b => (b/1048576).toFixed(0);
function reloj(s){ s=Math.max(0,Math.round(s));
  const m=Math.floor(s/60), h=Math.floor(m/60);
  return h ? h+"h "+(m%60)+"m" : (m ? m+"m "+(s%60)+"s" : s+"s"); }

const titulos = {arrancando:"Arrancando", esperando:"Esperando disco",
  analizando:"Leyendo disco", copiando:"Copiando", verificando:"Comprobando",
  expulsando:"Listo — mete el siguiente", rescatando:"Peleando con el lector",
  atascado:"Disco atascado"};

async function accion(t){ await fetch("/accion?tipo="+t); pintar(); }

async function pintar(){
  let e; try{ e = await (await fetch("/estado")).json(); }
  catch(_){ document.getElementById("titulo").textContent="Sin conexión con el copiador";
            document.getElementById("punto").className="punto mal"; return; }

  document.getElementById("titulo").textContent = titulos[e.fase] || e.fase;
  document.getElementById("mensaje").textContent = e.mensaje;
  const p = document.getElementById("punto");
  p.className = "punto " + (e.fase==="atascado" ? "mal"
    : e.fase==="expulsando" ? "bien"
    : e.fase==="esperando" ? "" : "vivo");

  const d = e.disco, caja = document.getElementById("progreso");
  if (d) {
    caja.style.display="block";
    const pct = d.bytes_total ? 100*d.bytes_hechos/d.bytes_total : 0;
    document.getElementById("relleno").style.width = pct.toFixed(1)+"%";
    document.getElementById("izq").textContent =
      d.nombre + " · " + gb(d.bytes_hechos) + " / " + gb(d.bytes_total) + " GB · "
      + d.ficheros_hechos + "/" + d.ficheros_total + " ficheros";
    document.getElementById("der").textContent =
      pct.toFixed(0)+"% · " + (d.velocidad ? mb(d.velocidad)+" MB/s · " : "")
      + (d.eta === null ? "calculando…" : "faltan " + reloj(d.eta));
    document.getElementById("fichero").textContent = d.fichero_actual || "";
  } else caja.style.display="none";

  document.getElementById("ncds").textContent = e.sesion.cds;
  document.getElementById("ngb").textContent = gb(e.sesion.bytes);
  document.getElementById("ntiempo").textContent = reloj(e.sesion.transcurrido);
  document.getElementById("nlibre").textContent = gb(e.libre);
  document.getElementById("btnauto").textContent =
    "Auto-expulsar: " + (e.auto_eject ? "sí" : "no");

  const t = document.getElementById("tabla");
  t.innerHTML = e.historial.map(h => `<tr>
      <td>${h.bien ? '<span class="ok">✓</span>' : '<span class="mal">⚠</span>'}
          ${h.nombre}${h.fallidos.length ? ' <span class="mal">('+h.fallidos.length+' ilegibles)</span>' : ''}
          <div class="sub" style="font-size:12px">${h.destino.split("/").pop()}</div></td>
      <td class="n">${h.ficheros} fich.<br>${gb(h.bytes)} GB</td>
      <td class="n">${reloj(h.segundos)}<br>${h.hora}</td>
    </tr>`).join("");
  document.getElementById("sinhistorial").style.display = e.historial.length ? "none" : "block";
}
pintar(); setInterval(pintar, 700);
</script></body></html>
"""


class Panel(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def _responder(self, cuerpo, tipo):
        datos = cuerpo.encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", tipo)
        self.send_header("Content-Length", str(len(datos)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(datos)

    def do_GET(self):
        ruta = self.path.split("?")[0]

        if ruta == "/":
            return self._responder(PAGINA, "text/html; charset=utf-8")

        if ruta == "/estado":
            with CANDADO:
                copia = json.loads(json.dumps(ESTADO))
            copia["sesion"]["transcurrido"] = time.time() - ESTADO["sesion"]["inicio"]
            d = copia.get("disco")
            if d:
                ahora = time.time()
                MUESTRAS.append((ahora, d["bytes_hechos"]))
                vel, eta = None, None
                if len(MUESTRAS) >= 4:
                    t0, b0 = MUESTRAS[0]
                    dt, db = ahora - t0, d["bytes_hechos"] - b0
                    if dt > 1 and db > 0:
                        vel = db / dt
                        eta = max(0, (d["bytes_total"] - d["bytes_hechos"]) / vel)
                d["velocidad"], d["eta"] = vel, eta
            return self._responder(json.dumps(copia), "application/json")

        if ruta == "/accion":
            tipo = self.path.split("tipo=")[-1] if "tipo=" in self.path else ""
            if tipo == "expulsar":
                threading.Thread(target=expulsar, args=(volumen_optico(),),
                                 daemon=True).start()
            elif tipo == "auto":
                with CANDADO:
                    ESTADO["auto_eject"] = not ESTADO["auto_eject"]
            elif tipo == "carpeta":
                subprocess.Popen(["open", str(DESTINO_BASE)])
            return self._responder("{}", "application/json")

        self.send_error(404)


class Servidor(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


def main():
    DESTINO_BASE.mkdir(parents=True, exist_ok=True)
    CARPETA.mkdir(parents=True, exist_ok=True)
    registrar("=== copiador arrancado ===")

    threading.Thread(target=vigilante, daemon=True).start()

    with Servidor(("127.0.0.1", PUERTO), Panel) as servidor:
        url = f"http://127.0.0.1:{PUERTO}"
        print(f"\n  Panel abierto en {url}   (Ctrl-C para parar)\n", flush=True)
        threading.Timer(1.0, lambda: webbrowser.open(url)).start()
        try:
            servidor.serve_forever()
        except KeyboardInterrupt:
            PARAR.set()
            print("\n  Parado.\n")


if __name__ == "__main__":
    main()
