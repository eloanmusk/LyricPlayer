import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let appController = AppController()
app.delegate = appController
app.run()
