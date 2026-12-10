import Foundation

@main enum ViewerEntry {
    static func main() {
        guard CommandLine.arguments.dropFirst().first == "test" else {
            FileHandle.standardError.write(Data("Usage: SillViewer test --host ADDRESS [--source desktop|window:ID] [--frames 60] [--seconds 20] [--code CODE] [--script FILE] [--png FILE] [--allow-self]\n".utf8))
            exit(1)
        }
        Headless.run()
    }
}
