#!/bin/bash
# Doble clic aquí para arrancar el copiador. Se abre el panel en el navegador.
# Para pararlo: cierra esta ventana o pulsa Ctrl-C.
cd "$(dirname "$0")" || exit 1
exec python3 copiador.py
