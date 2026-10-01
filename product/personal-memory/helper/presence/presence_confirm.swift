// OMOS 關帳在場確認 helper
//
// 定位（卡 CARD-CLOSEOUT-PRESENCE-CONFIRMATION-20261001 §1）：
// 這支程式讓關帳**無法靜默完成**。它**不證明**「這個人看過並同意了這一筆」——
// `localizedReason` 是呼叫端給的，所以呼叫端可以顯示一段看起來正常的理由
// 而實際在做別的事（confused deputy）。研究交付包 §3 有完整說明。
//
// 它保證的只有一件事：**要有人實體碰一次感測器。**
//
// 退出碼是對外契約，Ruby 端依賴它們：
//   0  確認成功
//   10 使用者取消或驗證失敗
//   11 這台機器無法做生物辨識（沒有感測器／未註冊／被停用）
//   12 用法錯誤
import Foundation
import LocalAuthentication

let args = Array(CommandLine.arguments.dropFirst())

func fail(_ code: Int32, _ message: String) -> Never {
    FileHandle.standardError.write(message.data(using: .utf8)!)
    exit(code)
}

guard let mode = args.first else {
    fail(12, "usage: presence_confirm --identify | --check | --confirm <reason>\n")
}

// `--identify` 讓呼叫端分得出「正式 helper」與「測試 stub」。
//
// 為什麼需要：conformance 要跑真的 subprocess 關帳（MCP），但不能在開發機上
// 跳出 Touch ID。測試因此在**測試 artifact** 裡放一支協定相容的 stub。
// Ruby 端在 conformance 下**要求** helper 自稱 TEST_STUB——忘了放 stub 時
// 會當場拒絕，而不是安靜地跳出提示。
// 交付檢查則反過來要求正式包裡的 helper 自稱 PRODUCTION。
if mode == "--identify" {
    print("PRODUCTION")
    exit(0)
}

let context = LAContext()
// 不提供密碼 fallback：那會讓「在場」退化成「知道密碼」，而密碼是可以被
// 寫在腳本裡的。這條 gate 的全部價值在於需要實體碰觸。
context.localizedFallbackTitle = ""
let policy = LAPolicy.deviceOwnerAuthenticationWithBiometrics

var capabilityError: NSError?
let capable = context.canEvaluatePolicy(policy, error: &capabilityError)

switch mode {
case "--check":
    // 能力查詢，**不會跳提示**。用於相容性前置檢查。
    if capable {
        print("PRESENCE_CAPABLE")
        exit(0)
    }
    fail(11, "PRESENCE_UNAVAILABLE: \(capabilityError?.localizedDescription ?? "unknown")\n")

case "--confirm":
    guard args.count >= 2, !args[1].isEmpty else {
        fail(12, "usage: presence_confirm --confirm <reason>\n")
    }
    if !capable {
        fail(11, "PRESENCE_UNAVAILABLE: \(capabilityError?.localizedDescription ?? "unknown")\n")
    }
    let reason = args[1]
    let semaphore = DispatchSemaphore(value: 0)
    var confirmed = false
    var evalError: Error?
    context.evaluatePolicy(policy, localizedReason: reason) { ok, err in
        confirmed = ok
        evalError = err
        semaphore.signal()
    }
    semaphore.wait()
    if confirmed {
        print("PRESENCE_CONFIRMED")
        exit(0)
    }
    fail(10, "PRESENCE_NOT_CONFIRMED: \(evalError?.localizedDescription ?? "declined")\n")

default:
    fail(12, "usage: presence_confirm --identify | --check | --confirm <reason>\n")
}
