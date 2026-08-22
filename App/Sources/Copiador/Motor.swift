import AppKit
import Foundation

// MARK: - Datos

/// Un fichero que dio problemas de lectura.
/// `salvado` = está en el destino con huecos de ceros donde el disco no se dejó leer.
struct FicheroDanado: Identifiable, Hashable {
    let id = UUID()
    let ruta: String
    let bytesMalos: Int64
    let salvado: Bool
    let motivo: String
}

struct DiscoEnCurso {
    var nombre: String
    var destino: URL
    var bytesTotal: Int64 = 0
    var bytesHechos: Int64 = 0
    var ficherosTotal: Int = 0
    var ficherosHechos: Int = 0
    var ficheroActual: String = ""
    var inicio = Date()
    var danados: [FicheroDanado] = []
    var esAudio = false
    var reanudado = false
    var pasada = 1

    var fraccion: Double {
        bytesTotal > 0 ? min(1, Double(bytesHechos) / Double(bytesTotal)) : 0
    }
    var salvados: Int { danados.filter(\.salvado).count }
    var perdidos: Int { danados.filter { !$0.salvado }.count }
}

/// Un CD que ya estaba en la carpeta destino antes de esta sesión.
struct DiscoPrevio: Identifiable {
    let id = UUID()
    let nombre: String
    let ficheros: Int
    let bytes: Int64
    let fecha: Date
}

enum Resultado {
    case bien           // todo copiado y verificado
    case conFallos      // copiado, pero con ficheros dañados o a medias
    case interrumpido   // el lector desapareció a mitad; se puede reanudar
    case duplicado      // ese disco ya estaba copiado, no se ha tocado nada
}

struct DiscoHecho: Identifiable {
    let id = UUID()
    let nombre: String
    let destino: String
    let ficheros: Int
    let esperados: Int
    let bytes: Int64
    let segundos: Int
    let danados: [FicheroDanado]
    let resultado: Resultado
    let hora: Date
}

enum Fase {
    case esperando, sinLector, analizando, copiando, verificando, expulsado, rescatando, atascado

    var titulo: String {
        switch self {
        case .esperando:   return "Esperando disco"
        case .sinLector:   return "Lector desconectado"
        case .analizando:  return "Leyendo disco"
        case .copiando:    return "Copiando"
        case .verificando: return "Comprobando"
        case .expulsado:   return "Listo — mete el siguiente"
        case .rescatando:  return "Peleando con el lector"
        case .atascado:    return "Disco atascado"
        }
    }

    var color: NSColor {
        switch self {
        case .esperando:              return .secondaryLabelColor
        case .expulsado:              return .systemGreen
        case .atascado, .sinLector:   return .systemRed
        case .rescatando:             return .systemOrange
        default:                      return .systemYellow
        }
    }

    var late: Bool {
        switch self {
        case .analizando, .copiando, .verificando, .rescatando: return true
        default: return false
        }
    }
}

/// Qué ve el lector ahora mismo.
enum EstadoLector {
    case desconectado   // la unidad no está ni en el bus USB
    case vacio          // unidad conectada, sin disco
    case conDisco       // hay un disco dentro (montado o no)
}

// MARK: - Ajustes

enum Ajustes {
    static let claveDestino = "carpetaDestino"

    /// Carpeta donde se guarda cada CD. Se puede cambiar desde la ventana y
    /// queda recordada; por defecto, `~/Desktop/CDs`.
    static var destinoBase: URL {
        if let guardada = UserDefaults.standard.string(forKey: claveDestino), !guardada.isEmpty {
            return URL(fileURLWithPath: guardada)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop/CDs")
    }
    /// El registro va en Application Support, no en Documentos: ahí no hace falta
    /// permiso de macOS y no salta el diálogo de acceso cada vez que se recompila.
    static let registro = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Copiador de CDs/registro.log")

    static let esperaMontaje = 35          // segundos antes de dar un disco por atascado
    static let reintentosMontaje = 3
    static let reintentosLectura = 3       // reintentos por trozo ilegible
    static let pasadas = 3                 // pasadas completas sobre los ficheros dañados
    static let trozo = 1 << 20             // 1 MB

    /// Fichero que se deja dentro de la carpeta de un CD cuando algo salió dañado,
    /// con la lista de esos ficheros. Sirve para que, si vuelves a meter ese disco,
    /// se reintenten SOLO esos en vez de decir "duplicado" y no tocar nada.
    static let marcadorDanados = ".copiador-danados.txt"

    static let ignorar: Set<String> = [
        ".Spotlight-V100", ".fseventsd", ".Trashes", ".TemporaryItems",
        ".DS_Store", ".DocumentRevisions-V100", ".apDisk",
    ]
}

// MARK: - Utilidades de sistema

@discardableResult
func sh(_ ruta: String, _ args: [String], tiempo: TimeInterval = 90) -> String {
    let tarea = Process()
    tarea.executableURL = URL(fileURLWithPath: ruta)
    tarea.arguments = args
    let tubo = Pipe()
    tarea.standardOutput = tubo
    tarea.standardError = FileHandle.nullDevice
    do { try tarea.run() } catch { return "" }

    // No dejamos que un lector colgado bloquee el hilo para siempre.
    let limite = Date().addingTimeInterval(tiempo)
    while tarea.isRunning && Date() < limite { usleep(50_000) }
    if tarea.isRunning { tarea.terminate() }

    let datos = (try? tubo.fileHandleForReading.readToEnd()) ?? Data()
    return String(data: datos, encoding: .utf8) ?? ""
}

func registrar(_ texto: String) {
    let formato = DateFormatter()
    formato.dateFormat = "yyyy-MM-dd HH:mm:ss"
    let linea = formato.string(from: Date()) + "  " + texto + "\n"
    let ruta = Ajustes.registro
    try? FileManager.default.createDirectory(at: ruta.deletingLastPathComponent(),
                                             withIntermediateDirectories: true)
    if let f = try? FileHandle(forWritingTo: ruta) {
        defer { try? f.close() }
        _ = try? f.seekToEnd()
        try? f.write(contentsOf: Data(linea.utf8))
    } else {
        try? linea.write(to: ruta, atomically: true, encoding: .utf8)
    }
}

func sonar(_ nombre: String) {
    DispatchQueue.main.async {
        NSSound(contentsOfFile: "/System/Library/Sounds/\(nombre).aiff", byReference: true)?.play()
    }
}

/// Volumen óptico montado (cd9660 / udf o cualquier solo-lectura en /Volumes).
func volumenOptico() -> URL? {
    for linea in sh("/sbin/mount", [], tiempo: 20).split(separator: "\n") {
        let texto = String(linea)
        guard texto.contains(" on /Volumes/"),
              let trasOn = texto.range(of: " on "),
              let abre = texto.range(of: " (", options: .backwards) else { continue }
        let punto = String(texto[trasOn.upperBound..<abre.lowerBound])
        let opciones = String(texto[abre.upperBound...]).replacingOccurrences(of: ")", with: "")
        let tipos = opciones.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let tipo = tipos.first else { continue }
        if tipo == "cd9660" || tipo == "udf" { return URL(fileURLWithPath: punto) }
        if tipos.contains("read-only"),
           FileManager.default.fileExists(atPath: punto) { return URL(fileURLWithPath: punto) }
    }
    return nil
}

/// `drutil status` no imprime nada cuando la unidad no está en el bus USB;
/// imprime la ficha del aparato con "No Media" cuando está pero vacía.
func estadoLector() -> EstadoLector {
    let salida = sh("/usr/bin/drutil", ["status"], tiempo: 20)
    if !salida.contains("Vendor") && !salida.contains("Type:") { return .desconectado }
    if salida.contains("No Media") { return .vacio }
    return .conDisco
}

func expulsar(_ volumen: URL?) {
    if let volumen {
        sh("/usr/sbin/diskutil", ["eject", volumen.path], tiempo: 60)
    } else {
        sh("/usr/bin/drutil", ["tray", "eject"], tiempo: 60)
    }
}

/// Carpeta libre: "Vacaciones 2007" → "Vacaciones 2007 2" → "Vacaciones 2007 3"…
func carpetaLibre(_ nombre: String, en base: URL = Ajustes.destinoBase) -> URL {
    var candidata = base.appendingPathComponent(nombre)
    var n = 2
    while FileManager.default.fileExists(atPath: candidata.path) {
        candidata = base.appendingPathComponent("\(nombre) \(n)")
        n += 1
    }
    return candidata
}

func limpiarNombre(_ nombre: String) -> String {
    let limpio = nombre
        .replacingOccurrences(of: "/", with: "-")
        .replacingOccurrences(of: "\n", with: " ")
        .trimmingCharacters(in: .whitespaces)
    return limpio.isEmpty ? "CD sin nombre" : limpio
}

// MARK: - Plan de copia (reanudar / duplicado / nueva)

enum Plan {
    case nueva(URL)
    /// Carpeta a medias del MISMO disco: seguimos ahí y saltamos lo que ya está bien.
    case reanudar(URL, yaHechos: Set<String>, bytesYa: Int64)
    /// Ese disco ya está entero en esa carpeta: no se toca nada.
    case duplicado(URL)
}

/// Decide qué hacer con un disco mirando lo que ya hay en la carpeta destino.
/// La clave: una carpeta solo es "el mismo disco" si sus ficheros son un
/// subconjunto de los del disco. Si tiene ficheros que el disco no trae, es otro CD
/// que casualmente se llama igual, y entonces toca carpeta nueva con sufijo.
func planificar(nombre: String, ficheros: [String: Int64],
                en base: URL = Ajustes.destinoBase) -> Plan {
    var candidatas: [URL] = [base.appendingPathComponent(nombre)]
    var n = 2
    while true {
        let siguiente = base.appendingPathComponent("\(nombre) \(n)")
        guard FileManager.default.fileExists(atPath: siguiente.path) else { break }
        candidatas.append(siguiente)
        n += 1
    }

    for carpeta in candidatas {
        var esDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: carpeta.path, isDirectory: &esDir),
              esDir.boolValue else { continue }

        let dentro = mapaDeCarpeta(carpeta)
        let ajenos = dentro.keys.filter { ficheros[$0] == nil }
        // Un par de ficheros ajenos (un .DS_Store que meta el Finder, un resto suelto)
        // no convierten la carpeta en "otro disco". Muchos sí.
        let tolerancia = max(2, dentro.count / 50)
        if ajenos.count > tolerancia {
            registrar("PLAN \(nombre): descarto «\(carpeta.lastPathComponent)» — "
                    + "tiene \(ajenos.count) ficheros que este disco no trae "
                    + "(p. ej. \(ajenos.prefix(2).joined(separator: ", ")))")
            continue
        }
        if !ajenos.isEmpty {
            registrar("PLAN \(nombre): «\(carpeta.lastPathComponent)» tiene \(ajenos.count) "
                    + "ficheros sueltos que no son del disco; los dejo estar y reanudo")
        }

        // Lo que quedó dañado la vez anterior se vuelve a intentar aunque el
        // tamaño cuadre: el fichero está, pero con huecos de ceros dentro.
        let danadosAntes = leerMarcador(carpeta)
        var yaHechos: Set<String> = []
        var bytesYa: Int64 = 0
        for (rel, tam) in dentro where ficheros[rel] == tam && !danadosAntes.contains(rel) {
            yaHechos.insert(rel)
            bytesYa += tam
        }
        if !danadosAntes.isEmpty {
            registrar("PLAN \(nombre): «\(carpeta.lastPathComponent)» tenía "
                    + "\(danadosAntes.count) ficheros dañados; los reintento")
        }
        if yaHechos.count == ficheros.count { return .duplicado(carpeta) }
        registrar("PLAN \(nombre): reanudo en «\(carpeta.lastPathComponent)» — "
                + "\(yaHechos.count) de \(ficheros.count) ya estaban bien")
        return .reanudar(carpeta, yaHechos: yaHechos, bytesYa: bytesYa)
    }
    let nueva = carpetaLibre(nombre, en: base)
    registrar("PLAN \(nombre): carpeta nueva «\(nueva.lastPathComponent)» "
            + "(candidatas miradas: \(candidatas.count))")
    return .nueva(nueva)
}

/// Ruta relativa → tamaño, de todo lo que hay dentro de una carpeta.
func mapaDeCarpeta(_ carpeta: URL) -> [String: Int64] {
    var mapa: [String: Int64] = [:]
    guard let paseo = FileManager.default.enumerator(
        at: carpeta, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) else { return mapa }
    let prefijo = carpeta.path.count + 1
    for caso in paseo {
        guard let url = caso as? URL,
              let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              v.isRegularFile == true else { continue }
        if url.lastPathComponent == Ajustes.marcadorDanados { continue }
        mapa[String(url.path.dropFirst(prefijo))] = Int64(v.fileSize ?? 0)
    }
    return mapa
}

// MARK: - Motor

@MainActor
final class Motor: ObservableObject {
    @Published var fase: Fase = .esperando
    @Published var mensaje = "Esperando disco…"
    @Published var disco: DiscoEnCurso?
    @Published var historial: [DiscoHecho] = []
    @Published var previos: [DiscoPrevio] = []
    @Published var escaneando = false
    @Published var autoExpulsar = true

    var cdsTotales: Int { previos.count + historial.filter { $0.resultado != .duplicado }.count }
    var bytesTotales: Int64 {
        previos.reduce(0) { $0 + $1.bytes }
            + historial.filter { $0.resultado != .duplicado }.reduce(0) { $0 + $1.bytes }
    }

    @Published var cds = 0
    @Published var bytesSesion: Int64 = 0
    @Published var ficherosSesion = 0
    @Published var danadosSesion = 0
    @Published var libre: Int64 = 0
    @Published var arranque = Date()
    @Published var destino = Ajustes.destinoBase

    private var muestras: [(Date, Int64)] = []
    private var arrancado = false

    var velocidad: Double? {
        guard muestras.count >= 4, let primera = muestras.first, let ultima = muestras.last
        else { return nil }
        let dt = ultima.0.timeIntervalSince(primera.0)
        let db = Double(ultima.1 - primera.1)
        guard dt > 1, db > 0 else { return nil }
        return db / dt
    }

    var restante: TimeInterval? {
        guard let disco, let velocidad, velocidad > 0 else { return nil }
        return max(0, Double(disco.bytesTotal - disco.bytesHechos) / velocidad)
    }

    func arrancar() {
        guard !arrancado else { return }
        arrancado = true
        try? FileManager.default.createDirectory(at: Ajustes.destinoBase,
                                                 withIntermediateDirectories: true)
        registrar("=== app arrancada ===")
        escanearPrevios()
        Task.detached(priority: .utility) { [weak self] in
            await self?.vigilar()
        }
    }

    func escanearPrevios() {
        escaneando = true
        let deHoy = Set(historial.map(\.destino))
        let enCurso = disco?.destino.path
        Task.detached(priority: .utility) { [weak self] in
            var excluir = deHoy
            if let enCurso { excluir.insert(enCurso) }
            let lista = escanearCarpeta(Ajustes.destinoBase, excluyendo: excluir)
            guard let motor = self else { return }
            await MainActor.run {
                motor.previos = lista
                motor.escaneando = false
            }
        }
    }

    // -------- estado

    private func poner(_ nueva: Fase, _ texto: String) {
        fase = nueva
        mensaje = texto
    }

    private func avanzar(bytes: Int64) {
        guard disco != nil else { return }
        disco!.bytesHechos += bytes
        let ahora = Date()
        muestras.append((ahora, disco!.bytesHechos))
        muestras.removeAll { ahora.timeIntervalSince($0.0) > 20 }
    }

    private func fuera<T: Sendable>(_ bloque: @escaping @Sendable () -> T) async -> T {
        await Task.detached(priority: .utility) { bloque() }.value
    }

    // -------- bucle principal

    private func vigilar() async {
        while true {
            libre = await fuera { espacioLibre() }

            // Un volumen ya montado manda sobre todo lo demás.
            if let volumen = await fuera({ volumenOptico() }) {
                try? await Task.sleep(for: .seconds(1))
                await copiarDisco(volumen)

                if autoExpulsar, fase != .sinLector {
                    poner(.expulsado, "Expulsando… ya puedes meter el siguiente")
                    await fuera { expulsar(volumen) }
                }
                var esperado = 0
                while await fuera({ volumenOptico() }) != nil && esperado < 90 {
                    try? await Task.sleep(for: .seconds(2))
                    esperado += 2
                }
                continue
            }

            switch await fuera({ estadoLector() }) {
            case .desconectado:
                poner(.sinLector, "El lector no aparece en el USB. Desenchúfalo y vuelve a "
                                + "enchufarlo; en cuanto vuelva sigo solo.")
                try? await Task.sleep(for: .seconds(3))

            case .vacio:
                poner(.esperando, "Esperando disco…")
                try? await Task.sleep(for: .seconds(1))

            case .conDisco:
                poner(.analizando, "Disco detectado, esperando a que monte…")
                var esperado = 0
                while esperado < Ajustes.esperaMontaje,
                      await fuera({ volumenOptico() }) == nil,
                      await fuera({ estadoLector() }) == .conDisco {
                    try? await Task.sleep(for: .seconds(1))
                    esperado += 1
                }
                if await fuera({ volumenOptico() }) == nil,
                   await fuera({ estadoLector() }) == .conDisco {
                    let rescatado = await rescatar()
                    if !rescatado {
                        poner(.atascado, "Este disco no hay manera. Sácalo, límpialo con un paño "
                                       + "y déjalo para el final.")
                        registrar("FALLO montaje tras varios intentos")
                        sonar("Basso")
                        await fuera { expulsar(nil) }
                        try? await Task.sleep(for: .seconds(12))
                    }
                }
            }
        }
    }

    private func rescatar() async -> Bool {
        for intento in 1...Ajustes.reintentosMontaje {
            poner(.rescatando, "El disco no monta — intento \(intento) de \(Ajustes.reintentosMontaje)")

            let disco: String? = await fuera {
                var actual: String?
                for linea in sh("/usr/sbin/diskutil", ["list"]).split(separator: "\n") {
                    let texto = String(linea)
                    if texto.hasSuffix("(external, physical):"),
                       let hueco = texto.firstIndex(of: " ") {
                        actual = String(texto[texto.startIndex..<hueco])
                    } else if let a = actual,
                              texto.contains("CD_partition_scheme") || texto.contains("CD_ROM") {
                        return a
                    }
                }
                return nil
            }

            if let disco {
                _ = await fuera { sh("/usr/sbin/diskutil", ["mountDisk", disco]) }
                try? await Task.sleep(for: .seconds(4))
                if await fuera({ volumenOptico() }) != nil { return true }
            }

            await fuera { expulsar(nil) }
            try? await Task.sleep(for: .seconds(4))
            _ = await fuera { sh("/usr/bin/drutil", ["tray", "close"]) }
            for _ in 0..<Ajustes.esperaMontaje {
                try? await Task.sleep(for: .seconds(1))
                if await fuera({ volumenOptico() }) != nil { return true }
            }
        }
        return false
    }

    // -------- copia de un disco

    private func copiarDisco(_ volumen: URL) async {
        let nombre = limpiarNombre(volumen.lastPathComponent)
        poner(.analizando, "Leyendo el índice de «\(nombre)»…")

        let (ficheros, total) = await fuera { listar(volumen) }
        guard !ficheros.isEmpty else {
            registrar("VACÍO \(nombre): no se pudo leer ningún fichero")
            poner(.atascado, "No he podido leer «\(nombre)». Sácalo, límpialo y prueba otra vez.")
            sonar("Basso")
            try? await Task.sleep(for: .seconds(6))
            return
        }

        let raiz = volumen.path.count + 1
        var mapa: [String: Int64] = [:]
        for (url, tam) in ficheros { mapa[String(url.path.dropFirst(raiz))] = tam }

        let indice = mapa
        let plan = await fuera { planificar(nombre: nombre, ficheros: indice) }

        let destino: URL
        var yaHechos: Set<String> = []
        var bytesYa: Int64 = 0
        var reanudado = false

        switch plan {
        case .duplicado(let carpeta):
            registrar("DUPLICADO \(nombre): ya estaba entero en \(carpeta.lastPathComponent)")
            historial.insert(DiscoHecho(nombre: nombre, destino: carpeta.path,
                                        ficheros: ficheros.count, esperados: ficheros.count,
                                        bytes: total, segundos: 0, danados: [],
                                        resultado: .duplicado, hora: Date()), at: 0)
            poner(.expulsado, "«\(nombre)» ya estaba copiado en «\(carpeta.lastPathComponent)» — "
                            + "no lo copio otra vez")
            sonar("Submarine")
            return

        case .reanudar(let carpeta, let hechos, let bytes):
            destino = carpeta
            yaHechos = hechos
            bytesYa = bytes
            reanudado = !hechos.isEmpty
            if reanudado {
                registrar("REANUDA \(nombre) en \(carpeta.lastPathComponent): "
                        + "\(hechos.count)/\(ficheros.count) ya estaban")
            }

        case .nueva(let carpeta):
            destino = carpeta
        }

        let soloAudio = ficheros.allSatisfy { $0.0.pathExtension.lowercased() == "aiff" }

        disco = DiscoEnCurso(nombre: nombre, destino: destino, bytesTotal: total,
                             bytesHechos: bytesYa, ficherosTotal: ficheros.count,
                             ficherosHechos: yaHechos.count, esAudio: soloAudio,
                             reanudado: reanudado)
        muestras.removeAll()

        registrar(String(format: "INICIO %@ -> %@ (%.2f GB, %d ficheros%@)",
                         nombre, destino.path, Double(total) / 1e9, ficheros.count,
                         reanudado ? ", reanudando" : ""))
        if soloAudio { registrar("AVISO \(nombre): parece un CD de audio") }

        poner(.copiando, reanudado ? "Reanudando «\(nombre)»" : "Copiando «\(nombre)»")
        Vigilancia.copiando = true
        Vigilancia.discoActual = nombre
        defer { Vigilancia.copiando = false }
        try? FileManager.default.createDirectory(at: destino, withIntermediateDirectories: true)
        await fuera { limpiarReintentos(destino) }

        var danados: [String: FicheroDanado] = [:]
        var pendientes = ficheros.filter { !yaHechos.contains(String($0.0.path.dropFirst(raiz))) }
        var interrumpido = false

        // Varias pasadas: la primera copia todo, las siguientes solo reintentan
        // lo que salió dañado. A veces a la segunda o tercera el disco sí se deja leer.
        for pasada in 1...Ajustes.pasadas {
            if pendientes.isEmpty || interrumpido { break }
            disco?.pasada = pasada
            if pasada > 1 {
                poner(.copiando, "Reintento \(pasada) de \(Ajustes.pasadas) sobre "
                                + "\(pendientes.count) ficheros con problemas")
                registrar("PASADA \(pasada) \(nombre): \(pendientes.count) ficheros a reintentar")
                try? await Task.sleep(for: .seconds(2))
            }

            var siguienteRonda: [(URL, Int64)] = []

            for (origen, tam) in pendientes {
                // Si el lector se cae, paramos en seco: no tiene sentido marcar
                // 500 ficheros como ilegibles cuando el problema es el USB.
                if !FileManager.default.fileExists(atPath: volumen.path) {
                    interrumpido = true
                    break
                }

                let relativa = String(origen.path.dropFirst(raiz))
                disco?.ficheroActual = relativa
                let salida = destino.appendingPathComponent(relativa)
                let primeraVez = pasada == 1

                // En los reintentos escribimos a un fichero aparte y solo sustituimos
                // al bueno si sale MEJOR. Si no, un tercer intento peor que el segundo
                // te dejaría en el disco una copia peor de la que ya tenías.
                let escribirEn = primeraVez ? salida : salida.appendingPathExtension("reintento")
                let mejorHasta = danados[relativa]?.bytesMalos ?? Int64.max

                let resultado: Result<ResultadoCopia, NSError> = await Task.detached(priority: .utility) {
                    do {
                        try FileManager.default.createDirectory(
                            at: salida.deletingLastPathComponent(), withIntermediateDirectories: true)
                        let r = try copiarFichero(origen, escribirEn, tamano: tam) { trozo in
                            if primeraVez { Task { @MainActor in self.avanzar(bytes: trozo) } }
                        }
                        if !primeraVez {
                            if r.salvado, r.bytesMalos < mejorHasta {
                                try? FileManager.default.removeItem(at: salida)
                                try? FileManager.default.moveItem(at: escribirEn, to: salida)
                            } else {
                                try? FileManager.default.removeItem(at: escribirEn)
                            }
                        }
                        return .success(r)
                    } catch {
                        if !primeraVez { try? FileManager.default.removeItem(at: escribirEn) }
                        return .failure(error as NSError)
                    }
                }.value

                switch resultado {
                case .success(let r) where r.bytesMalos == 0:
                    danados[relativa] = nil                      // esta vez salió entero
                    if !primeraVez {
                        registrar("RESCATADO \(nombre): \(relativa) salió entero al intento \(pasada)")
                    }

                case .success(let r):
                    let anterior = danados[relativa]?.bytesMalos ?? Int64.max
                    if r.bytesMalos < anterior {
                        danados[relativa] = FicheroDanado(
                            ruta: relativa, bytesMalos: r.bytesMalos, salvado: r.salvado,
                            motivo: r.salvado
                                ? "\(r.bytesMalos / 1024) KB ilegibles, el resto está"
                                : "no se pudo leer nada")
                    }
                    siguienteRonda.append((origen, tam))

                case .failure(let error):
                    danados[relativa] = FicheroDanado(
                        ruta: relativa, bytesMalos: tam, salvado: false,
                        motivo: error.localizedDescription)
                    siguienteRonda.append((origen, tam))
                }

                if pasada == 1 { disco?.ficherosHechos += 1 }
                disco?.danados = Array(danados.values)
            }

            pendientes = siguienteRonda
        }

        // -------- cierre
        let segundos = Int(Date().timeIntervalSince(disco?.inicio ?? Date()))
        let lista = Array(danados.values)

        if interrumpido {
            registrar("INTERRUMPIDO \(nombre): el lector desapareció a mitad. "
                    + "Vuelve a meter el disco y sigo donde iba.")
            poner(.sinLector, "Se ha ido el lector copiando «\(nombre)». Desenchúfalo y vuelve a "
                            + "enchufarlo, mete otra vez el disco y sigo donde lo dejé.")
            sonar("Basso")
            historial.insert(DiscoHecho(nombre: nombre, destino: destino.path,
                                        ficheros: disco?.ficherosHechos ?? 0,
                                        esperados: ficheros.count,
                                        bytes: disco?.bytesHechos ?? 0, segundos: segundos,
                                        danados: lista, resultado: .interrumpido,
                                        hora: Date()), at: 0)
            disco = nil
            escanearPrevios()
            return
        }

        poner(.verificando, "Comprobando «\(nombre)»…")
        let paraMarcador = lista
        await fuera { escribirMarcador(destino, danados: paraMarcador) }
        let copiados = await fuera { contarFicheros(destino) }
        let perdidos = lista.filter { !$0.salvado }.count
        let bien = lista.isEmpty && copiados == ficheros.count

        if bien {
            registrar("OK \(nombre): \(copiados) ficheros en \(segundos)s")
            sonar("Glass")
        } else {
            registrar("AVISO \(nombre): \(copiados)/\(ficheros.count) ficheros, "
                    + "\(lista.count - perdidos) salvados a medias, \(perdidos) perdidos, \(segundos)s")
            sonar("Basso")
        }

        historial.insert(DiscoHecho(nombre: nombre, destino: destino.path,
                                    ficheros: copiados, esperados: ficheros.count,
                                    bytes: disco?.bytesHechos ?? 0, segundos: segundos,
                                    danados: lista, resultado: bien ? .bien : .conFallos,
                                    hora: Date()), at: 0)
        cds += 1
        bytesSesion += disco?.bytesHechos ?? 0
        ficherosSesion += copiados
        danadosSesion += lista.count
        disco = nil
        escanearPrevios()
    }

    // -------- botones

    func expulsarAhora() {
        Task.detached(priority: .utility) { expulsar(volumenOptico()) }
    }

    func abrirCarpeta() {
        NSWorkspace.shared.open(Ajustes.destinoBase)
    }

    func elegirCarpeta() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = Ajustes.destinoBase
        panel.prompt = "Usar esta carpeta"
        panel.message = "¿Dónde quieres que se guarde cada CD?"
        guard panel.runModal() == .OK, let elegida = panel.url else { return }
        UserDefaults.standard.set(elegida.path, forKey: Ajustes.claveDestino)
        destino = elegida
        registrar("DESTINO cambiado a \(elegida.path)")
        try? FileManager.default.createDirectory(at: elegida, withIntermediateDirectories: true)
        historial.removeAll()
        escanearPrevios()
    }
}

// MARK: - Trabajo pesado (fuera del hilo principal)

struct ResultadoCopia: Sendable {
    var bytesBuenos: Int64
    var bytesMalos: Int64
    var salvado: Bool
}

func espacioLibre() -> Int64 {
    let inicio = FileManager.default.homeDirectoryForCurrentUser
    let valores = try? inicio.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
    return Int64(valores?.volumeAvailableCapacityForImportantUsage ?? 0)
}

func listar(_ origen: URL) -> ([(URL, Int64)], Int64) {
    var ficheros: [(URL, Int64)] = []
    var total: Int64 = 0
    let claves: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
    guard let paseo = FileManager.default.enumerator(
        at: origen, includingPropertiesForKeys: claves,
        options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return ([], 0) }

    for caso in paseo {
        guard let url = caso as? URL else { continue }
        if Ajustes.ignorar.contains(url.lastPathComponent) { continue }
        let v = try? url.resourceValues(forKeys: Set(claves))
        guard v?.isRegularFile == true else { continue }
        let tam = Int64(v?.fileSize ?? 0)
        ficheros.append((url, tam))
        total += tam
    }
    return (ficheros, total)
}

/// Copia saltando sectores ilegibles, al estilo de ddrescue: cada trozo se reintenta
/// y, si el disco no se deja, se rellena con ceros y se SIGUE con el resto del fichero.
/// Así una foto con un arañazo se guarda con la mitad buena en vez de perderse entera.
func copiarFichero(_ origen: URL, _ destino: URL, tamano: Int64,
                   progreso: @escaping (Int64) -> Void) throws -> ResultadoCopia {
    let entrada = try FileHandle(forReadingFrom: origen)
    defer { try? entrada.close() }

    FileManager.default.createFile(atPath: destino.path, contents: nil)
    guard let salida = try? FileHandle(forWritingTo: destino) else {
        throw CocoaError(.fileWriteUnknown)
    }
    defer { try? salida.close() }

    var posicion: Int64 = 0
    var malos: Int64 = 0

    while posicion < tamano {
        let cuanto = Int(min(Int64(Ajustes.trozo), tamano - posicion))
        var trozo: Data?

        for intento in 0..<Ajustes.reintentosLectura {
            do {
                try entrada.seek(toOffset: UInt64(posicion))
                trozo = try entrada.read(upToCount: cuanto)
                break
            } catch {
                trozo = nil
                if intento < Ajustes.reintentosLectura - 1 { Thread.sleep(forTimeInterval: 0.4) }
            }
        }

        if let leido = trozo, !leido.isEmpty {
            try? salida.write(contentsOf: leido)
            posicion += Int64(leido.count)
            progreso(Int64(leido.count))
        } else {
            try? salida.write(contentsOf: Data(count: cuanto))   // hueco de ceros
            malos += Int64(cuanto)
            posicion += Int64(cuanto)
            progreso(Int64(cuanto))
        }
    }

    // Si no se ha podido leer absolutamente nada, el fichero de ceros no vale para nada.
    if malos >= tamano, tamano > 0 {
        try? FileManager.default.removeItem(at: destino)
        return ResultadoCopia(bytesBuenos: 0, bytesMalos: tamano, salvado: false)
    }

    if let atributos = try? FileManager.default.attributesOfItem(atPath: origen.path),
       let fecha = atributos[.modificationDate] {
        try? FileManager.default.setAttributes([.modificationDate: fecha],
                                               ofItemAtPath: destino.path)
    }
    return ResultadoCopia(bytesBuenos: tamano - malos, bytesMalos: malos, salvado: true)
}

func escanearCarpeta(_ base: URL, excluyendo: Set<String>) -> [DiscoPrevio] {
    let claves: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey]
    guard let hijos = try? FileManager.default.contentsOfDirectory(
        at: base, includingPropertiesForKeys: claves, options: [.skipsHiddenFiles])
    else { return [] }

    var salida: [DiscoPrevio] = []
    for carpeta in hijos {
        guard (try? carpeta.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
              !excluyendo.contains(carpeta.path) else { continue }

        var n = 0
        var bytes: Int64 = 0
        if let paseo = FileManager.default.enumerator(
            at: carpeta, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) {
            for caso in paseo {
                guard let url = caso as? URL,
                      url.lastPathComponent != Ajustes.marcadorDanados,
                      let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      v.isRegularFile == true else { continue }
                n += 1
                bytes += Int64(v.fileSize ?? 0)
            }
        }
        let fecha = (try? carpeta.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate ?? .distantPast
        salida.append(DiscoPrevio(nombre: carpeta.lastPathComponent,
                                  ficheros: n, bytes: bytes, fecha: fecha))
    }
    return salida.sorted { $0.fecha > $1.fecha }
}

/// Rutas relativas que quedaron dañadas en una copia anterior de esa carpeta.
func leerMarcador(_ carpeta: URL) -> Set<String> {
    let ruta = carpeta.appendingPathComponent(Ajustes.marcadorDanados)
    guard let texto = try? String(contentsOf: ruta, encoding: .utf8) else { return [] }
    return Set(texto.split(separator: "\n").map(String.init).filter { !$0.isEmpty })
}

func escribirMarcador(_ carpeta: URL, danados: [FicheroDanado]) {
    let ruta = carpeta.appendingPathComponent(Ajustes.marcadorDanados)
    guard !danados.isEmpty else {
        try? FileManager.default.removeItem(at: ruta)   // ya está todo bien
        return
    }
    let texto = danados.map(\.ruta).sorted().joined(separator: "\n") + "\n"
    try? texto.write(to: ruta, atomically: true, encoding: .utf8)
}

/// Restos de un reintento que se quedó a medias porque la app murió.
func limpiarReintentos(_ carpeta: URL) {
    guard let paseo = FileManager.default.enumerator(at: carpeta,
                                                     includingPropertiesForKeys: nil) else { return }
    for caso in paseo {
        guard let url = caso as? URL, url.pathExtension == "reintento" else { continue }
        try? FileManager.default.removeItem(at: url)
    }
}

func contarFicheros(_ carpeta: URL) -> Int {
    guard let paseo = FileManager.default.enumerator(
        at: carpeta, includingPropertiesForKeys: [.isRegularFileKey]) else { return 0 }
    var n = 0
    for caso in paseo {
        guard let url = caso as? URL else { continue }
        if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true { n += 1 }
    }
    return n
}
