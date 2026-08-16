import SwiftUI

// MARK: - Formato

enum Formato {
    static func gb(_ bytes: Int64) -> String {
        String(format: "%.2f", Double(bytes) / 1_073_741_824)
    }

    static func mbs(_ bytesPorSegundo: Double) -> String {
        String(format: "%.1f", bytesPorSegundo / 1_048_576)
    }

    static func reloj(_ segundos: TimeInterval) -> String {
        let s = max(0, Int(segundos.rounded()))
        let m = s / 60, h = m / 60
        if h > 0 { return "\(h) h \(m % 60) min" }
        if m > 0 { return "\(m) min \(s % 60) s" }
        return "\(s) s"
    }

    static func hora(_ fecha: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: fecha)
    }

    static func dia(_ fecha: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "es_ES")
        f.dateFormat = "d MMM yyyy"
        return f.string(from: fecha)
    }
}

// MARK: - Piezas

/// Fondo translúcido de la ventana: el cristal de verdad del sistema.
struct Vidrio: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .underWindowBackground
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

struct Latido: View {
    let color: Color
    let animado: Bool
    @State private var encendido = true

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 11, height: 11)
            .shadow(color: color.opacity(0.7), radius: 6)
            .opacity(animado && !encendido ? 0.25 : 1)
            .animation(animado ? .easeInOut(duration: 1.3).repeatForever() : .default,
                       value: encendido)
            .onAppear { if animado { encendido = false } }
            .onChange(of: animado) { _, nuevo in encendido = !nuevo }
    }
}

struct Barra: View {
    let fraccion: Double

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.10))
                Capsule()
                    .fill(LinearGradient(colors: [Color(red: 0.76, green: 0.46, blue: 0.11),
                                                  Color(red: 0.94, green: 0.65, blue: 0.23)],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(6, g.size.width * fraccion))
                    .animation(.easeOut(duration: 0.45), value: fraccion)
            }
        }
        .frame(height: 12)
    }
}

struct Contador: View {
    let valor: String
    let etiqueta: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(valor)
                .font(.system(size: 27, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(etiqueta.uppercased())
                .font(.system(size: 10, weight: .medium))
                .tracking(0.7)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 15)
        .padding(.horizontal, 17)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
    }
}

// MARK: - Vista principal

struct Panel: View {
    @ObservedObject var motor: Motor
    @State private var tic = Date()
    private let reloj = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("Copiador de CDs")
                    .font(.system(size: 12, weight: .semibold))
                    .tracking(1.6)
                Spacer()
                Text(motor.destino.lastPathComponent)
                    .font(.system(size: 11))
                Button("Cambiar…") { motor.elegirCarpeta() }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)

            tarjetaEstado
            contadores
            historial
        }
        .padding(22)
        .frame(minWidth: 640, minHeight: 700)
        .background(Vidrio().ignoresSafeArea())
        .onReceive(reloj) { tic = $0 }
    }

    // ---- estado

    private var tarjetaEstado: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Latido(color: Color(nsColor: motor.fase.color), animado: motor.fase.late)
                Text(motor.fase.titulo)
                    .font(.system(size: 23, weight: .semibold, design: .rounded))
                Spacer()
            }
            Text(motor.mensaje)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .padding(.top, 4)

            if let d = motor.disco {
                Barra(fraccion: d.fraccion).padding(.top, 18)

                HStack(alignment: .firstTextBaseline) {
                    Text("\(Formato.gb(d.bytesHechos)) / \(Formato.gb(d.bytesTotal)) GB · "
                       + "\(d.ficherosHechos)/\(d.ficherosTotal) ficheros")
                    Spacer()
                    Text(resumenDerecha(d))
                }
                .font(.system(size: 13))
                .monospacedDigit()
                .padding(.top, 9)

                Text(d.ficheroActual)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .padding(.top, 7)

                if d.reanudado {
                    Label("Reanudando la copia de antes, no empiezo de cero",
                          systemImage: "arrow.clockwise")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(.top, 7)
                }
                if !d.danados.isEmpty {
                    Label(d.perdidos == 0
                          ? "\(d.salvados) ficheros con sectores ilegibles, salvados a medias"
                          : "\(d.salvados) salvados a medias · \(d.perdidos) ilegibles del todo",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.orange)
                        .padding(.top, 7)
                }
                if d.esAudio {
                    Label("Parece un CD de audio — para música va mejor la app Música",
                          systemImage: "music.note")
                        .font(.system(size: 12))
                        .foregroundStyle(.orange)
                        .padding(.top, 7)
                }
            } else if motor.fase == .esperando {
                HStack(spacing: 10) {
                    Image(systemName: "opticaldisc")
                        .font(.system(size: 20))
                        .foregroundStyle(.tertiary)
                    Text("Mete un disco. Cuando oigas el «ding» y salga, mete el siguiente.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 16)
            } else if motor.fase == .sinLector {
                HStack(spacing: 10) {
                    Image(systemName: "cable.connector.slash")
                        .font(.system(size: 20))
                        .foregroundStyle(.red)
                    Text("En cuanto lo vuelvas a enchufar sigo yo solo, no hace falta que toques nada.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 16)
            }

            HStack(spacing: 9) {
                Button { motor.expulsarAhora() } label: {
                    Label("Expulsar", systemImage: "eject.fill")
                }
                Button { motor.autoExpulsar.toggle() } label: {
                    Label("Auto-expulsar: \(motor.autoExpulsar ? "sí" : "no")",
                          systemImage: motor.autoExpulsar ? "checkmark.circle.fill" : "circle")
                }
                Button { motor.abrirCarpeta() } label: {
                    Label("Abrir carpeta", systemImage: "folder")
                }
                Spacer()
            }
            .buttonStyle(.glass)
            .controlSize(.large)
            .padding(.top, 20)
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
    }

    private func resumenDerecha(_ d: DiscoEnCurso) -> String {
        var trozos = ["\(Int(d.fraccion * 100))%"]
        if let v = motor.velocidad { trozos.append("\(Formato.mbs(v)) MB/s") }
        if let r = motor.restante { trozos.append("faltan \(Formato.reloj(r))") }
        else { trozos.append("calculando…") }
        return trozos.joined(separator: " · ")
    }

    // ---- contadores

    private var contadores: some View {
        HStack(spacing: 12) {
            Contador(valor: "\(motor.cdsTotales)", etiqueta: "CDs en la carpeta")
            Contador(valor: motor.escaneando ? "…" : Formato.gb(motor.bytesTotales),
                     etiqueta: "GB en la carpeta")
            Contador(valor: "\(motor.cds)", etiqueta: "Copiados hoy")
            Contador(valor: Formato.gb(motor.libre), etiqueta: "GB libres")
        }
    }

    // ---- historial

    private var historial: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Discos de esta sesión")
                Spacer()
                Text(Formato.reloj(tic.timeIntervalSince(motor.arranque)))
                    .monospacedDigit()
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)

            ScrollView {
                VStack(spacing: 0) {
                    if motor.historial.isEmpty {
                        Text("Todavía ninguno.")
                            .font(.system(size: 13))
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 6)
                    }
                    ForEach(motor.historial) { h in
                        fila(h)
                        Divider().opacity(0.35)
                    }

                    if !motor.previos.isEmpty {
                        HStack {
                            Text("Ya estaban en la carpeta")
                            Spacer()
                            Text("\(motor.previos.count) discos · "
                               + "\(Formato.gb(motor.previos.reduce(0) { $0 + $1.bytes })) GB")
                        }
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.tertiary)
                        .padding(.top, 16)
                        .padding(.bottom, 4)

                        ForEach(motor.previos) { p in
                            filaPrevia(p)
                            if p.id != motor.previos.last?.id { Divider().opacity(0.2) }
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
    }

    private func icono(_ r: Resultado) -> String {
        switch r {
        case .bien:         return "checkmark.circle.fill"
        case .conFallos:    return "exclamationmark.triangle.fill"
        case .interrumpido: return "pause.circle.fill"
        case .duplicado:    return "equal.circle.fill"
        }
    }

    private func color(_ r: Resultado) -> Color {
        switch r {
        case .bien:         return .green
        case .conFallos:    return .orange
        case .interrumpido: return .red
        case .duplicado:    return .secondary
        }
    }

    private func detalle(_ h: DiscoHecho) -> String {
        let carpeta = (h.destino as NSString).lastPathComponent
        switch h.resultado {
        case .bien:
            return carpeta
        case .duplicado:
            return "ya lo tenías en «\(carpeta)», no se ha copiado otra vez"
        case .interrumpido:
            return "a medias (\(h.ficheros)/\(h.esperados)) · vuelve a meterlo y sigo · \(carpeta)"
        case .conFallos:
            let salvados = h.danados.filter(\.salvado).count
            let perdidos = h.danados.count - salvados
            var trozos: [String] = []
            if salvados > 0 { trozos.append("\(salvados) salvados a medias") }
            if perdidos > 0 { trozos.append("\(perdidos) ilegibles") }
            return (trozos.joined(separator: " · ")) + " · " + carpeta
        }
    }

    private func filaPrevia(_ p: DiscoPrevio) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: "opticaldisc")
                .foregroundStyle(.tertiary)
                .font(.system(size: 12))
            Text(p.nombre)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            Spacer()
            Text("\(p.ficheros) fich. · \(Formato.gb(p.bytes)) GB · \(Formato.dia(p.fecha))")
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)
                .monospacedDigit()
        }
        .padding(.vertical, 7)
    }

    private func fila(_ h: DiscoHecho) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icono(h.resultado))
                .foregroundStyle(color(h.resultado))
                .font(.system(size: 14))
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 2) {
                Text(h.nombre).font(.system(size: 14, weight: .medium))
                Text(detalle(h))
                    .font(.system(size: 11.5))
                    .foregroundStyle(h.resultado == .bien ? Color.secondary : color(h.resultado))
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(h.ficheros) fich. · \(Formato.gb(h.bytes)) GB")
                Text("\(Formato.reloj(Double(h.segundos))) · \(Formato.hora(h.hora))")
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 11.5))
            .monospacedDigit()
        }
        .padding(.vertical, 10)
    }
}
