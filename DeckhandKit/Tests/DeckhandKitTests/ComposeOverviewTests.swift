import Testing
@testable import DeckhandKit

@Suite struct ComposeOverviewTests {
    @Test func readsServicesImagesAndPorts() {
        let yaml = """
        version: "3.8"
        services:
          immich-server:
            image: ghcr.io/immich-app/immich-server:release # pinned
            ports:
              - "2283:2283"
              - 8080:80
            environment:
              - A=1
          redis:
            image: 'redis:7'
          builder:
            build: .
        volumes:
          data:
        """
        let overview = ComposeOverview(yaml: yaml)
        #expect(overview.services.map(\.name) == ["immich-server", "redis", "builder"])
        #expect(overview.services[0].image == "ghcr.io/immich-app/immich-server:release")
        #expect(overview.services[0].ports == ["2283:2283", "8080:80"])
        #expect(overview.services[1].image == "redis:7")
        #expect(overview.services[2].image == nil)
    }

    @Test func handlesFourSpaceIndentAndEmpty() {
        #expect(ComposeOverview(yaml: "services:\n    web:\n        image: nginx\n").services == [.init(name: "web", image: "nginx")])
        #expect(ComposeOverview(yaml: "").services.isEmpty)
        #expect(ComposeOverview(yaml: "not: yaml: at all").services.isEmpty)
    }

    @Test func parsesEnvFiles() {
        let env = EnvFile("# comment\nA=1\n\nexport B = \"two words\"\nC='x=y'\nnot a var\n")
        #expect(env.variables.map(\.key) == ["A", "B", "C"])
        #expect(env.variables.map(\.value) == ["1", "two words", "x=y"])
    }
}
