import AppKit
import Foundation
import SnifferCore
import SwiftUI

/// `MacSniffer --snapshot <scanPath> <outPNG> [--zoom <rel path>] [--hover <rel path>] [--filter <text>] [--size WxH]`
/// Scans, lays out, renders the treemap offscreen at 2x with the live view's drawing code, writes a PNG.
enum SnapshotCommand {
    struct Options {
        var scanPath: String
        var output: String
        var zoom: String?
        var hover: String?
        var filter = ""
        var size = CGSize(width: 1400, height: 900)
        var depth = 2
        var dark = true
    }

    struct Failure: Error { let message: String }

    @MainActor static func run(arguments: [String]) -> Never {
        let options: Options
        do { options = try parse(arguments) } catch let failure as Failure {
            fail(failure.message)
        } catch { fail("\(error)") }

        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do {
                let path = try await render(options)
                print(path)
                exit(0)
            } catch let failure as Failure {
                fail(failure.message)
            } catch { fail("\(error)") }
        }
        NSApplication.shared.run()
        exit(0)
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("snapshot: \(message)\n".utf8))
        exit(1)
    }

    static func parse(_ args: [String]) throws -> Options {
        var positional: [String] = []
        var zoom: String?, hover: String?, filter = "", size = CGSize(width: 1400, height: 900)
        var depth = AppModel.defaultDetailLevel
        var dark = true
        var i = 0
        func value(_ flag: String) throws -> String {
            i += 1
            guard i < args.count else { throw Failure(message: "missing value for \(flag)") }
            return args[i]
        }
        while i < args.count {
            switch args[i] {
            case "--zoom": zoom = try value("--zoom")
            case "--hover": hover = try value("--hover")
            case "--filter": filter = try value("--filter")
            case "--appearance":
                let name = try value("--appearance")
                guard name == "dark" || name == "light" else {
                    throw Failure(message: "--appearance must be dark or light")
                }
                dark = name == "dark"
            case "--depth":
                guard let d = Int(try value("--depth")), d >= 1 else {
                    throw Failure(message: "--depth must be a positive number")
                }
                depth = d
            case "--size":
                let parts = try value("--size").split(separator: "x").compactMap { Double($0) }
                guard parts.count == 2, parts.allSatisfy({ $0 >= 50 }) else {
                    throw Failure(message: "--size must look like 1400x900")
                }
                size = CGSize(width: parts[0], height: parts[1])
            case let flag where flag.hasPrefix("-") && !flag.hasPrefix("--") && flag.count > 1:
                // A Cocoa argument-domain default such as `-AppleLanguages (ru)`; AppKit reads it itself.
                _ = try value(flag)
            default: positional.append(args[i])
            }
            i += 1
        }
        guard positional.count == 2 else {
            throw Failure(message: "usage: --snapshot <scanPath> <outPNG> [--zoom <path>] [--hover <path>] [--filter <text>] [--size WxH] [--depth N] [--appearance dark|light]")
        }
        return Options(scanPath: positional[0], output: positional[1], zoom: zoom, hover: hover, filter: filter, size: size, depth: depth, dark: dark)
    }

    @MainActor
    static func render(_ options: Options) async throws -> String {
        let scanURL = URL(fileURLWithPath: (options.scanPath as NSString).expandingTildeInPath)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: scanURL.path, isDirectory: &isDir), isDir.boolValue else {
            throw Failure(message: "not a directory: \(scanURL.path)")
        }
        let model = AppModel()
        model.startScan(scanURL)
        while model.scanState == .scanning { try await Task.sleep(for: .milliseconds(50)) }
        guard var node = model.root else { throw Failure(message: "scan produced no tree") }

        if let zoom = options.zoom {
            for component in zoom.split(separator: "/") {
                guard let next = node.children.first(where: { $0.name == component }), next.isDirectory else {
                    throw Failure(message: "zoom path not found: \(zoom)")
                }
                node = next
            }
            model.zoom(to: node)
        }

        var hovered: FileNode?
        if let hover = options.hover {
            var target = model.root ?? node
            for component in hover.split(separator: "/") {
                guard let next = target.children.first(where: { $0.name == component }) else {
                    throw Failure(message: "hover path not found: \(hover)")
                }
                target = next
            }
            hovered = target
        }

        let size = options.size
        let cells = TreemapLayout.layout(root: node, in: CGRect(origin: .zero, size: size),
                                         options: treemapOptions(detail: options.depth))
        let filter = options.filter
        let palette = TreemapPalette.forScheme(options.dark ? .dark : .light)
        let view = Canvas { ctx, size in
            drawTreemap(ctx, cells: cells, size: size, filter: filter, hovered: hovered, selection: nil,
                        accent: .accentColor, palette: palette)
        }
        .frame(width: size.width, height: size.height)

        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let cgImage = renderer.cgImage else { throw Failure(message: "rendering failed") }
        guard let png = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:]) else {
            throw Failure(message: "PNG encoding failed")
        }
        let outURL = URL(fileURLWithPath: options.output)
        try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try png.write(to: outURL)
        return outURL.path
    }
}
