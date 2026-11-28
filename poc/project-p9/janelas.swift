// Lista os títulos das janelas de um processo pelo servidor de janelas (sem acessibilidade).
// Uso: janelas <pid>
import CoreGraphics
import Foundation
let pid = Int32(CommandLine.arguments[1])!
let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
for w in list where (w[kCGWindowOwnerPID as String] as? Int32) == pid && (w[kCGWindowLayer as String] as? Int) == 0 {
    print(w[kCGWindowName as String] as? String ?? "(sem título)")
}
