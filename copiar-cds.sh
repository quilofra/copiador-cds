#!/bin/bash
# copiar-cds.sh — vigila el lector de CD y copia cada disco a ~/Desktop/CDs/<nombre del CD>
#
# Uso:  ./copiar-cds.sh              (copia y expulsa solo)
#       ./copiar-cds.sh --no-eject   (no expulsa; lo sacas tú)
#
# Ctrl-C para parar.

set -u

DESTINO_BASE="${CDS_DESTINO:-$HOME/Desktop/CDs}"
LOG="$HOME/Documents/copiar-cds/registro.log"
EXPULSAR=1
[ "${1:-}" = "--no-eject" ] && EXPULSAR=0

# Segundos que esperamos a que un disco insertado llegue a montarse antes de
# darlo por "atascado" y probar el ciclo de expulsar/recoger bandeja.
ESPERA_MONTAJE=35
REINTENTOS_MONTAJE=3

mkdir -p "$DESTINO_BASE" "$(dirname "$LOG")"

# ---------- utilidades ----------

rojo()  { printf '\033[1;31m%s\033[0m\n' "$*"; }
verde() { printf '\033[1;32m%s\033[0m\n' "$*"; }
azul()  { printf '\033[1;36m%s\033[0m\n' "$*"; }
gris()  { printf '\033[0;90m%s\033[0m\n' "$*"; }

log() { printf '%s  %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >>"$LOG"; }

sonido_ok()    { afplay /System/Library/Sounds/Glass.aiff  >/dev/null 2>&1 & }
sonido_error() { afplay /System/Library/Sounds/Basso.aiff  >/dev/null 2>&1 & }

# ¿Hay un disco físico metido en el lector? (aunque no esté montado)
hay_disco() {
    drutil status 2>/dev/null | grep -qi 'Type: *[A-Z]' &&
    ! drutil status 2>/dev/null | grep -qi 'No Media'
}

# Lista los volúmenes montados que son ópticos (cd9660 / udf) o de solo lectura.
volumenes_opticos() {
    mount | while IFS= read -r linea; do
        case "$linea" in
            *" on /Volumes/"*)
                punto="${linea#* on }"
                punto="${punto% (*}"
                opciones="${linea##*(}"
                case "$opciones" in
                    cd9660*|udf*)          echo "$punto" ;;
                    *read-only*) [ -d "$punto" ] && echo "$punto" ;;
                esac
                ;;
        esac
    done
}

# Nombre de carpeta libre: "Vacaciones 2007", "Vacaciones 2007 2", "Vacaciones 2007 3"...
carpeta_libre() {
    local nombre="$1" candidato="$DESTINO_BASE/$1" n=2
    while [ -e "$candidato" ]; do
        candidato="$DESTINO_BASE/$nombre $n"
        n=$((n + 1))
    done
    printf '%s' "$candidato"
}

# ---------- lógica de un disco ----------

copiar_disco() {
    local vol="$1"
    local nombre destino inicio fin segundos tam_kb tam_h
    nombre="$(basename "$vol")"
    nombre="${nombre//\//-}"           # por si el CD trae "/" en el nombre
    nombre="${nombre//$'\n'/ }"

    # Un CD de audio no trae ficheros de verdad, solo pistas falsas .aiff
    if [ -n "$(find "$vol" -maxdepth 1 -name '*.aiff' -print -quit 2>/dev/null)" ] &&
       [ -z "$(find "$vol" -maxdepth 1 ! -name '*.aiff' ! -name '.*' ! -path "$vol" -print -quit 2>/dev/null)" ]; then
        rojo "  ¡Ojo! «$nombre» parece un CD de AUDIO. Lo copio igual, pero para música va mejor la app Música."
        log "AUDIO: $nombre"
    fi

    destino="$(carpeta_libre "$nombre")"
    tam_kb=$(du -sk "$vol" 2>/dev/null | awk '{print $1}')
    tam_h=$(du -sh "$vol" 2>/dev/null | awk '{print $1}')

    azul "→ Copiando «$nombre» (${tam_h:-?}) a: ${destino/#$HOME/~}"
    log "INICIO $nombre -> $destino (${tam_h:-?})"
    inicio=$(date +%s)

    mkdir -p "$destino"
    rsync -rltD --ignore-errors --info=progress2 \
          --exclude '.Spotlight-V100' --exclude '.fseventsd' \
          --exclude '.Trashes' --exclude '.TemporaryItems' \
          --exclude '.DS_Store' \
          "$vol/" "$destino/"
    local salida=$?

    fin=$(date +%s); segundos=$((fin - inicio))

    # Verificación: número de ficheros origen vs destino
    local n_orig n_dest
    n_orig=$(find "$vol" -type f ! -name '.DS_Store' 2>/dev/null | wc -l | tr -d ' ')
    n_dest=$(find "$destino" -type f ! -name '.DS_Store' 2>/dev/null | wc -l | tr -d ' ')

    if [ "$salida" -ne 0 ] || [ "$n_orig" != "$n_dest" ]; then
        rojo "  ⚠️  «$nombre»: origen $n_orig ficheros, copiados $n_dest (rsync=$salida) — REVISAR"
        log "AVISO $nombre: origen=$n_orig destino=$n_dest rsync=$salida ${segundos}s"
        sonido_error
    else
        verde "  ✅ «$nombre»: $n_dest ficheros en ${segundos}s → ${destino/#$HOME/~}"
        log "OK $nombre: $n_dest ficheros ${segundos}s"
        sonido_ok
    fi
}

expulsar() {
    local vol="$1"
    if [ "$EXPULSAR" = "1" ]; then
        diskutil eject "$vol" >/dev/null 2>&1 || drutil tray eject >/dev/null 2>&1
        gris "  ⏏  Disco fuera. Mete el siguiente."
    else
        gris "  Saca el disco cuando quieras y mete el siguiente."
    fi
}

# Disco metido que no monta: forzar montaje y, si no, sacar/meter bandeja.
rescatar_disco() {
    local intento=1 disco
    while [ "$intento" -le "$REINTENTOS_MONTAJE" ]; do
        # ¿aparece como disco pero sin montar?
        disco=$(diskutil list 2>/dev/null | awk '/^\/dev\/disk[0-9]+ \(external, physical\)/{d=$1} /CD_partition_scheme|CD_ROM|Apple_partition_scheme/{if(d) print d}' | head -1)
        if [ -n "$disco" ]; then
            gris "  (intento $intento) montando $disco a mano…"
            diskutil mountDisk "$disco" >/dev/null 2>&1
            sleep 4
            [ -n "$(volumenes_opticos)" ] && return 0
        fi
        gris "  (intento $intento) el disco no monta: lo saco y lo vuelvo a meter…"
        drutil tray eject >/dev/null 2>&1
        sleep 4
        drutil tray close >/dev/null 2>&1
        sleep "$ESPERA_MONTAJE"
        [ -n "$(volumenes_opticos)" ] && return 0
        intento=$((intento + 1))
    done
    return 1
}

# ---------- bucle principal ----------

trap 'echo; gris "Parado. Registro en ${LOG/#$HOME/~}"; exit 0' INT

clear
verde "Copiador de CDs — destino: ${DESTINO_BASE/#$HOME/~}"
gris  "Mete un CD. Cuando oigas el «ding» y salga expulsado, mete el siguiente. Ctrl-C para parar."
echo

ya_avisado=0
while true; do
    vol="$(volumenes_opticos | head -1)"

    if [ -n "$vol" ]; then
        sleep 2                       # que termine de montar del todo
        copiar_disco "$vol"
        expulsar "$vol"
        echo
        # esperar a que el volumen desaparezca de verdad antes de seguir
        while [ -n "$(volumenes_opticos)" ]; do sleep 2; done
        ya_avisado=0
        continue
    fi

    if hay_disco; then
        # hay disco dentro pero no montado: darle tiempo, luego rescatarlo
        esperado=0
        while [ "$esperado" -lt "$ESPERA_MONTAJE" ] && [ -z "$(volumenes_opticos)" ] && hay_disco; do
            sleep 3; esperado=$((esperado + 3))
        done
        if [ -z "$(volumenes_opticos)" ] && hay_disco; then
            rojo "Disco metido pero no monta. Intentando rescatarlo…"
            if ! rescatar_disco; then
                rojo "No hay manera con este disco. Sácalo, límpialo con un paño y vuelve a probar (o pásalo al final del montón)."
                log "FALLO montaje tras $REINTENTOS_MONTAJE intentos"
                sonido_error
                drutil tray eject >/dev/null 2>&1
                sleep 10
            fi
        fi
        continue
    fi

    if [ "$ya_avisado" = "0" ]; then
        gris "Esperando disco…"
        ya_avisado=1
    fi
    sleep 2
done
