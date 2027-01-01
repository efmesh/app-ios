import Foundation
import EFMeshKit

// swift run EFMeshKitSelfTest                         unit checks + session against the fake radio
// swift run EFMeshKitSelfTest --vectors <dir>         also the shared EF vectors (efmesh-app spec/vectors)
// swift run EFMeshKitSelfTest --sim 127.0.0.1:4403,127.0.0.1:4404   also two meshtasticd nodes over TCP

func hostPort(_ s: String) -> (String, UInt16)? {
    let p = s.split(separator: ":")
    guard p.count == 2, let port = UInt16(p[1]) else { return nil }
    return (String(p[0]), port)
}

let args = CommandLine.arguments
func arg(_ name: String) -> String? { args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }

unitFraming()
unitSquad()
unitChecker()
unitProfile()
unitMisc()
await sessionTests()
await protocolRuleTests()
await writeAnswerTests()
await rosterTests()
talkTests()
await uplinkTests()
alertTests()
await securityTests()
displayTextTests()
radioLogTests()
await robustnessTests()
await deliveryTimeoutTests()
await broadcastDeliveryTests()
await sendingStateTests()
await dmKeyTests()
meetTests()
await pacingTests()
await parityTests()
appWordsTests()
await deliveredByTests()
await linkTimingTests()
rosterPerSquadTests()
historyCapTests()
sharedTableTests()
ux4Tests()
ux4PrivacyTests()
ux4StatusTests()
ux4WhoCanSeeTests()
ux4MapTests()
ux4NameTests()
ux4MinorsTests()
busyTests()
vectorTests(arg("--vectors") ?? defaultVectorDir)
if let sim = arg("--sim") {
    let hp = sim.split(separator: ",").compactMap { hostPort(String($0)) }
    if hp.count == 2 { await simTests(hp[0], hp[1]) } else { print("--sim wants hostA:port,hostB:port") ; exit(2) }
}
exit(Harness.shared.finish())
