import Foundation
import Testing
@testable import ProxyGaugeCore

@Suite("Ended accounts")
struct EndedAccountTests {
    let now = date("2026-11-14T10:00:00Z")

    enum Ending: CaseIterable, Sendable {
        case flaggedByServer, endDatePassed, endDateIsNow, markedEnded
    }

    func account(_ id: String, provider: String = "claude", usedPercent: Double, endsAt: Date? = nil) -> PoolAccount {
        PoolAccount(
            provider: provider,
            availability: .available,
            bars: [
                QuotaBar(id: "session_5h", usedPercent: usedPercent, resetsAt: date("2026-11-14T12:00:00Z"), sampledAt: now),
                QuotaBar(id: "weekly_all", usedPercent: usedPercent, resetsAt: date("2026-11-18T00:00:00Z"), sampledAt: now)
            ],
            credentialID: id,
            endsAt: endsAt
        )
    }

    var working: PoolAccount { account("working", usedPercent: 70) }

    func ended(_ ending: Ending) -> PoolAccount {
        var ended = account("ended", usedPercent: 0)
        switch ending {
        case .flaggedByServer: ended.hasEnded = true
        case .endDatePassed: ended.endsAt = now.addingTimeInterval(-60)
        case .endDateIsNow: ended.endsAt = now
        case .markedEnded: ended.availability = .ended
        }
        return ended
    }

    func snapshot(_ accounts: [PoolAccount], providers: [ProviderHeadroom] = []) -> HeadroomSnapshot {
        HeadroomSnapshot(serverID: UUID(), serverName: "Fleet", isDemo: false, generatedAt: now, source: .passiveObservations, providers: providers, poolAccounts: accounts)
    }

    func credential(_ name: String, utilization: Double) -> Credential {
        Credential(
            name: name,
            authIndex: name,
            provider: "claude",
            quota: QuotaObservation(signals: [
                "Anthropic-Ratelimit-Unified-5h-Utilization": String(utilization),
                "Anthropic-Ratelimit-Unified-5h-Reset": "2026-11-14T12:00:00Z",
                "Anthropic-Ratelimit-Unified-7d-Utilization": String(utilization),
                "Anthropic-Ratelimit-Unified-7d-Reset": "2026-11-18T00:00:00Z"
            ], observedAt: date("2026-11-14T09:30:00Z"))
        )
    }

    @Test(arguments: Ending.allCases)
    func anEndedAccountWithFullFreshBarsAddsNoHeadroom(_ ending: Ending) throws {
        #expect(HeadroomCalculator.fromPoolAccounts([ended(ending)], now: now).isEmpty)
        let headroom = try #require(HeadroomCalculator.fromPoolAccounts([working, ended(ending)], now: now).first)
        #expect(headroom.headroomPercent == 30)
        #expect(headroom.usableCredentials == 1)
        #expect(headroom.totalCredentials == 1)
    }

    @Test(arguments: Ending.allCases)
    func anEndedAccountIsLeftOutOfThePool(_ ending: Ending) throws {
        #expect(PooledCapacity.pools([ended(ending)], now: now).isEmpty)
        let pool = try #require(PooledCapacity.pools([working, ended(ending)], now: now).first)
        let session = try #require(pool.window(.session5h))
        #expect(pool.accounts == 1)
        #expect(pool.totalAccounts == 1)
        #expect(pool.usableAccounts == 1)
        #expect(session.remainingPercent == 30)
    }

    @Test func theMenuBarAndThePanelBothIgnoreAnEndedAccount() throws {
        let stale = ProviderHeadroom(provider: "claude", headroomPercent: 100, limitingBarID: "session_5h", resetsAt: nil, usableCredentials: 2, totalCredentials: 2, bars: [])
        let overview = QuotaOverview(snapshot: snapshot([working, ended(.flaggedByServer), account("codex", provider: "codex", usedPercent: 50)], providers: [stale]), isSaved: false, now: now)
        let claude = try #require(overview.pools.first { $0.provider == "claude" })
        #expect(overview.lowestHeadroom == 30)
        #expect(overview.headroom.first { $0.provider == "claude" }?.headroomPercent == 30)
        #expect(claude.totalAccounts == 1)
        #expect(claude.window(.session5h)?.remainingPercent == 30)
    }

    @Test func aProviderWhoseAccountsAllEndedLeavesNoReadingBehind() {
        let stale = ProviderHeadroom(provider: "claude", headroomPercent: 100, limitingBarID: "session_5h", resetsAt: nil, usableCredentials: 1, totalCredentials: 1, bars: [])
        let ended = snapshot([ended(.markedEnded)], providers: [stale])
        #expect(ended.headroom(at: now).isEmpty)
        #expect(ended.pools(at: now).isEmpty)
        #expect(ended.lowestHeadroom(at: now) == nil)
    }

    @Test func anAccountStopsCountingOnceItsEndDatePasses() throws {
        let endsAt = now.addingTimeInterval(600)
        let saved = snapshot([working, account("ending", usedPercent: 0, endsAt: endsAt)])
        #expect(saved.headroom(at: now).first?.headroomPercent == 100)
        #expect(saved.pools(at: now).first?.totalAccounts == 2)
        #expect(saved.headroom(at: endsAt).first?.headroomPercent == 30)
        #expect(saved.pools(at: endsAt).first?.totalAccounts == 1)
        #expect(WidgetRefreshPolicy.entryDates(for: saved, from: now).contains(endsAt))
    }

    @Test func managementCredentialsThatEndedAreMarkedEnded() throws {
        var flagged = credential("flagged", utilization: 0)
        flagged.hasEnded = true
        var expired = credential("expired", utilization: 0)
        expired.endsAt = now.addingTimeInterval(-1)
        var scheduled = credential("scheduled", utilization: 0)
        scheduled.endsAt = now.addingTimeInterval(3600)

        #expect(PoolAccount(credential: flagged, now: now).availability == .ended)
        #expect(PoolAccount(credential: expired, now: now).availability == .ended)
        #expect(PoolAccount(credential: scheduled, now: now).availability == .available)
        #expect(PoolAccount(credential: scheduled, now: now).endsAt == scheduled.endsAt)

        let credentials = [credential("working", utilization: 0.7), flagged, expired]
        let headroom = try #require(HeadroomCalculator.fromCredentials(credentials, now: now).first)
        #expect(headroom.headroomPercent == 30)
        #expect(HeadroomSnapshot.management(.demo(), credentials: credentials, now: now).pools(at: now).first?.totalAccounts == 1)
    }

    @Test func fleetCredentialsThatEndedAddNoHeadroomEvenWhenTheSummaryClaimsCapacity() throws {
        let json = #"""
        {"credentials":[
          {"label":"working","provider":"claude","state":"active","cooldowns":[],"end_state":"none","ends_at":null,
           "bars":[{"id":"session_5h","percent":70,"resets_at":"2026-11-14T12:00:00Z"}]},
          {"label":"ended","provider":"claude","state":"active","cooldowns":[],"end_state":"ended","ends_at":"2026-11-13T00:00:00Z",
           "bars":[{"id":"session_5h","percent":0,"resets_at":"2026-11-14T12:00:00Z"}]},
          {"label":"expired","provider":"claude","state":"active","cooldowns":[],"end_state":"scheduled","ends_at":"2026-11-14T09:00:00Z",
           "bars":[{"id":"session_5h","percent":0,"resets_at":"2026-11-14T12:00:00Z"}]},
          {"label":"gone","provider":"codex","state":"active","cooldowns":[],"end_state":"ended",
           "bars":[{"id":"session_5h","percent":0}]}
        ],"summary":{"codex":{"usable_credentials":1,"bars":{"session_5h":{"percent":0}}}}}
        """#
        let limits = try JSONDecoder.wire().decode(FleetLimits.self, from: Data(json.utf8))
        #expect(limits.credentials.map(\.hasEnded) == [false, true, false, true])
        #expect(limits.credentials.map(\.endsAt) == [nil, date("2026-11-13T00:00:00Z"), date("2026-11-14T09:00:00Z"), nil])

        let headroom = HeadroomCalculator.fromFleet(limits, now: now)
        #expect(headroom.map(\.provider) == ["claude"])
        #expect(headroom.first?.headroomPercent == 30)

        let snapshot = HeadroomSnapshot.clientKey(.demo(authMode: .clientKey), limits: limits, now: now)
        #expect(snapshot.pools(at: now).map(\.provider) == ["claude"])
        #expect(snapshot.pools(at: now).first?.totalAccounts == 1)
        #expect(snapshot.lowestHeadroom(at: now)?.headroomPercent == 30)
    }

    @Test func endedAccountsKeepTheirCardStatusButLeaveTheProviderBoard() throws {
        let json = #"""
        [{"label":"working","provider":"claude","state":"active","cooldowns":[],"bars":[{"id":"session_5h","percent":70}]},
         {"label":"ended","provider":"claude","state":"cooldown","end_state":"ended",
          "cooldowns":[{"scope":"credential","reason":"quota","until":"2026-11-14T11:00:00Z"}],"bars":[{"id":"session_5h","percent":0}]}]
        """#
        let credentials = try JSONDecoder.wire().decode([FleetCredential].self, from: Data(json.utf8))
        let accounts = credentials.map { AccountSummary(fleet: $0, now: now) }
        let ended = try #require(accounts.last)
        #expect(ended.hasEnded(at: now))
        #expect(ended.availability == .blocked(until: date("2026-11-14T11:00:00Z")))
        #expect(ended.block(at: now) == PoolAccount.Block(until: date("2026-11-14T11:00:00Z"), reason: .cooldown))

        let pool = try #require(PooledCapacity.pools(accounts.map(\.poolAccount), now: now).first)
        let board = ProviderOverview(pool: pool, accounts: accounts, now: now)
        #expect(board.columns.map(\.id) == [accounts[0].id])
        #expect(board.chips == [StatusChip(kind: .state(.active), count: 1)])
    }

    @Test func savedEndedAccountsStayOutOfTheSavedPanel() throws {
        let saved = AccountSummary.saved([working, ended(.markedEnded), ended(.flaggedByServer)])
        #expect(saved.map { $0.hasEnded(at: now) } == [false, true, true])
        #expect(saved[1].state == .active)
        let session = try #require(QuotaSlots.pools(provider: "claude", accounts: saved, at: now).pools.first { $0.slot.barID == "session_5h" })
        #expect(session.covered == 1)
        #expect(session.remainingPercent == 30)
    }

    @Test func savedSnapshotsKeepWhenEachAccountEnds() throws {
        let original = snapshot([account("ending", usedPercent: 10, endsAt: date("2026-11-20T00:00:00Z")), ended(.flaggedByServer), ended(.markedEnded)])
        let decoded = try JSONDecoder.wire().decode(HeadroomSnapshot.self, from: JSONEncoder.wire().encode(original))
        #expect(decoded == original)
        #expect(decoded.poolAccounts.map(\.endsAt) == [date("2026-11-20T00:00:00Z"), nil, nil])
        #expect(decoded.poolAccounts.map(\.hasEnded) == [false, true, false])
        #expect(decoded.poolAccounts.last?.availability == .ended)
    }

    @Test func poolAccountsSavedBeforeEndsWereTrackedStillLoad() throws {
        let current = try JSONEncoder.wire().encode(account("legacy", usedPercent: 10, endsAt: now))
        var legacy = try #require(try JSONSerialization.jsonObject(with: current) as? [String: Any])
        legacy["endsAt"] = nil
        legacy["hasEnded"] = nil
        let decoded = try JSONDecoder.wire().decode(PoolAccount.self, from: JSONSerialization.data(withJSONObject: legacy))
        #expect(decoded == account("legacy", usedPercent: 10))
        #expect(!decoded.hasEnded(at: now))
    }
}
