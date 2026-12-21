import Foundation

@main struct SavedHostsMigrationTests {
    static func main() throws {
        let legacy = #"""
        {"hosts":[
          {"source":"beszel","ip":"192.168.1.2","port":"30333","name":"old","email":"a","secret":"discard-me","fingerprint":""},
          {"source":"agent","ip":"192.168.1.3","port":"9455","name":"direct","email":"","secret":"keep-me","fingerprint":"pin"}
        ],"selected":"beszel|192.168.1.2:30333|old"}
        """#
        let decoder = JSONDecoder()
        let migrated = try decoder.decode(SavedHosts.self, from: Data(legacy.utf8))
        precondition(migrated.needsMigration && migrated.hosts.count == 1)
        precondition(migrated.active?.secret == "keep-me")
        precondition(migrated.selected == "agent|192.168.1.3:9455|")
        let data = try JSONEncoder().encode(migrated)
        precondition(!String(decoding: data, as: UTF8.self).contains("discard-me"))
        let restored = try decoder.decode(SavedHosts.self, from: data)
        precondition(!restored.needsMigration && restored.active?.secret == "keep-me")
        let selectedDirect = legacy.replacingOccurrences(of: "beszel|192.168.1.2:30333|old", with: "agent|192.168.1.3:9455|")
        let stillSelected = try decoder.decode(SavedHosts.self, from: Data(selectedDirect.utf8))
        precondition(stillSelected.needsMigration && stillSelected.active?.fingerprint == "pin")
        let onlyLegacy = #"{"hosts":[{"source":"beszel","ip":"127.0.0.1","port":"30333","secret":"old"}],"selected":"old"}"#
        let empty = try decoder.decode(SavedHosts.self, from: Data(onlyLegacy.utf8))
        precondition(empty.needsMigration && empty.hosts.isEmpty && empty.active == nil)
        let corruptAgent = #"{"hosts":[{"source":"agent","ip":"127.0.0.1"}]}"#
        precondition((try? decoder.decode(SavedHosts.self, from: Data(corruptAgent.utf8))) == nil)
        let unknown = #"{"hosts":[{"source":"future"}]}"#
        precondition((try? decoder.decode(SavedHosts.self, from: Data(unknown.utf8))) == nil)
        print("Saved host migration tests passed")
    }
}
