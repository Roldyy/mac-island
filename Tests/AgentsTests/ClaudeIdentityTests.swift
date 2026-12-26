import Foundation
import Testing
@testable import AgentsFeature

/// The name of the signed-in Claude account, as the limits card shows it.
@Suite struct ClaudeIdentityTests {
    private func parse(_ account: String) -> ClaudeIdentity? {
        ClaudeIdentity.parse(Data(#"{"oauthAccount":{\#(account)}}"#.utf8))
    }

    @Test func theFullNameAndTheAddressAreShown() {
        let identity = parse(#""fullName":"Ada Lovelace","displayName":"Ada","emailAddress":"ada@example.com","organizationName":"Engines""#)
        #expect(identity?.label == "Ada Lovelace · ada@example.com")
        #expect(identity?.organization == "Engines")
    }

    @Test func aMissingPartIsLeftOut() {
        #expect(parse(#""displayName":"Ada""#)?.label == "Ada")
        #expect(parse(#""fullName":" ","emailAddress":"ada@example.com""#)?.label == "ada@example.com")
    }

    @Test func noAccountMeansNoLine() {
        #expect(parse(#""organizationName":"Engines""#) == nil)
        #expect(ClaudeIdentity.parse(Data("{}".utf8)) == nil)
        #expect(ClaudeIdentity.parse(Data("not json".utf8)) == nil)
    }
}
