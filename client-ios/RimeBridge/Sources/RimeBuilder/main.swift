import Foundation
import NBRime

/// macOS 离线预编译工具：
/// 用与 iOS 端完全一致的 librime 1.18.0 将 YAML 方案与精简雾凇词库编译成 build/*.bin，
/// 并自动跑一遍 26 键与九宫格 T9 冒烟测试。
let args = CommandLine.arguments
guard args.count >= 3 else {
    fputs("Usage: rime-builder <shared_data_dir> <user_data_dir>\n", stderr)
    exit(2)
}

let sharedDir = args[1]
let userDir = args[2]
let fullDeploy = !args.contains("--no-deploy")

let session = NBRimeSession.shared
guard session.start(sharedDataDir: sharedDir, userDataDir: userDir, fullDeploy: fullDeploy) else {
    fputs("ERROR: Failed to initialize librime\n", stderr)
    exit(1)
}

func runTest(schema: String, keys: String, label: String) {
    guard session.selectSchema(schema) else {
        fputs("ERROR: Failed to select schema \(schema)\n", stderr)
        exit(1)
    }
    session.clearComposition()
    var last = NBRimeSnapshot()
    for ch in keys.utf8 {
        last = session.processKey(Int32(ch), maxCandidates: 10).snapshot
    }
    let top5 = last.candidates.prefix(5).map { $0.text }.joined(separator: ", ")
    print("[\(label)] schema=\(schema) input=\(keys) preedit=\(last.preedit) -> top5: [\(top5)]")
    guard !last.candidates.isEmpty else {
        fputs("ERROR: Empty candidates for \(label)\n", stderr)
        exit(1)
    }
    session.clearComposition()
}

runTest(schema: "nb_pinyin", keys: "nihao", label: "26键-你好")
runTest(schema: "nb_pinyin", keys: "zhongwenshurufa", label: "26键-整句")
runTest(schema: "nb_t9", keys: "64426", label: "九宫格-你好")
runTest(schema: "nb_t9", keys: "94664936", label: "九宫格-中文")

session.shutdown()
print("ALL RIME BUILD & SMOKE TESTS PASSED")
