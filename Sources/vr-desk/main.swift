import DeskKit
import Foundation
import GlassesKit
import SixDoFKit

if CommandLine.arguments.contains("--bench") {
    do {
        for (changing, paced) in [(false, false), (true, false), (false, true), (true, true)] {
            print(try DeskBenchmark.run(changing: changing, paced: paced).summary)
        }
    } catch {
        FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
        exit(1)
    }
    exit(0)
}

// Only created here: the camera stays off until the switch in the control window is turned on.
MainActor.assumeIsolated { DeskApp.run { CameraHeadPosition(head: $0) } }
