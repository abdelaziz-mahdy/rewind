/// Synthetic EE.log content for the Warframe tests.
///
/// Line SHAPES match a real log (channels, levels, message prefixes); every
/// name and id is made up. Never paste a real log in here: real logs carry
/// the player's name and squadmates' account ids, and this repo is public.
library;

const fixturePlayer = 'TestTenno';
const fixtureOwnId = '0123456789abcdef01234567';
const fixtureSquadId = 'fedcba9876543210fedcba98';

/// The opening of a launch: header lines up to and including login.
String eeLogHeader(
        {String local = 'Sun Nov 29 14:25:55 2026',
        String utc = 'Sun Nov 29 18:25:55 2026'}) =>
    '''
0.475 Sys [Diag]: Process Command-line: -windowMode:2 -cluster:public -language:en
0.475 Sys [Diag]: Build Label: 2026.10.28.09.54 Retail Windows x64 [Stripped]
0.484 Sys [Diag]: Current time: $local [UTC: $utc]
0.484 Sys [Diag]: Current directory: Z:\\Games\\Warframe\\Tools
8.595 Game [Info]: ServerFramework:OpenLevel - /Lotus/Levels/Proc/PlayerShip/AeAg.lp
16.938 Sys [Info]: Logged in $fixturePlayer
18.319 Script [Info]: Background.lua: EliteAlertMission at SolNode130 (Mercury - Lares)
''';

/// A Dojo visit with a Mastery Rank test inside it (logs "Mission
/// Succeeded" but is not a mission), then the ship.
const masteryTestBlock = '''
89.412 Game [Info]: FrameworkCmd::OpenLevel - /Lotus/Levels/Tenno/DojoTwo.level
92.627 Sys [Info]: Loading game rules: LotusRankUpGameRules
93.370 Game [Info]: OnStateStarted, mission type=MT_MASTERY
168.936 Script [Info]: EndOfMatch.lua: Mission Succeeded
168.936 Script [Info]: EndOfMatch.lua: EndOfMatch.lua: GiveMissionRewards. success=true
171.943 Net [Info]: Set squad mission:
171.943 Game [Info]: FrameworkCmd::OpenLevel - /Lotus/Levels/Proc/PlayerShip
''';

/// A junction: non-SolNode name, friendly title line, success.
const junctionBlock = '''
219.299 Net [Info]: Set squad mission: {"difficulty":0.25,"name":"EarthToVenusJunction"}
224.201 Script [Info]: ThemedSquadOverlay.lua: Mission name: VENUS JUNCTION (Earth)
224.201 Script [Info]: ThemedSquadOverlay.lua: Host loading {"difficulty":0.25,"name":"EarthToVenusJunction"} with MissionInfo:
224.202 Script [Info]: ThemedSquadOverlay.lua: Lobby::Host_StartMatch: launching level for EarthToVenusJunction (/Lotus/Levels/Proc/Hub/TennoJunctionProcLevel)
224.202 Game [Info]: FrameworkCmd::OpenLevel - /Lotus/Levels/Proc/Hub/TennoJunctionProcLevel
226.919 Sys [Info]: Loading game rules: LotusGameRules
227.908 Game [Info]: OnStateStarted, mission type=MT_JUNCTION
293.774 Script [Info]: EndOfMatch.lua: Mission Succeeded
293.774 Script [Info]: EndOfMatch.lua: EndOfMatch.lua: GiveMissionRewards. success=true
298.814 Game [Info]: FrameworkCmd::OpenLevel - /Lotus/Levels/Proc/PlayerShip
''';

/// A void fissure defense with waves, a rotation reward, extraction and
/// relic picks for the player AND a squadmate.
const fissureBlock = '''
400.000 Net [Info]: Set squad mission: {"difficulty":0.5,"voidTier":"VoidT2","name":"SolNode23_ActiveMission"}
401.000 Script [Info]: ThemedSquadOverlay.lua: Mission name: Cytherean (Venus) - Neo Fissure
401.500 Script [Info]: ThemedSquadOverlay.lua: Lobby::Host_StartMatch: launching level for SolNode23 (/Lotus/Levels/Proc/Corpus/CorpusShipDefense)
401.500 Game [Info]: FrameworkCmd::OpenLevel - /Lotus/Levels/Proc/Corpus/CorpusShipDefense
405.000 Game [Info]: OnStateStarted, mission type=MT_DEFENSE
410.000 Script [Info]: WaveDefend.lua: Starting wave 1
450.000 Script [Info]: WaveDefend.lua: Starting wave 2
490.000 Script [Info]: Created /Lotus/Interface/DefenseReward.swf
520.000 Script [Info]: ExtractionTimer.lua: EOM: All players extracting
521.000 Script [Info]: EndOfMatch.lua: Mission Succeeded
522.000 Script [Info]: VoidProjections: OpenVoidProjectionRewardScreen
523.000 Script [Info]: VoidProjections: $fixtureOwnId gets reward /Lotus/StoreItems/Types/Recipes/WarframeRecipes/TestPrimeChassisBlueprint
523.100 Script [Info]: VoidProjections: $fixtureSquadId gets reward /Lotus/StoreItems/Types/Items/MiscItems/OrokinCell
525.000 Script [Info]: EndOfMatch.lua: EndOfMatch.lua: GiveMissionRewards. success=true
530.000 Game [Info]: FrameworkCmd::OpenLevel - /Lotus/Levels/Proc/PlayerShip
''';

/// A multi-line trade confirmation (continuation lines carry no header),
/// accepted, then an aborted mission.
const tradeAndAbortBlock = '''
600.000 Script [Info]: Dialog.lua: Dialog::CreateOkCancel(description=Are you sure you want to accept this trade? You are offering
Forma Blueprint x 2
and will receive from TestTrader\uE000 the following:
Platinum x 45
, title= leftItem=/Menu/Confirm_Item_Ok, rightItem=/Menu/Confirm_Item_Cancel)
601.000 Script [Info]: Dialog.lua: Dialog::SendResult(4)
700.000 Net [Info]: Set squad mission: {"difficulty":0.3,"name":"SolNode30"}
701.000 Game [Info]: FrameworkCmd::OpenLevel - /Lotus/Levels/Proc/Grineer/GrineerForestExterminate
705.000 Script [Info]: TopMenu.lua: Abort: mission ended by user
706.000 Game [Info]: FrameworkCmd::OpenLevel - /Lotus/Levels/Proc/PlayerShip
''';

/// Hosting a squad: no `Set squad mission` line. The node comes from
/// `Host loading {json}` (followed by multi-line MissionInfo) and
/// Host_StartMatch. World-state alerts and star-chart hovers name OTHER
/// nodes and must not leak in.
const hostedSquadBlock = '''
900.000 Script [Info]: Background.lua: EliteAlertMission at SolNode72 (Pluto - Outer Terminus)
900.500 Script [Info]: MapRedux::NodeRollOver SolNode99 - LITH
901.000 Script [Info]: ThemedSquadOverlay.lua: Host loading {"difficulty":0.25,"name":"SolNode26"} with MissionInfo: 
missionType=MT_DEFENSE
location=SolNode26
901.100 Net [Info]: Sending LOAD_LEVEL to SquadMateOne [mission={"difficulty":0.25,"name":"SolNode26"}, hub=]
901.200 Script [Info]: ThemedSquadOverlay.lua: Lobby::Host_StartMatch: launching level for SolNode26 (/Lotus/Levels/Proc/Grineer/GrineerForestDefense)
901.200 Game [Info]: FrameworkCmd::OpenLevel - /Lotus/Levels/Proc/Grineer/GrineerForestDefense
905.000 Sys [Info]: SyncAutoPopulatedConsumables for mission MT_DEFENSE with location SolNode26
990.000 Script [Info]: EndOfMatch.lua: Mission Succeeded
990.100 Sys [Info]: MISSION_SCORE SolNode26 0x0009FD3E
995.000 Game [Info]: FrameworkCmd::OpenLevel - /Lotus/Levels/Proc/PlayerShip
''';

/// The tail of a mission whose start was never seen: only success and the
/// score line name it.
const unknownStartBlock = '''
1000.000 Script [Info]: EndOfMatch.lua: Mission Succeeded
1000.100 Sys [Info]: MISSION_SCORE SolNode128 0x00012345
1003.000 Game [Info]: FrameworkCmd::OpenLevel - /Lotus/Levels/Proc/PlayerShip
''';

/// Joining someone else's mission through public matchmaking: no
/// `Mission name:`, no Host loading/Host_StartMatch, no level line of our
/// own. Only the pick and the score name it.
const clientJoinBlock = '''
1100.000 Net [Info]: Set squad mission: {"difficulty":0.3,"name":"SolNode75"}
1105.000 Net [Info]: MatchingServiceWeb::ProcessSquadMessage received LOAD_LEVEL message mission={"difficulty":0.3,"name":"SolNode75"} teamId=255, hub: , flags: 0
1109.000 Sys [Info]: Loading game rules: LotusGameRules
1109.500 Game [Info]: OnStateStarted, mission type=MT_SABOTAGE
1110.000 Sys [Info]: client received full cache!
1111.000 Net [Info]: NAT bound for client to 192.0.2.10:4955
1180.000 Script [Info]: EndOfMatch.lua: Mission Succeeded
1180.100 Sys [Info]: MISSION_SCORE SolNode75 0x00054321
1185.000 Game [Info]: FrameworkCmd::OpenLevel - /Lotus/Levels/Proc/PlayerShip
''';

/// A Dark Sector style ClanNode id for a normal star-chart mission.
const clanNodeBlock = '''
1200.000 Net [Info]: Set squad mission: {"difficulty":0.3,"name":"ClanNode2"}
1201.000 Script [Info]: ThemedSquadOverlay.lua: Mission name: Coba (Earth)
1201.500 Game [Info]: FrameworkCmd::OpenLevel - /Lotus/Levels/Proc/Infestation/InfestedDefense
1290.000 Script [Info]: EndOfMatch.lua: Mission Succeeded
1295.000 Game [Info]: FrameworkCmd::OpenLevel - /Lotus/Levels/Proc/PlayerShip
''';

/// A real Defense run's shape (2026-11-29): waves logged as "Defense wave:
/// N", THREE reward screens (after waves 3, 6 and 9; one `Created
/// .../DefenseReward.swf` each, while `HudVis 1` also fires on every HUD
/// re-show), and no wave line for the final wave before success. Squadmate names in
/// the original transmissions are not reproduced.
const realDefenseBlock = '''
1198.000 Net [Info]: Set squad mission: {"difficulty":0.25,"name":"SolNode26"}
1198.500 Game [Info]: FrameworkCmd::OpenLevel - /Lotus/Levels/Proc/Grineer/GrineerForestDefense
1198.814 Script [Info]: WaveDefend.lua: Defense: Starting defense waves
1204.851 Script [Info]: WaveDefend.lua: Defense wave: 1
1266.740 Script [Info]: WaveDefend.lua: Defense wave: 2
1334.885 Script [Info]: WaveDefend.lua: Defense wave: 3
1410.953 Sys [Info]: TRANSMISSION: Received Transmission: /Lotus/Sounds/Lotus/CorpusOutpost/Defense/LotusDefenseGameContinuePromptTrans
1410.955 Script [Info]: Created /Lotus/Interface/DefenseReward.swf
1410.960 Script [Info]: DefenseReward.lua: DBG: HudVis 1
1411.000 Sys [Error]: SetCallbacks on unknown clip: 'Rewards.Element.Btn'
1425.969 Script [Info]: DefenseReward.lua: DefenseReward::TransitionOut
1427.319 Script [Info]: DefenseReward.lua: ScopeDebug: Show from DefenseReward
1427.319 Script [Info]: DefenseReward.lua: DBG: HudVis 1
1432.163 Script [Info]: WaveDefend.lua: Defense wave: 4
1503.000 Script [Info]: WaveDefend.lua: Defense wave: 5
1569.449 Script [Info]: WaveDefend.lua: Defense wave: 6
1651.704 Script [Info]: DefenseReward.lua: DBG: HudVis 1
1651.715 Sys [Info]: Created /Lotus/Interface/DefenseReward.swf
1658.014 Script [Info]: DefenseReward.lua: DefenseReward::TransitionOut
1659.359 Script [Info]: DefenseReward.lua: DBG: HudVis 1
1821.000 Script [Info]: WaveDefend.lua: Defense wave: 9
1911.880 Script [Info]: DefenseReward.lua: DBG: HudVis 1
1911.891 Sys [Info]: Created /Lotus/Interface/DefenseReward.swf
1916.200 Script [Info]: DefenseReward.lua: DefenseReward::TransitionOut
1916.279 Script [Info]: EndOfMatch.lua: Mission Succeeded
1916.279 Script [Info]: EndOfMatch.lua: EndOfMatch.lua: GiveMissionRewards. success=true
1920.000 Sys [Info]: EOM missionLocationUnlocked=1
1925.000 Game [Info]: FrameworkCmd::OpenLevel - /Lotus/Levels/Proc/PlayerShip
''';

/// Entering Fortuna (seen live): the hub logs a pick and a mission name
/// like a mission would.
const fortunaHubBlock = '''
1300.000 Net [Info]: Set squad mission: {"difficulty":0,"name":"SolarisUnitedHub1_HUB"}
1301.000 Script [Info]: ThemedSquadOverlay.lua: Mission name: Fortuna (Venus)
1301.500 Game [Info]: FrameworkCmd::OpenLevel - /Lotus/Levels/Venus/SolarisUnitedHub
1400.000 Game [Info]: FrameworkCmd::OpenLevel - /Lotus/Levels/Proc/PlayerShip
''';

/// An invasion (seen live): the node carries an `_Invasion<Side>` suffix.
const invasionBlock = '''
1500.000 Net [Info]: Set squad mission: {"difficulty":0.3,"name":"SolNode104_InvasionDefender"}
1501.000 Script [Info]: ThemedSquadOverlay.lua: Mission name: Fossa (Venus) - INVASION (Corpus)
1501.500 Game [Info]: FrameworkCmd::OpenLevel - /Lotus/Levels/Proc/Corpus/CorpusOutpostInvasion
1590.000 Script [Info]: EndOfMatch.lua: Mission Succeeded
1595.000 Game [Info]: FrameworkCmd::OpenLevel - /Lotus/Levels/Proc/PlayerShip
''';

/// Entering Cetus (seen live): NO json pick, an empty `Set squad mission`
/// after the launch, and a consumables line typed MT_PVP. Follows an
/// invasion, whose pick must not leak in.
const cetusHubBlock = '''
1600.000 Script [Info]: ThemedSquadOverlay.lua: Mission name: Cetus (Earth)
1600.100 Script [Info]: ThemedSquadOverlay.lua: Lobby::Host_StartMatch: launching level for CetusHub4_HUB (/Lotus/Levels/Proc/CivilianHubs/OstronTown)
1600.200 Net [Info]: MatchingServiceWeb::OnSquadSendLoadMission - sending LOAD_LEVEL to squad. Team id=255, from lobby=1, to all players=1, hub: CetusHub4_HUB
1600.300 Game [Info]: FrameworkCmd::OpenLevel - /Lotus/Levels/Proc/CivilianHubs/OstronTown
1602.000 Game [Info]: Init town game rules - hub level name: CetusHub4_HUB
1602.100 Net [Info]: Set squad mission: 
1602.200 Script [Info]: Hub.lua: Location CetusHub4
1603.000 Sys [Info]: SyncAutoPopulatedConsumables for mission MT_PVP with location CetusHub4
1700.000 Game [Info]: FrameworkCmd::OpenLevel - /Lotus/Levels/Proc/PlayerShip
''';

/// Joining another player's mission from inside a hub (seen live): no
/// pick, no host lines; the name line comes BEFORE the json, which only
/// arrives in a received LOAD_LEVEL. The host's address is a doc IP.
const clientFromHubBlock = '''
8006.502 Script [Info]: ThemedSquadOverlay.lua: Mission name: Proteus (Neptune) - Nightmare
8006.806 Net [Info]: MatchingServiceWeb::ProcessSquadMessage received LOAD_LEVEL message mission={"difficulty":1,"name":"SolNode17_Nightmare"} teamId=255, hub: , flags: 0
8006.807 Game [Info]: HandleSquadMessage from 192.0.2.20:4990 LOAD_LEVEL (host: 0)
8010.000 Game [Info]: FrameworkCmd::OpenLevel - /Lotus/Levels/Proc/Corpus/CorpusShipSpy
8100.000 Script [Info]: EndOfMatch.lua: Mission Succeeded
8105.000 Game [Info]: FrameworkCmd::OpenLevel - /Lotus/Levels/Proc/PlayerShip
''';

/// A client drops out of a joined mission and rejoins it (seen live): the
/// first attempt never gets a verdict, the rejoin does.
const clientRejoinBlock = '''
3000.000 Script [Info]: ThemedSquadOverlay.lua: LoadLevelMsg received. Client joining mission in-progress: {"difficulty":0.35,"name":"SolNode75"}
3005.000 Game [Info]: OnStateStarted, mission type=MT_SABOTAGE
3250.000 Script [Info]: ThemedSquadOverlay.lua: LoadLevelMsg received. Client joining mission in-progress: {"difficulty":0.35,"name":"SolNode75"}
3255.000 Game [Info]: OnStateStarted, mission type=MT_SABOTAGE
4000.000 Script [Info]: EndOfMatch.lua: Mission Succeeded
4005.000 Game [Info]: FrameworkCmd::OpenLevel - /Lotus/Levels/Proc/PlayerShip
''';

const shutdownBlock = '''
800.000 Sys [Info]: Main Shutdown Complete.
''';

String fullFixtureLog() =>
    eeLogHeader() +
    masteryTestBlock +
    junctionBlock +
    fissureBlock +
    tradeAndAbortBlock +
    shutdownBlock;
