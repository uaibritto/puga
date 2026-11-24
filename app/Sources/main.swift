// Ponto de entrada do Puga.app (bloco 1). AppKit puro, sem storyboard nem XIB. O
// aplicativo e os documentos ficam em AppDelegate.swift (bloco 4, D1).

import AppKit

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
