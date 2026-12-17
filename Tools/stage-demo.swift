// Recreates the demo files behind the store pictures, in a pretend home folder.
//
// Usage: swift Tools/stage-demo.swift <home-dir>
// Writes <home-dir>/Downloads (the seven files of mac-01 and the hero) and
// <home-dir>/Pictures/Nature Walk (the photos of mac-04). Then, with a debug build:
//   open -n -a Renamer.app <home-dir>/Downloads --args --run --snapshot <dir> --appearance light --pretend-home <home-dir>
// and copy rename-review@2x.png to AppStore/windows/ for Tools/make-art.swift.
// Every name in these files is made up; the photos are macOS's own user pictures.
import AppKit
import PDFKit

let home = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let downloads = home.appendingPathComponent("Downloads"), walk = home.appendingPathComponent("Pictures/Nature Walk")
for folder in [downloads, walk] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

func run(_ tool: String, _ arguments: String...) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { fatalError("\(tool) failed") }
}

func photo(_ picture: String, _ target: URL) throws {
    let source = "/Library/User Pictures/\(picture).heic"
    if target.pathExtension == "jpg" { try run("/usr/bin/sips", "-s", "format", "jpeg", source, "--out", target.path) }
    // Some of the pictures are links; copy what they point to.
    else { try Data(contentsOf: URL(fileURLWithPath: source)).write(to: target) }
}

try photo("Animals/Penguin", downloads.appendingPathComponent("IMG_4417.heic"))
try photo("Animals/Zebra", downloads.appendingPathComponent("DSC00231.jpg"))

// An invoice, as a PDF with text.
var box = CGRect(x: 0, y: 0, width: 612, height: 792)
let pdf = CGContext(downloads.appendingPathComponent("scan0042.pdf") as CFURL, mediaBox: &box, nil)!
pdf.beginPDFPage(nil)
NSGraphicsContext.current = NSGraphicsContext(cgContext: pdf, flipped: false)
let invoice = NSMutableAttributedString(string: "INVOICE #20391\n\n", attributes: [.font: NSFont.boldSystemFont(ofSize: 22)])
invoice.append(NSAttributedString(string: "Acme Plumbing LLC\n1200 Harbor Road, Tampa, FL\n\nBill to: Jordan Reyes\nDate: March 4, 2026\n\nWater heater replacement, 50 gallon: $1,850.00\nLabor, 4 hours: $420.00\n\nTotal due: $2,270.00\nPayment due within 30 days.", attributes: [.font: NSFont.systemFont(ofSize: 13)]))
invoice.draw(in: CGRect(x: 60, y: 60, width: 492, height: 672))
pdf.endPDFPage()
pdf.closePDF()

// Something like a screenshot of a settings window.
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1400, pixelsHigh: 900, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
NSColor(white: 0.95, alpha: 1).setFill()
NSRect(x: 0, y: 0, width: 1400, height: 900).fill()
NSColor.white.setFill()
NSBezierPath(roundedRect: NSRect(x: 200, y: 120, width: 1000, height: 660), xRadius: 18, yRadius: 18).fill()
("Wi-Fi Settings" as NSString).draw(at: NSPoint(x: 240, y: 700), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 34), .foregroundColor: NSColor.black])
for (row, line) in ["Network: Harbor Cafe Guest", "Status: Connected", "IP Address: 192.168.1.42", "Router: 192.168.1.1", "DNS: 1.1.1.1, 8.8.8.8", "Signal strength: Excellent"].enumerated() {
    (line as NSString).draw(at: NSPoint(x: 240, y: 620 - 56 * CGFloat(row)), withAttributes: [.font: NSFont.systemFont(ofSize: 22), .foregroundColor: NSColor.darkGray])
}
try rep.representation(using: .png, properties: [:])!.write(to: downloads.appendingPathComponent("Screenshot 2026-11-28 at 3.14.07 PM.png"))

// A letter, a note and a voice memo.
let letter = home.appendingPathComponent("letter.txt")
try "Residential Lease Renewal\n\nDear Ms. Alvarez,\n\nThis letter confirms the renewal of your lease for the apartment at 48 Bayshore Drive, Unit 3B, for a further twelve months beginning January 1, 2027. The monthly rent will be $2,150.\n\nSincerely,\nHarbor Property Management\n".write(to: letter, atomically: true, encoding: .utf8)
try run("/usr/bin/textutil", "-convert", "docx", letter.path, "-output", downloads.appendingPathComponent("Document1.docx").path)
try FileManager.default.removeItem(at: letter)
try "Podcast planning call\n\nTopics for next week: the new iPad, smart home sensors, listener questions.\nBook a guest for the January episode.\nMove recording to Wednesday.\n".write(to: downloads.appendingPathComponent("Untitled.txt"), atomically: true, encoding: .utf8)
try run("/usr/bin/say", "-o", downloads.appendingPathComponent("New Recording 12.m4a").path, "--file-format=m4af", "--data-format=aac", "Reminder to call the dentist and move my appointment from Tuesday to Thursday afternoon.")

// A folder of photos to number.
for (index, picture) in ["Nature/Leaf", "Animals/Owl", "Flowers/Sunflower", "Nature/Nest", "Flowers/Dandelion", "Animals/Eagle", "Nature/Cactus"].enumerated() {
    try photo(picture, walk.appendingPathComponent("IMG_\(2081 + index * 3).heic"))
}
print("Staged \(home.path)")
