import Testing
@testable import MacTV

@Suite struct VoiceAssistantTests {
    @Test func parsesFrenchCommandsAndNormalizesAccents() {
        #expect(VoiceCommandParser.parse("Ouvre YouTube") == .open("youtube"))
        #expect(VoiceCommandParser.parse("Recherche Fitness Blender") == .search("fitness blender"))
        #expect(VoiceCommandParser.parse("Augmente le volume") == .volume(6))
        #expect(VoiceCommandParser.parse("Baisse le son") == .volume(-6))
        #expect(VoiceCommandParser.parse("Retour à l’accueil") == .home)
    }

    @Test func ignoresEmptyAndUnsupportedPhrases() {
        #expect(VoiceCommandParser.parse("   ") == nil)
        #expect(VoiceCommandParser.parse("tell me a joke") == nil)
        #expect(VoiceCommandParser.parse("ouvre") == nil)
    }
}
