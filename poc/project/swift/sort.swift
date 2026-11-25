// Bloco 8, P0: custo da ordenação do Finder (código descartável). Uso: sort <pasta-com-100-mil>
import Foundation
func ms(_ f: () -> Void) -> Double { var b: [Double] = []; f(); for _ in 0..<5 { let t = DispatchTime.now().uptimeNanoseconds; f(); b.append(Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6) }; return b.sorted()[2] }
let names = try! FileManager.default.contentsOfDirectory(atPath: CommandLine.arguments[1])
let ns = names.map { $0 as NSString }
let loc = Locale.current as CFLocale
let opts: CFStringCompareFlags = [.compareCaseInsensitive, .compareNumerically, .compareWidthInsensitive, .compareForcedOrdering]
var ref: [String] = []
print(String(format: "Swift String + localizedStandardCompare : %8.1f ms", ms { ref = names.sorted { $0.localizedStandardCompare($1) == .orderedAscending } }))
var a: [NSString] = []
print(String(format: "[NSString] + localizedStandardCompare   : %8.1f ms", ms { a = ns.sorted { $0.localizedStandardCompare($1 as String) == .orderedAscending } }))
var b: [NSString] = []
print(String(format: "[NSString] + CFStringCompareWithOptionsAndLocale: %8.1f ms", ms { b = ns.sorted { CFStringCompareWithOptionsAndLocale($0, $1, CFRangeMake(0, $0.length), opts, loc) == .compareLessThan } }))
var c: [NSString] = []
print(String(format: "NSArray sortedArray(using: localizedStandardCompare:): %8.1f ms", ms { c = (ns as NSArray).sortedArray(using: #selector(NSString.localizedStandardCompare(_:))) as! [NSString] }))
print("iguais à referência: a=\(a.map{$0 as String} == ref) b=\(b.map{$0 as String} == ref) c=\(c.map{$0 as String} == ref)")
print("locale: \(Locale.current.identifier)")
