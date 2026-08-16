# Copiador de CDs

App nativa de macOS que vigila el lector óptico y **copia cada disco a una carpeta con el nombre del CD**, sin que tengas que tocar nada entre disco y disco: metes uno, suena un «ding» cuando termina, sale expulsado solo y metes el siguiente.

Nació para digitalizar una caja de CDs y DVDs familiares de los 2000, con un lector USB viejo que fallaba la mitad de las veces. Casi todo lo que hace está pensado para eso: discos rayados, lectores que se cuelgan y copias que se quedan a medias.

## Qué hace

- **Detecta el disco solo.** Solo toca volúmenes ópticos (`cd9660` / `udf`) o de solo lectura: no se mete con pendrives ni discos externos.
- **Una carpeta por CD**, con el nombre del volumen. Si ya existe una carpeta con ese nombre pero otro contenido, crea `Nombre 2`, `Nombre 3`…
- **No duplica.** Si metes un disco que ya está copiado entero, te lo dice y no lo vuelve a copiar.
- **Reanuda.** Si la copia se cortó (el clásico lector que se cae del USB), al volver a meter el disco sigue donde iba en la misma carpeta, saltándose lo que ya estaba bien.
- **Sobrevive a los arañazos.** Cada trozo de 1 MB se reintenta 3 veces; si el disco no se deja, rellena ese hueco y **sigue con el resto del fichero** en vez de tirarlo (estilo `ddrescue`). Además hace hasta 3 pasadas completas sobre los ficheros con problemas. Una foto rayada se guarda a medias, que es mejor que perderla.
- **Verifica** contando ficheros al final, y distingue entre *salvados a medias* e *ilegibles del todo*.
- **Pelea con el lector.** Si hay disco dentro pero no monta, prueba `diskutil mountDisk` y el ciclo de expulsar/recoger bandeja antes de rendirse.
- **Avisa si el lector desaparece** del bus USB y para en seco, en vez de marcar cientos de ficheros como ilegibles.

## Requisitos

- macOS 26 o superior (usa el `glassEffect` de SwiftUI).
- Xcode 26 / Swift 6.2+ para compilar.

## Compilar e instalar

```bash
cd App
./construir.sh          # instala en ~/Applications
./construir.sh /ruta    # o donde quieras
```

Genera el icono con Pillow (`pip install pillow`), arma el bundle, lo firma en modo *ad-hoc* y lo copia. Al ser una firma ad-hoc, macOS pedirá permiso para acceder al Escritorio la primera vez (y otra vez tras cada recompilación, porque cambia la identidad de la firma).

## Uso

Abre la app y mete un disco. Arriba a la derecha eliges **dónde se guarda todo** (por defecto `~/Desktop/CDs`); queda recordado.

- La ventana se puede cerrar: la copia sigue y el icono se queda en el Dock. Para volver, clic en el Dock.
- Salir a mitad de copia pide confirmación.
- Solo se ejecuta una instancia a la vez.
- El registro está en `~/Library/Application Support/Copiador de CDs/registro.log`.

## Versiones anteriores

En la raíz están las dos primeras versiones, por si alguien las prefiere:

- `copiar-cds.sh` — bash + `rsync`, sin interfaz.
- `copiador.py` — Python sin dependencias, con panel web en `http://127.0.0.1:8787`.

Las dos aceptan `CDS_DESTINO` para elegir la carpeta destino. Les falta lo de reanudar, la detección de duplicados y el rescate de ficheros dañados.

## Diagnóstico

```bash
Copiador --probar <carpeta-destino> <nombre-del-cd> <carpeta-que-hace-de-disco>
```

Dice qué haría (carpeta nueva / reanudar / duplicado) sin gastar discos.

## Licencia

MIT.
