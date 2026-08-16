import SwiftUI

/// Bandera que mira el delegado para no dejar salir a la app a mitad de una copia.
@MainActor
enum Vigilancia {
    static var copiando = false
    static var discoActual = ""
}

@MainActor
final class Delegado: NSObject, NSApplicationDelegate {
    /// Dos copiadores a la vez se pisan: los dos ven el mismo disco y lo copian
    /// dos veces en carpetas distintas. Si ya hay uno, traemos ese al frente y salimos.
    func applicationDidFinishLaunching(_ aviso: Notification) {
        // Modo diagnóstico: `Copiador --probar "/ruta/de/una/carpeta"` dice qué haría
        // si metieras ahora el disco que produjo esa carpeta. Sirve para comprobar
        // que reanudar / duplicado deciden bien sin gastar discos.
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "--probar"), i + 3 < args.count {
            let base = URL(fileURLWithPath: args[i + 1])       // carpeta destino a examinar
            let nombre = args[i + 2]                            // nombre del CD que "metemos"
            let comoDisco = URL(fileURLWithPath: args[i + 3])   // carpeta que hace de disco
            let mapa = mapaDeCarpeta(comoDisco)
            print("disco «\(nombre)» con \(mapa.count) ficheros, mirando en \(base.lastPathComponent)")
            switch planificar(nombre: nombre, ficheros: mapa, en: base) {
            case .duplicado(let d):
                print("PLAN: duplicado → ya está en «\(d.lastPathComponent)», no copiar")
            case .reanudar(let d, let hechos, let bytes):
                print("PLAN: reanudar en «\(d.lastPathComponent)» — "
                    + "\(hechos.count) ficheros ya hechos, \(bytes) bytes")
            case .nueva(let d):
                print("PLAN: carpeta nueva «\(d.lastPathComponent)»")
            }
            exit(0)
        }

        let mio = ProcessInfo.processInfo.processIdentifier
        let otras = NSRunningApplication
            .runningApplications(withBundleIdentifier: "com.quilofra.copiadorcds")
            .filter { $0.processIdentifier != mio }
        if let otra = otras.first {
            otra.activate()
            NSApp.terminate(nil)
        }
    }

    /// Cerrar la ventana NO mata la app: la copia sigue y el icono se queda en el Dock.
    /// (Con `true` una copia de media hora se perdía por cerrar la ventana sin pensar.)
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows visibles: Bool) -> Bool {
        if !visibles { app.windows.first?.makeKeyAndOrderFront(nil) }
        return true
    }

    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        guard Vigilancia.copiando else { return .terminateNow }
        let alerta = NSAlert()
        alerta.alertStyle = .warning
        alerta.messageText = "Hay una copia en marcha"
        alerta.informativeText = "Se está copiando «\(Vigilancia.discoActual)». Si sales ahora, "
            + "esa carpeta se queda a medias y habrá que volver a pasar el disco."
        alerta.addButton(withTitle: "Seguir copiando")
        alerta.addButton(withTitle: "Salir igualmente")
        return alerta.runModal() == .alertFirstButtonReturn ? .terminateCancel : .terminateNow
    }
}

@main
struct CopiadorApp: App {
    @NSApplicationDelegateAdaptor(Delegado.self) var delegado
    @StateObject private var motor = Motor()

    var body: some Scene {
        WindowGroup("Copiador de CDs") {
            Panel(motor: motor)
                .onAppear { motor.arrancar() }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 700, height: 780)
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}
