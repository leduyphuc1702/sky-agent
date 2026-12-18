import AppKit

@main
enum SkyAgentMain {
    @MainActor
    static func main() {
        let arguments = CommandLine.arguments
        if HarnessRunner.shouldRunSpeakTest(arguments: arguments) {
            HarnessRunner.runSpeakTest(arguments: arguments)
            return
        }
        if HarnessRunner.shouldRunAXState(arguments: arguments) {
            HarnessRunner.runAXState()
            return
        }
        if HarnessRunner.shouldRunAXOutline(arguments: arguments) {
            HarnessRunner.runAXOutline(arguments: arguments)
            return
        }
        if HarnessRunner.shouldRunComposerLayout(arguments: arguments) {
            HarnessRunner.runComposerLayout()
            return
        }
        if HarnessRunner.shouldRunSwarm(arguments: arguments) {
            HarnessRunner.runSwarm(arguments: arguments)
            return
        }
        if HarnessRunner.shouldRunActions(arguments: arguments) {
            HarnessRunner.runActions(arguments: arguments)
            return
        }
        if HarnessRunner.shouldRunAction(arguments: arguments) {
            HarnessRunner.runAction(arguments: arguments)
            return
        }
        if HarnessRunner.shouldRun(arguments: arguments) {
            HarnessRunner.run(arguments: arguments)
            return
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}
