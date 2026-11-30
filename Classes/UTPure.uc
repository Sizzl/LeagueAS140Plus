class UTPure extends Mutator config(InstaGibPlus);
// Description="Main IG+ mutator needed for everything else"

var ModifyLoginHandler NextMLH;			// Link list of handlers

// Nice variables.
var float zzTeamChangeTime;			// This would be to Prevent Team Change Spamming
var bool zzbWarmupPlayers;			// Do we have any players warming up?
var bool IGPlus_bDetSummariesDone;	// the [DET-SUMMARY] lines of this match are written
var DeathMatchPlus zzDMP;			// A place to store the Game Object.
var string BADminText;				// Text to give players that want admin commands without being admin.
var bool bDidEndWarn;				// True if screenshot warning has been sent to players.
var bool bDidShot;
var float EndWarnDelay;

var name zzDefaultWeapons[8];

// Auto Pause Handler
var PureAutoPause zzAutoPauser;

//Add the maplist where kickers will work using normal network
var bool bExludeKickers;

var bbPlayerReplicationInfo SkinIndexToPRIMap[64];

var IGPlus_GameEventChain GameEventChain;
var StringUtils StringUtils;
var Info VersionInfo;

var Object SettingsHelper;
var ServerSettings Settings;

var UTPlusDummy CompDummies;

var IGPlus_WeaponImplementation WImp;
var bool bWImpSearched;

var bool bCompensationIsActive;
// Fire order inside one tick: the players whose rifle or sniper shot waits
// for the end of this tick's packets (bbPlayer.IGPlus_QueueShot).
var bbPlayer IGPlus_ShotQueue[32];
var int IGPlus_ShotQueueNum;
var bool IGPlus_bShotFlush;
// The engine tells us when a tick's packets are read (bbPlayer.CheckClientError,
// 469 servers). Without that, shots are traced as they arrive.
var bool IGPlus_bShotOrderReady;
// Tick Interpolation: every server tick has a number. A player's snapshots
// and the updates sent to the clients carry it.
var int IGPlus_GlobalTick;
const IGPLUS_FIRE_ORDER_MARGIN = 0.002; // shots fired closer together than this keep the order they arrived in

var ST_ProjectileDummy ProjDummies;
// The engine spawns a DemoRecSpectator for every server demo and never
// destroys it. A leftover one still gets every broadcast and writes it into
// the next demo on the same map, so the kill feed and chat showed once per
// demo recorded so far. Tick keeps only the newest.
var DemoRecSpectator IGPlus_DemoRecSpec;
var class<LocalMessage> IGPlus_DemoLastMsg;	// last IGPlus_DemoGlobalMessage, to send it once
var int IGPlus_DemoLastSw;
var PlayerReplicationInfo IGPlus_DemoLastPRI1, IGPlus_DemoLastPRI2;
var float IGPlus_DemoLastTime;
var ST_MoverDummy MoverDummies;

replication
{
	unreliable if (Role == ROLE_Authority)
		bExludeKickers,
		zzAutoPauser;
}

function PreBeginPlay()
{
	zzDMP = DeathMatchPlus(Level.Game);
	if (zzDMP == None)
		return;

	GameEventChain = new(none) class'IGPlus_GameEventChain';
	GameEventChain.Play(Level.TimeSeconds);
	StringUtils = class'StringUtils'.static.Instance();

	// toggle first blood so it doesn't get triggered during warmup
	zzDMP.bFirstBlood = True;

 	if (zzDMP.HUDType == Class'ChallengeDominationHUD')
		zzDMP.HUDType = Class'PureDOMHUD';
	else if (zzDMP.HUDType == Class'ChallengeCTFHUD')
		zzDMP.HUDType = Class'PureCTFHUD';
	else if (zzDMP.HUDType == Class'AssaultHUD')
		zzDMP.HUDType = Class'PureAssaultHUD';
	else if (zzDMP.HUDType == Class'ChallengeTeamHUD')
		zzDMP.HUDType = Class'PureTDMHUD';
	else if (zzDMP.HUDType == Class'ChallengeHUD')
		zzDMP.HUDType = Class'PureDMHUD';
}

function PrintVersionInfo() {
	local string LongStr;
	LongStr = VersionInfo.GetPropertyText("PackageBaseName")@VersionInfo.GetPropertyText("PackageVersion");

	if (Len(LongStr) > 20) {
		xxLog("#"$StringUtils.CenteredString(VersionInfo.GetPropertyText("PackageBaseName"), 29, " ")$"#");
		LongStr = VersionInfo.GetPropertyText("PackageVersion");
	}

	xxLog("#"$StringUtils.CenteredString(LongStr, 29, " ")$"#");
}

function IGPlus_WeaponImplementation GetWeaponImpl() {
	if (bWImpSearched)
		return WImp;

	foreach AllActors(class'IGPlus_WeaponImplementation', WImp)
		break;

	bWImpSearched = true;
	
	return WImp;
}

// The ini section this match's weapon settings come from, "" without a
// weapon mutator.
function string IGPlus_WeaponSettingsName() {
	local IGPlus_WeaponImplementation W;

	W = GetWeaponImpl();
	if (W == none || W.WeaponSettings == none)
		return "";
	return string(W.WeaponSettings.Name);
}

// What the players get as their damage number mode. NextIG shows none,
// whatever the server setting says: every hit there is a kill.
function int IGPlus_DamageNumberMode() {
	if (IGPlus_WeaponSettingsMode() == 1)
		return 0;
	return int(Settings.ShowDamageNumberMode);
}

// Which weapon mutator runs, for the menu's Weapon tab: 0 every weapon
// (ST_Mutator or none), 1 NextIG, 2 NextSA, 3 NextSDOM.
function byte IGPlus_WeaponSettingsMode() {
	local Mutator M;

	for (M = Level.Game.BaseMutator; M != none; M = M.NextMutator) {
		if (NextIG(M) != none)
			return 1;
		if (NextSA(M) != none)
			return 2;
		if (NextSDOM(M) != none)
			return 3;
	}
	return 0;
}

function string GetAllOptions() {
	local string O;
	local int Pos;

	O = Level.GetLocalURL();
	Pos = InStr(O, "?");
	if (Pos < 0)
		return "";
	return Mid(O, Pos);
}

function InitializeSettings() {
	local string SettingsName;

	SettingsName = Level.Game.ParseOption(GetAllOptions(), "IGPlusSettings");
	if (SettingsName == "")
		SettingsName = "ServerSettings";

	xxLog("SettingsName="$SettingsName);

	SettingsHelper = new(none, 'InstaGibPlus') class'Object';
	Settings = new(SettingsHelper, StringUtils.StringToName(SettingsName)) class'ServerSettings';
	Settings.SaveConfig();
}

function PostBeginPlay()
{
	local int i;
	local class<ModifyLoginHandler> MLHClass;
	local ModifyLoginHandler        MLH;
	local int	ppCnt;
	local string	ServPacks, curMLHPack, sTag, fullpack;
	local int XC_Version;
	local string MapName;
	local class<Info> VersionInfoClass;
	local IGPlus_WeaponImplementation WImpEarly;
	local IGPlus_HitFeedback MutHitFeedback;

	Super.PostBeginPlay();

	// Server time for server demos (bbPlayer playback history).
	if (Level.NetMode == NM_DedicatedServer || Level.NetMode == NM_ListenServer)
		Spawn(class'IGPlus_DemoClock');

	InitializeSettings();
	// The weapon settings may have loaded before ours (ST_Mutator.PreBeginPlay):
	// the locks of Tick Interpolation need ours (WeaponSettingsRepl.IGPlus_ApplyTickInterpLocks).
	// Not GetWeaponImpl, which would remember a weapon implementation not spawned yet.
	foreach AllActors(class'IGPlus_WeaponImplementation', WImpEarly)
		if (WImpEarly.WeaponSettings != None && WImpEarly.WSettingsRepl != None)
			WImpEarly.WSettingsRepl.InitFromWeaponSettings(WImpEarly.WeaponSettings);

	VersionInfoClass =class<Info>(DynamicLoadObject(class'StringUtils'.static.GetPackage()$".VersionInfo", class'class', true));
	VersionInfo = Spawn(VersionInfoClass);

	xxLog("");
	xxLog("###############################");
	PrintVersionInfo();
	if (zzDMP == None)
	{
		xxLog("#          ERROR!             #");
		xxLog("#    Game is not based on     #");
		xxLog("#      DeathMatchPlus!        #");
		xxLog("###############################");
		Settings.bUTPureEnabled = False;
		Disable('Tick');
		return;
	}
	else
	{
		xxLog("###############################");
	}
	xxLog("#");

	if (Settings.AdvertiseMsg == 0)
		sTag = "[CSHP]";
	else if (Settings.AdvertiseMsg == 1)
		sTag = "[IG+]";
	else
		sTag = "[PWND]";

	// Setup name advertising
	if ( (Settings.Advertise>0)  && (Level != None && Level.NetMode != NM_Standalone) && (zzDMP.GameReplicationInfo != None && instr(zzDMP.GameReplicationInfo.ServerName,sTag)==-1) )
	{
		if (Settings.Advertise==1)
			zzDMP.GameReplicationInfo.ServerName = sTag@zzDMP.GameReplicationInfo.ServerName;
		else if (Settings.Advertise==2)
			zzDMP.GameReplicationInfo.ServerName = zzDMP.GameReplicationInfo.ServerName@sTag;
	}

	for (i = 0; Settings.PlayerPacks[i] != ""; i++);
	ppCnt = i;

	XC_Version = int(ConsoleCommand("get ini:engine.engine.gameengine XC_Version"));

	if ( XC_Version >= 11 )
	{
		ServPacks = Caps(ConsoleCommand("get xc_engine.xc_gameengine serverpackages"));
	}
	else
	{
		ServPacks = Caps(ConsoleCommand("get engine.gameengine serverpackages"));
	}
	// Create the ModifyLoginHandler chain list
	for (i = 0; Settings.PlayerPacks[i] != ""; i++)
	{

		// Verify that the PlayerPack Package is in ServerPackages
		curMLHPack = Settings.PlayerPacks[i]$"H"$VersionInfo.GetPropertyText("PackageVersion");
		fullpack = curMLHPack$"."$Settings.PlayerPacks[i]$"LoginHandler";
		if (Instr(CAPS(ServPacks), Caps(Chr(34)$curMLHPack$Chr(34))) != -1)
		{
			MLHClass = class<ModifyLoginHandler>(DynamicLoadObject(fullpack, class'Class'));
			if (MLHClass != None)
			{
				MLH = Spawn(MLHClass, self);
				if (MLH != None && MLH.CanAdd(ServPacks, ppCnt))
				{
					xxLog(" "$MLH.LogLine);
					if (NextMLH == None)
					{
						NextMLH = MLH;
						MLH.NextMLH = None;
					}
					else
						NextMLH.Add(MLH);
				}
			}
			else
				xxLog("Unable to load PlayerPack '"$fullpack$"' (File not found ?)");
		}
		else
			xxLog("You need to add 'ServerPackages="$curMLHPack$"' for PlayerPack["$i$"] to load");
	}
	zzDMP.RegisterMessageMutator(self);
	xxLog("#");
	xxLog("# Protection is Active!");
	xxLog("#");
	xxLog("###############################");

	// Tell each ModifyLoginHandler They've been accepted
	for (MLH = NextMLH; MLH != None; MLH = MLH.NextMLH)
		MLH.Accepted();

	//Log("bAutoPause:"@bAutoPause@"bTeamGame:"@zzDMP.bTeamGame@"bTournament:"@zzDMP.bTournament);
	if (Settings.bAutoPause && zzDMP.bTeamGame && zzDMP.bTournament) {
		zzAutoPauser = Spawn(Class'PureAutoPause');
		zzAutoPauser.Settings = Settings;
		zzAutoPauser.Initialize();
	}

	if (Settings.bUseClickboard)
		SetupClickBoard();

	if (Settings.ImprovedHUD == 2 && zzDMP.bTeamGame)
		xxReplaceTeamInfo();						// Do really nasty replacement of TeamInfo with Pures own.

	if (Settings.bDelayedPickupSpawn)
		Spawn(Class'PureDPS');

	Spawn(class'NN_SpawnNotify');
	Spawn(class'IGPlus_UnlagPause');
	Spawn(class'IGPlus_CarcassSpawnNotify').bEnableCarcassCollision = Settings.bEnableCarcassCollision;
	if (Settings.HitFeedbackMode != HFM_Disabled) {
		MutHitFeedback = Spawn(class'IGPlus_HitFeedback');
		MutHitFeedback.bCheckVisibility = (Settings.HitFeedbackMode == HFM_VisibleOnly);
	}

	if (Settings.NNAnnouncer)
		Spawn(class'NNAnnouncerSA');

// Necessary functions to let the "bExludeKickers" list work
/////////////////////////////////////////////////////////////////////////
	if(GetCurrentMapName(MapName))
		if(IsMapExcluded(MapName))
			bExludeKickers = true;
/////////////////////////////////////////////////////////////////////////
	SaveConfig();

	ReplaceKickers();
	ReplaceSwJumpPads();
	RegisterMovers();
}

function RegisterMovers() {
	local Mover M;
	local ST_MoverDummy MD;

	foreach AllActors(class'Mover', M) {
		MD = Spawn(class'ST_MoverDummy');
		MD.Actual = M;
		MD.Next = MoverDummies;
		MoverDummies = MD;
	}
}

function ReplaceKickers() {
	local Kicker K;
	local vector L;
	local NN_Kicker NK;
	local AttachMover AM;

	foreach AllActors(class'Kicker', K) {
		if (K.Class.Name != 'Kicker')
			continue;

		L.X = int(K.Location.X);
		L.Y = int(K.Location.Y);
		L.Z = int(K.Location.Z);
		K.SetLocation(L);

		NK = Spawn(class'NN_Kicker', Self, , K.Location, K.Rotation);
		NK.SetCollisionSize(K.CollisionRadius, K.CollisionHeight);
		NK.Tag = K.Tag;
		NK.Event = K.Event;
		NK.KickVelocity = K.KickVelocity;
		NK.KickedClasses = K.KickedClasses;
		NK.bKillVelocity = K.bKillVelocity;
		NK.bRandomize = K.bRandomize;

		if(NK.Tag != '')
			foreach AllActors(class'AttachMover', AM)
				if (AM.AttachTag == NK.Tag) {
					NK.SetBase(AM);
					break;
				}

		K.SetCollision(false, false, false);
	}
}

function ReplaceSwJumpPads() {
	local Teleporter T;
	local vector L;

	foreach AllActors(class'Teleporter', T) {
		if (T.Class.Name != 'swJumpPad')
			continue;

		L.X = int(T.Location.X);
		L.Y = int(T.Location.Y);
		L.Z = int(T.Location.Z);
		T.SetLocation(L);
	}
}

// Necessary functions to let the "bExludeKickers" list work
/////////////////////////////////////////////////////////////////////////
function bool GetCurrentMapName (out string MapName)
{
	local int i;

	MapName=string(self);
	i=InStr(MapName,".");
	if ( i != -1 )
	{
		MapName=Left(MapName,i);
		return True;
	}
	return False;
}

function bool IsMapExcluded (string MapName)
{
    local int index;

	while (index < Settings.ExcludeMapsForKickers.Length) {
        if ((Left(Settings.ExcludeMapsForKickers[index], Len(MapName)) ~= MapName))
            return true;
        ++index;
	}
	return false;
}

/////////////////////////////////////////////////////////////////////////

function SetupClickBoard()
{
	local PureClickBoard PCB;

	foreach AllActors(class'PureClickBoard', PCB)
		return;

	PCB = Level.Spawn(Class'PureClickBoard');
	Log("Clickboard loaded!", 'UTPure');
	if (PCB != None)
	{
		Log("Clickboard is not none!", 'UTPure');
		PCB.NextMutator = Level.Game.BaseMutator;
		Level.Game.BaseMutator = PCB;
	}
}

function xxReplaceTeamInfo()
{
	local TeamGamePlus zzTGP;
	local int zzi;

	zzTGP = TeamGamePlus(zzDMP);
	if (zzTGP == None)
		return;

	// Copied directly from TeamGamePlus.PostBeginPlay.
	for (zzi = 0; zzi < 4; zzi++)
	{
		if (zzTGP.Teams[zzi] != None)		// Remove old and replace with Pures
			zzTGP.Teams[zzi].Destroy();
		zzTGP.Teams[zzi] = Spawn(class'PureTeamInfo');
		zzTGP.Teams[zzi].Size = 0;
		zzTGP.Teams[zzi].Score = 0;
		zzTGP.Teams[zzi].TeamName = zzTGP.TeamColor[zzi];
		zzTGP.Teams[zzi].TeamIndex = zzi;
		TournamentGameReplicationInfo(zzTGP.GameReplicationInfo).Teams[zzi] = zzTGP.Teams[zzi];
	}
}

// TICK!!! And it's not the bug kind. Sorta :/
function bool IGPlus_QueueShooter(bbPlayer P) {
	if (IGPlus_bShotFlush || IGPlus_ShotQueueNum >= arraycount(IGPlus_ShotQueue))
		return false;
	IGPlus_ShotQueue[IGPlus_ShotQueueNum++] = P;
	return true;
}

// Adaptive Buffering: every player's kept moves that are due run now, before
// the tick's shots (bbPlayer.CheckClientError). The others are marked, so
// their own turn does not run them again.
function IGPlus_ABPlayoutAll(bbPlayer First) {
	local Pawn P, Next;
	local bbPlayer BP;

	for (P = Level.PawnList; P != None; P = Next) {
		Next = P.nextPawn;
		BP = bbPlayer(P);
		if (BP == None || BP.bDeleteMe)
			continue;
		if (BP != First)
			BP.IGPlus_bABPlayoutRan = true;
		BP.IGPlus_ABPlayout();
	}
}

// Run the shots that waited, the one fired first first. Two shots that
// arrive in the same tick used to run in the order their packets were read,
// so the later click could win. A shooter killed by an earlier shot of the
// batch loses his own (bbPlayer.IGPlus_RunPendingShot).
function IGPlus_FlushShots() {
	local int i, j, Num;
	local bbPlayer P;
	local int Arrived[32];
	local int k;
	local string S;

	if (IGPlus_ShotQueueNum == 0 || IGPlus_bShotFlush)
		return;
	IGPlus_bShotFlush = true;
	Num = IGPlus_ShotQueueNum;
	if (Num > 1) {
		for (i = 0; i < Num; i++)
			Arrived[i] = i;
		// Insertion sort: a shot moves ahead of the one before it only when
		// it was fired earlier by more than the margin.
		for (i = 1; i < Num; i++) {
			j = i;
			while (j > 0 && IGPlus_ShotQueue[j] != None && IGPlus_ShotQueue[j - 1] != None
				&& class'bbPlayer'.static.IGPlus_ShotRunsFirst(IGPlus_ShotQueue[j].IGPlus_PendShotAgo,
					IGPlus_ShotQueue[j - 1].IGPlus_PendShotAgo, IGPLUS_FIRE_ORDER_MARGIN * Level.TimeDilation)) {
				P = IGPlus_ShotQueue[j];
				IGPlus_ShotQueue[j] = IGPlus_ShotQueue[j - 1];
				IGPlus_ShotQueue[j - 1] = P;
				k = Arrived[j];
				Arrived[j] = Arrived[j - 1];
				Arrived[j - 1] = k;
				j--;
			}
		}
		for (i = 0; i < Num; i++) {
			if (IGPlus_ShotQueue[i] == None)
				continue;
			IGPlus_ShotQueue[i].IGPlus_StatFireShared++;
			if (Arrived[i] != i)
				IGPlus_ShotQueue[i].IGPlus_StatFireMoved++;
			// One line for the tick: who fired how long ago by our reckoning,
			// in the order the shots run. arrived is the place its packet had.
			if (i < 4 && IGPlus_ShotQueue[i].PlayerReplicationInfo != None)
				S = S@IGPlus_ShotQueue[i].PlayerReplicationInfo.PlayerName
					@"agoMs="$class'bbPlayer'.static.IGPlus_Fmt1(1000.0 * IGPlus_ShotQueue[i].IGPlus_PendShotAgo / Level.TimeDilation)
					@"arrived="$(Arrived[i] + 1);
		}
		if (IGPlus_ShotQueue[0] != None)
			IGPlus_ShotQueue[0].IGPlus_EventLog("[FIRE-ORDER] tick="$IGPlus_GlobalTick@"shots="$Num@"ran:"$S);
	}
	for (i = 0; i < Num; i++) {
		P = IGPlus_ShotQueue[i];
		IGPlus_ShotQueue[i] = None;
		if (P != None && P.bDeleteMe == false)
			P.IGPlus_RunPendingShot();
	}
	IGPlus_ShotQueueNum = 0;
	IGPlus_bShotFlush = false;
}

event Tick(float zzDelta)
{
	local bool zzbDoShot;
	local Pawn zzP;
	local bbPlayer zzbP;
	local bbCHSpectator zzbS;

	// No shot waits past the tick it arrived in.
	IGPlus_FlushShots();
	IGPlus_GlobalTick++;

	if (Level.Pauser != "")		// This code is to avoid players being kicked when paused.
	{
		if (GameEventChain.IsPlaying())
			GameEventChain.Pause(Level.TimeSeconds);

		zzDMP.SentText = Max(zzDMP.SentText - 100, 0);	// Fix to avoid the "Pause text freeze bug"
	}
	else
	{
		if (GameEventChain.IsPaused())
			GameEventChain.Play(Level.TimeSeconds);
	}


	// Prepare players that are warming up for a game that is about to start.
	if (zzbWarmupPlayers)
	{
		if (Level.Game.IsA('CTFGame'))
			xxHideFlags();
		if (Level.Game.IsA('Domination'))
			xxHideControlPoints();
		if (Level.Game.IsA('Assault'))
			xxHideFortStandards();
		if (zzDMP.CountDown < 10 || zzDMP.bTournament == false)
			xxResetGame();

		// Make sure first blood doesn't get triggered during warmup
	}

	// The match is over: each player's counts ([DET-SUMMARY]).
	if (Level.Game.bGameEnded && IGPlus_bDetSummariesDone == false) {
		IGPlus_bDetSummariesDone = true;
		for (zzP = Level.PawnList; zzP != None; zzP = zzP.NextPawn)
			if (bbPlayer(zzP) != None)
				bbPlayer(zzP).IGPlus_DetLogSummary();
	}

	if (Level.Game.bGameEnded && !bDidShot) {
		if (bDidEndWarn) {
			EndWarnDelay -= zzDelta;
			if (EndWarnDelay <= 0.0) {
				zzbDoShot = true;
				bDidShot = true;
			}
		} else {
			bDidEndWarn = true;
			EndWarnDelay = 1.0;
		}
	}

	for (zzP = Level.PawnList; zzP != None; zzP = zzP.NextPawn)
	{
		zzbP = bbPlayer(zzP);
		if (zzbP != None)
		{
			if (zzbP.zzOldNetspeed != zzbP.zzNetspeed)
			{
				zzbP.xxSetNetUpdateRate(1.0/zzbP.TimeBetweenNetUpdates, zzbP.zzNetspeed);
				zzbP.zzNetspeedChanges++;			// Detect changed netspeed
				zzbP.zzOldNetspeed = zzbP.zzNetspeed;
				if (zzbP.zzNetspeedChanges > 5)			// Netspeed change protection
					zzbP.xxServerCheater("NC");
			}
			if (zzbP.zzKickReady > 100)				// Spam protection
				zzbP.xxServerCheater("SK");
			if (zzbDoShot)
				zzbP.xxClientDoEndShot();

			if ((Level.NetMode == NM_DedicatedServer) ||
				(Level.NetMode == NM_ListenServer && zzbP.RemoteRole == ROLE_AutonomousProxy))
				zzbP.ServerTick(zzDelta);
		}
		else if (DemoRecSpectator(zzP) != None)
		{
			if (zzP != IGPlus_DemoRecSpec)
			{
				if (IGPlus_DemoRecSpec != None)
					IGPlus_DemoRecSpec.Destroy();
				IGPlus_DemoRecSpec = DemoRecSpectator(zzP);
			}
		}
		else
		{
			zzbS = bbCHSpectator(zzP);
			if (zzbS != None)
			{
				if (Level.TimeSeconds > zzbS.zzNextTimeTime)
				{
					zzbS.zzNextTimeTime = Level.TimeSeconds + 10;
					zzbS.GameReplicationInfo.RemainingTime = DeathMatchPlus(Level.Game).RemainingTime;
					zzbS.GameReplicationInfo.ElapsedTime = DeathMatchPlus(Level.Game).ElapsedTime;
					zzbS.xxSetTimes(zzbS.GameReplicationInfo.RemainingTime, zzbS.GameReplicationInfo.ElapsedTime);
				}
			}
		}
	}
}

function RegisterProjectile(Projectile P) {
    local ST_ProjectileDummy NewDummy;
    local bool AlreadyRegistered;
    local ST_ProjectileDummy Dummy;
    
    for (Dummy = ProjDummies; Dummy != none; Dummy = Dummy.Next) {
        if (Dummy.Actual == P) {
            AlreadyRegistered = true;
            break;
        }
    }
    
    if (!AlreadyRegistered) {
        NewDummy = Spawn(class'ST_ProjectileDummy');
        NewDummy.Actual = P;
        NewDummy.IGPlus_Pure = self;

        NewDummy.Next = ProjDummies;
        ProjDummies = NewDummy;
    }
}

// PD keeps its own Next, so a loop that is on it carries on from there.
function IGPlus_UnlinkProjDummy(ST_ProjectileDummy PD) {
    local ST_ProjectileDummy D;

    if (ProjDummies == PD) {
        ProjDummies = PD.Next;
        return;
    }
    for (D = ProjDummies; D != none; D = D.Next) {
        if (D.Next == PD) {
            D.Next = PD.Next;
            return;
        }
    }
}

// bHitscan: the deterministic translocator's own disc is tested where its
// thrower saw it (ST_Translocator.IGPlus_DetOwnShotLocation), not ping-rewound.
// bQuiet: no debug line (the deterministic disc's sweep, every tick or move).
// bShot: a weapon's own shot trace, with nothing but the trace before
// EndCompensation. Every lift and door that moves goes back for it.
function CompensateFor(int Ping, optional Pawn Instigator, optional bool bHitscan, optional bool bQuiet, optional bool bShot) {
    local UTPlusDummy D;
	local ST_ProjectileDummy PD;
	local ST_MoverDummy MD;
    local Pawn DActual;
	local Actor ShooterBase;
	local bbPlayer PRT, PRTDebug, PRTCount;
	local int OldPing, OwnPing;
	local vector OldLoc;
	local float Moved, MostMoved, BotSeen;
	local int ExtraMs, ProjPing, LiftPing;
	local string MostMovedName;
	local Actor KeptBase;
	local Mover ShooterLift;
	local vector LiftHitLoc, LiftHitNormal;

	bCompensationIsActive = true;
	if (bbPlayer(Instigator) != none)
		ExtraMs = int(bbPlayer(Instigator).IGPlus_RewindExtraMs(1.0));
	// Tick Interpolation draws the other players a few ticks in the past, and
	// a shot's rewind holds that delay. Shock balls, discs and lifts are not
	// drawn that way: the shooter's game flies and moves them on from the
	// moment they arrived. So for a shot they go back by the rewind without
	// the part of that delay they run ahead by on the shooter's screen, which
	// is not all of it with jitter (bbPlayer.IGPlus_TI_Lead). With the whole
	// rewind, a ball flying across stood 25 to 35 units behind the one on the
	// shooter's screen, and a beam aimed at its middle missed (rig: 0 of 112).
	// A lift at 360 units a second stood 6 units from the drawn one (rig).
	ProjPing = Ping;
	LiftPing = Ping;
	if (bHitscan && bbPlayer(Instigator) != none) {
		ProjPing = Max(0, Ping - int(bbPlayer(Instigator).IGPlus_ProjLeadMs() + 0.5));
		LiftPing = Max(0, Ping - int(bbPlayer(Instigator).IGPlus_LiftLeadMs() + 0.5));
	}

	// Where everyone stands, before any lift is moved back: moving a lift
	// (SetLocation) takes everyone standing on it off it. Riders line up with
	// their lift by this (UTPlusDummy.CompSwap).
	if (Instigator != none)
		ShooterBase = Instigator.Base;
	for (D = CompDummies; D != none; D = D.Next)
		if (D.Actual != none)
			D.IGPlus_CompBase = D.Actual.Base;

	// A shot: every lift and door that moves goes back, not only one a target
	// stands on. The shooter's screen had them all where they were then, and
	// the one in the way of the shot blocks it. Before, a player who had just
	// jumped off a lift was tested against the live lift, 30 to 40 units from
	// the one on the shooter's screen. Rig, shots in the first 0.2 s after the
	// jump that the screen and the server disagreed on: from below 6 of 12
	// before and 0 of 18 now, at foot height 12 of 21 and 0 of 19.
	// Only while it moves and never the shooter's own, as below. The
	// shooter's own is also the one right under them when they stand on
	// nothing: just jumped off it, about to land on it, or pushed up by it.
	// Moved back, a lift going down would come up into them.
	if (bShot) {
		if (Instigator != none) {
			ShooterLift = Mover(ShooterBase);
			if (ShooterLift == none && bbPlayer(Instigator) != none)
				ShooterLift = bbPlayer(Instigator).IGPlus_OwnLift();
			if (ShooterLift == none)
				ShooterLift = Mover(Instigator.Trace(LiftHitLoc, LiftHitNormal,
					Instigator.Location - vect(0,0,1) * (Instigator.CollisionHeight + 100.0), Instigator.Location, true));
		}
		for (MD = MoverDummies; MD != none; MD = MD.Next)
			if (MD.Actual != none && MD.Actual.bInterpolating && MD.Actual != ShooterLift)
				MD.CompStart(LiftPing);
	}

	// Precise Rewind Time: a hitscan shot's players where the shooter's
	// screen drew them. Only on its own rewind (a capped combo rewind isn't).
	if (bHitscan && bbPlayer(Instigator) != none && bbPlayer(Instigator).GetWeaponSettings() != none
		&& bbPlayer(Instigator).GetWeaponSettings().bEnablePingCompensation) {
		PRT = bbPlayer(Instigator);
		PRTCount = PRT;
		// (Not on every trace: a line each tick filled the shooter's connection.
		// The traces in between are counted for the next line, bbPlayer.IGPlus_PRTDebugDue.)
		if (PRT.bDrawDebugData && bQuiet == false && PRT.IGPlus_PRTDebugDue())
			PRTDebug = PRT;
		if (PRT.IGPlus_PRTUsable() == false || int(PRT.IGPlus_PRTLagMs) != Ping)
			PRT = none;
		else if (PRTDebug != none) {
			OldPing = int(PRTDebug.IGPlus_GetWeaponImplementationBase().IGPlus_GetAveragePingRewindMs(PRTDebug));
			OwnPing = int(PRTDebug.IGPlus_GetWeaponImplementationBase().IGPlus_GetServerPingRewindMs(PRTDebug));
		}
		if (PRTCount.bDrawDebugData && bQuiet == false) {
			PRTCount.IGPlus_PRTDebugTraces++;
			if (PRT != none)
				PRTCount.IGPlus_PRTDebugUsed++;
		}
	}

    for (D = CompDummies; D != none; D = D.Next) {
        DActual = D.Actual;

        if (DActual == none ||
            DActual == Instigator ||
            DActual.bDeleteMe ||
            DActual.bHidden ||
            !DActual.bCollideActors ||
            DActual.Health <= 0)
        {
            continue;
        }

        if (DActual.PlayerReplicationInfo == none ||
            DActual.PlayerReplicationInfo.bIsSpectator)
        {
            continue;
        }

		// Rewind the lift the target stands on first: CompSwap stands the rider
		// on the lift where the trace sees it. EndCompensation restores it.
		// Only while it moves: moving it takes its riders off and puts them back
		// on, and a stock stand-to-open lift that has stopped reacts to a rider
		// getting on and starts again (it ignores riders while it moves).
		// Never the shooter's own lift: shots and projectiles start from the
		// shooter's live position, so the floor must stay live too (else a
		// falling lift eats downward shots).
		if (Mover(D.IGPlus_CompBase) != none && D.IGPlus_CompBase.bInterpolating
			&& (Instigator == none || D.IGPlus_CompBase != ShooterBase)) {
			MD = FindMoverDummy(Mover(D.IGPlus_CompBase));
			if (MD != none)
				MD.CompStart(LiftPing);
		}

		if (PRT == none) {
			D.CompStart(Ping, ExtraMs);
			continue;
		}
		// Debug: how far this moves them from the average-ping rewind.
		if (PRTDebug != none) {
			D.CompStart(OldPing, ExtraMs);
			OldLoc = D.Location;
			Moved = -1;
			if (D.bCompActive)
				Moved = 0;
			// CompEnd forgets what they stood on, and the rewind below needs
			// it to stand a rider on their lift (UTPlusDummy.CompSwap).
			KeptBase = D.IGPlus_CompBase;
			D.CompEnd();
			D.IGPlus_CompBase = KeptBase;
		}
		// Tick Interpolation: between the two snapshots the shooter's screen
		// drew the shot's target between.
		if (PRT.IGPlus_bPRTInterp && bbPlayer(DActual) != none)
			D.CompStartTick(PRT.IGPlus_PRTInterpR, FMax(PRT.AverageServerDeltaTime, 0.001), PRT.IGPlus_bPRTInterpPast, PRT.IGPlus_bPRTInterpHeld, PRT.IGPlus_PRTInterpSpan,
				0.001 * PRT.IGPlus_RewindExtraMs(0.0) * Level.TimeDilation / FMax(PRT.AverageServerDeltaTime, 0.001),
				0.001 * PRT.IGPlus_LiftLeadMs() * Level.TimeDilation / FMax(PRT.AverageServerDeltaTime, 0.001), PRT.IGPlus_PRTInterpBase);
		// A bot: its snapshots have no tick numbers (UTPlusDummy takes them from
		// bbPlayers only), and the shooter's game draws it the stock way, at its
		// newest update moved on to the moment of the shot. That moment is the
		// report's tick position plus the delay the screen drew players with.
		else if (PRT.IGPlus_bPRTInterp) {
			BotSeen = PRT.IGPlus_PRTSeenTime + 0.001 * PRT.IGPlus_PRTInterpDelayMs * Level.TimeDilation;
			D.CompStartSeen(BotSeen, BotSeen);
		} else
			D.CompStartSeen(PRT.IGPlus_PRTSeenTime, PRT.IGPlus_PRTViewTimeNow());
		if (PRTDebug != none && Moved == 0 && D.bCompActive) {
			Moved = VSize(D.Location - OldLoc);
			if (Moved > MostMoved) {
				MostMoved = Moved;
				MostMovedName = DActual.PlayerReplicationInfo.PlayerName;
			}
		}
    }

	if (PRTDebug != none) {
		if (PRT != none)
			PRTDebug.ClientDebugMessage("Precise rewind (server):"@int(PRT.IGPlus_PRTLagMs)@"ms, average-ping rewind"@OldPing@"ms, server-ping rewind"@OwnPing@"ms, server ping"@int(PRT.IGPlus_PRTServerPing)@"ms, screen"
				@int(1000.0 * (PRT.IGPlus_PRTViewTimeNow() - PRT.IGPlus_PRTSeenTime) / Level.TimeDilation)@"ms past its update, players moved up to"@int(MostMoved)@"uu"@MostMovedName$PRTDebug.IGPlus_PRTDebugTail());
		else if (PRTDebug.IGPlus_PRTFresh() == false)
			PRTDebug.ClientDebugMessage("Precise rewind (server): not used, no report this tick, rewind"@Ping@"ms"$PRTDebug.IGPlus_PRTDebugTail());
		else if (PRTDebug.IGPlus_PRTReason != "")
			PRTDebug.ClientDebugMessage("Precise rewind (server): not used,"@PRTDebug.IGPlus_PRTReason$", rewind"@Ping@"ms"$PRTDebug.IGPlus_PRTDebugTail());
		else
			PRTDebug.ClientDebugMessage("Precise rewind (server): not used, rewind capped to"@Ping@"ms"$PRTDebug.IGPlus_PRTDebugTail());
	}

	for (PD = ProjDummies; PD != none; PD = PD.Next) {
		if (PD.Actual != none && !PD.Actual.bDeleteMe) {
			if (bHitscan && IGPlus_CompOwnDisc(PD, Instigator))
				continue;
			if (IGPlus_CompOwnBall(PD, Instigator))
				continue;
			PD.CompStart(ProjPing);
		}
	}
}

// The shooter's own ball with client-side shock balls: its screen shows the
// ball at its age since the shot (ST_ShockProj.IGPlus_TakeOverLocalBall), so
// it is tested there, not ping-rewound.
function bool IGPlus_CompOwnBall(ST_ProjectileDummy PD, Pawn Instigator) {
	local ST_ShockProj B;
	local bbPlayer P;
	local vector Loc;

	B = ST_ShockProj(PD.Actual);
	P = bbPlayer(Instigator);
	if (B == none || P == none || B.Instigator != P
		|| P.ClientWeaponSettingsData.bShockProjectileUseClientSideAnimations == false)
		return false;
	// The old client-side animation (Predictive Shock Combos off) shows the
	// server's ball about where it is now: test it live, as before.
	if (P.ClientWeaponSettingsData.bPredictiveShockCombos == false) {
		PD.CompSwapAt(B.Location);
		return true;
	}
	// Its client gave its own verdict on its own balls for this beam
	// (bbPlayer.IGPlus_OwnBallVerdict): they are out of the trace, and
	// ST_ShockRifle.TraceFireAt follows the verdict.
	if (P.IGPlus_OwnBallVerdict != 0) {
		PD.CompSwapAt(B.Location);
		PD.SetCollision(false, false, false);
		PD.bProjTarget = false;
		return true;
	}

	if (B.IGPlus_OwnerSeesBall(P, Loc)) {
		PD.CompSwapAt(Loc);
	} else {
		// Gone at the owner's age: neither the ball nor its stand-in is there.
		PD.CompSwapAt(B.Location);
		PD.SetCollision(false, false, false);
		PD.bProjTarget = false;
	}
	return true;
}

function bool IGPlus_CompOwnDisc(ST_ProjectileDummy PD, Pawn Instigator) {
	local ST_TranslocatorTarget T;
	local ST_Translocator TL;
	local bbPlayer P;

	T = ST_TranslocatorTarget(PD.Actual);
	P = bbPlayer(Instigator);
	if (T == none || P == none || T.Instigator != P || T.bIGPlusFullHistory == false)
		return false;
	TL = ST_Translocator(T.Master);
	if (TL == none || TL.TTarget != T || TL.IGPlus_IsDetMode() == false)
		return false;

	PD.CompSwapAt(TL.IGPlus_DetOwnShotLocation(T, P));
	// Its shock beam missed the disc on its screen: leave the disc out.
	if (P.IGPlus_DetOwnBeamMode == 1) {
		PD.SetCollision(false, false, false);
		PD.bProjTarget = false;
	}
	return true;
}

function EndCompensation() {
	local UTPlusDummy D;
	local ST_ProjectileDummy PD;
	local ST_MoverDummy MD;

	for (MD = MoverDummies; MD != none; MD = MD.Next) {
		MD.CompEnd();
	}

	for (D = CompDummies; D != none; D = D.Next) {
		D.CompEnd();
	}

	for (PD = ProjDummies; PD != none; PD = PD.Next) {
		PD.CompEnd();
	}

	bCompensationIsActive = false;
}

function xxHideFlags()
{	// Makes flags untouchable
	local CTFFlag Flag;

	ForEach AllActors(Class'CTFFlag', Flag)
		Flag.SetCollision(False, False, False);
}

function xxHideControlPoints()
{	// Makes control points untouchable
	local ControlPoint CtrlPt;

	ForEach AllActors(Class'ControlPoint', CtrlPt)
		CtrlPt.Disable('Touch');
}

function xxHideFortStandards()
{	// Makes fort standards untouchable
	local FortStandard FS;

	ForEach AllActors(Class'FortStandard', FS)
	{
		FS.Disable('Touch');
		FS.Disable('Trigger');
		FS.SetCollision(false, false, false);
	}
}

function xxResetPlayer(bbPlayer zzP)
{
	local PlayerReplicationInfo zzPRI;

	zzP.zzbIsWarmingUp = false;
	zzP.PlayerRestartState = 'PlayerWaiting';
	zzP.Died(None, 'Suicided', Location);	// Nuke teh sukar!
	zzP.GoToState('CountdownDying');
	zzP.xxClientResetPlayer();
	Level.Game.DiscardInventory(zzP);

	zzP.DieCount = 0; zzP.ItemCount = 0; zzP.KillCount = 0; zzP.SecretCount = 0; zzP.Spree = 0;
	zzPRI = zzP.PlayerReplicationInfo;
	if (!(Left(zzDMP.BeaconName,3) ~= "LMS"))
		zzPRI.Score = 0;
	zzPRI.Deaths = 0;
	zzP.zzbForceUpdate = true;
}

function xxResetGame()			// Resets the current game to make sure nothing bad happens after warmup.
{
	local Pawn zzP;
	local Inventory zzInv;
	local Projectile zzProj;
	local Carcass zzCar;
	local CTFFlag zzFlag;
	local ControlPoint zzCtrlPt;
	local FortStandard zzFS;
	local TeamInfo zzTI;

	for (zzP = Level.PawnList; zzP != None; zzP = zzP.NextPawn)
	{
		if (zzP.IsA('bbPlayer'))
			xxResetPlayer(bbPlayer(zzP));
	}

	ForEach Level.AllActors(Class'Inventory', zzInv)
	{
		if (zzInv.bTossedOut || zzInv.bHeldItem)
			zzInv.Destroy();
		else if (zzInv.IsInState('Sleeping'))
			zzInv.GotoState('Pickup');
	}

	ForEach Level.AllActors(Class'Projectile', zzProj)
	{
		if (!zzProj.bStatic && !zzProj.bNoDelete)
			zzProj.Destroy();
	}

	ForEach Level.AllActors(Class'Carcass', zzCar)
	{
		if (!zzCar.bStatic && !zzCar.bNoDelete)
			zzCar.Destroy();
	}

	ForEach Level.AllActors(Class'CTFFlag', zzFlag)
	{
		zzFlag.SendHome();
	}

	ForEach Level.AllActors(Class'ControlPoint', zzCtrlPt)
	{
		zzCtrlPt.Enable('Touch');
	}

	ForEach Level.AllActors(Class'FortStandard', zzFS)
	{
		zzFS.Enable('Touch');
		zzFS.Enable('Trigger');
		zzFS.SetCollision(true, false, false);
	}

	ForEach Level.AllActors(Class'TeamInfo', zzTI)
	{
		zzTI.Score = 0;
	}

	zzbWarmupPlayers = False;

	// Reset first blood so it gets triggered when the game starts
	zzDMP.bFirstBlood = False;
}

function int FindEmptyIndex(bbPlayerReplicationInfo bbPRI) {
	local TeamGamePlus TGP;
	local int Index;
	local int TeamOffset;

	TGP = TeamGamePlus(Level.Game);
	if (TGP != none) {
		TeamOffset = bbPRI.Team << 4;
		for (Index = 0; Index < 16; ++Index) {
			if (SkinIndexToPRIMap[TeamOffset+Index] == none)
				return TeamOffset+Index;
		}
	} else {
		for (Index = 0; Index < 16; ++Index) {
			if (SkinIndexToPRIMap[Index] == none)
				return Index;
		}
	}
	return -1;
}

function AssignFixedSkinIndex(Pawn Other) {
	local bbPlayerReplicationInfo bbPRI;
	local TeamGamePlus TGP;
	local int MapIndex;
	local int TmpIndex;
	local int Team;

	bbPRI = bbPlayerReplicationInfo(Other.PlayerReplicationInfo);
	if (bbPRI != none && Spectator(bbPRI.Owner) == none) {
		TGP = TeamGamePlus(Level.Game);
		MapIndex = bbPRI.SkinIndex;
		if (MapIndex >= 0) {
			if (TGP != none) {
				MapIndex += bbPRI.Team << 4;

				if (SkinIndexToPRIMap[MapIndex] != bbPRI) {
					// likely changed team
					// remove from old index
					for (Team = 0; Team < TGP.MaxTeams; ++Team) {
						TmpIndex = (Team << 4) + (MapIndex & 0xF);
						if (SkinIndexToPRIMap[TmpIndex] == bbPRI)
							SkinIndexToPRIMap[TmpIndex] = none;
					}
					// assign new index
					MapIndex = FindEmptyIndex(bbPRI);
					if (MapIndex >= 0) {
						SkinIndexToPRIMap[MapIndex] = bbPRI;
						bbPRI.SkinIndex = MapIndex & 0xF;
					}
				}
			}
		} else {
			// first time spawning
			// assign new index
			MapIndex = FindEmptyIndex(bbPRI);
			if (MapIndex >= 0) {
				SkinIndexToPRIMap[MapIndex] = bbPRI;
				if (TGP == none)
					bbPRI.SkinIndex = MapIndex;
				else
					bbPRI.SkinINdex = MapIndex & 0xF;
			}
		}
	}
}
function UTPlusDummy FindDummy(Pawn P) {
	local UTPlusDummy D;

	for (D = CompDummies; D != none; D = D.Next)
		if (D.Actual == P)
			return D;

	return none;
}

function ST_MoverDummy FindMoverDummy(Mover M) {
	local ST_MoverDummy MD;

	for (MD = MoverDummies; MD != none; MD = MD.Next)
		if (MD.Actual == M)
			return MD;

	return none;
}

// Modify the login classes to our classes.
function ModifyLogin(out class<playerpawn> SpawnClass, out string Portal, out string Options)
{
	local class<playerpawn> origSC;
	local class<Spectator>  specCls;
	
	// Someone claims that Engine.Pawn makes it here.

	if (SpawnClass == None)
		SpawnClass = Class'TMale1';

	// Quick Fix: Turn Commanders into our Spectator class.
	if (SpawnClass == class'Commander' || SpawnClass == class'Spectator' || SpawnClass == class'CHSpectator')
	{
		if (zzDMP.bTeamGame && zzDMP.bTournament && Settings.bCoaches)	// Only allow coaches in bTournament Team games.
			SpawnClass = class'bbCHCoach';
		else
			SpawnClass = class'bbCHSpectator';
	}

	origSC = SpawnClass;

	if ( NextMutator != None )
		NextMutator.ModifyLogin(SpawnClass, Portal, Options);

	if (!Settings.bUTPureEnabled)
		return;

	// Let VAPure handle login first !
	if (NextMLH != None)
		NextMLH.ModifyLogin(SpawnClass, Portal, Options);

	if (SpawnClass == class'TBoss')
		SpawnClass = class'bbTBoss';
	else if (SpawnClass == class'TMale2')
		SpawnClass = class'bbTMale2';
	else if (SpawnClass == class'TFemale1')
		SpawnClass = class'bbTFemale1';
	else if (SpawnClass == class'TFemale2')
		SpawnClass = class'bbTFemale2';
	else if (SpawnClass == class'TMale1')
		SpawnClass = class'bbTMale1';

	specCls = class<Spectator>(SpawnClass);
	if (origSC == SpawnClass && SpecCls == None)
		SpawnClass = class'bbTMale1';
}

function ModifyPlayer(Pawn Other)
{
	local bbPlayer zzP;
	local UTPlusDummy D;

	D = FindDummy(Other);
	if (D == none) {
		D = Spawn(class'UTPlusDummy');
		Log("Created new UTPlusDummy for "$Other.PlayerReplicationInfo.PlayerName);
		D.Actual = Other;
		D.Next = CompDummies;
		CompDummies = D;
	}

	if (Other.IsA('TournamentPlayer') && Settings.bUTPureEnabled)
	{
		zzP = bbPlayer(Other);
		if (zzP == None && Spectator(Other) == None)
		{
			xxLog("Destroying bad player - Pure might be incompatible with some mod! ("$class'StringUtils'.static.PackageOfObject(zzP)$")");
			Other.Destroy();
			return;
		}
		else if (zzP != None)
		{
			zzP.zzTrackFOV = Settings.TrackFOV;
			zzP.zzCVDelay = Settings.CenterViewDelay;
			zzP.zzCVDeny = !Settings.bAllowCenterView;
       		zzP.zzbNoMultiWeapon = !Settings.bAllowMultiWeapon;
			if (zzDMP.CountDown < 1) {
				// only set on first spawn after warmup
				zzP.zzbForceDemo = Settings.bForceDemo;
				zzP.IGPlus_AutoDebugData = Settings.bAutoDebugData;
				zzP.zzbGameStarted = True;
			}
			zzP.SetLocation(zzP.Location);
			if (zzP.RemoteRole == ROLE_AutonomousProxy && Settings.bEnablePingCompensatedSpawn) {
				zzP.bHidden = true;
				zzP.SetCollision(false, false, false);
				// we are not undoing the effects because we cant "unplay" a sound
				// see DeathMatchPlus.PlayTeleportEffect
			}
		}
	}

	AssignFixedSkinIndex(Other);
	Other.SetCollisionSize(Other.default.CollisionRadius * Settings.PlayerScale, Other.default.CollisionHeight * Settings.PlayerScale);
	Other.DrawScale = Other.default.DrawScale * Settings.PlayerScale;

	Super.ModifyPlayer(Other);
}

function ModifyLogout(Pawn Exiting) {
	local bbPlayerReplicationInfo bbPRI;
	local TeamGamePlus TGP;

	bbPRI = bbPlayerReplicationInfo(Exiting.PlayerReplicationInfo);
	if (bbPRI != none && bbPRI.SkinIndex >= 0) {
		TGP = TeamGamePlus(Level.Game);
		if (TGP != none) {
			SkinIndexToPRIMap[(bbPRI.Team << 4) + bbPRI.SkinIndex] = none;
		} else {
			SkinIndexToPRIMap[bbPRI.SkinIndex] = none;
		}
	}
}

//"Hack" for variables that only need to be set once.
function bool AlwaysKeep(Actor Other)
{
	local UTPlayerChunks PC;

	ForEach AllActors(class'UTPlayerChunks', PC)
	{
		PC.RemoteRole = ROLE_SimulatedProxy;
	}

	if ( bbPlayer(Other) != None )
	{
		bbPlayer(Other).zzUTPure = Self;
		bbPlayer(Other).zzThrowVelocity = Settings.ThrowVelocity;
	}
	return Super.AlwaysKeep(Other);
}

// ==================================================================================
// MutatorBroadcastMessage - Stop Message Hacks
// ==================================================================================

function bool MutatorBroadcastMessage( Actor Sender,Pawn Receiver, out coerce string Msg, optional bool bBeep, out optional name Type )
{
	local Actor A;
	local bool legalspec;
	A = Sender;

	// Check for a cheater
	if (Receiver.IsA('bbPlayer') && bbPlayer(Receiver).zzbBadGuy)
	{
		// TODO: Use full reporting system as defined by DrSiN
		xxLogDate("Player Tried Cheating :"@Receiver.PlayerReplicationInfo.PlayerName,Level);
		Receiver.Destroy();
		return false;
	}

	// Hack ... for AdminLogout() going in PHYS_Walking while state is 'PlayerWaiting'
	If (A.IsA('GameInfo') && Receiver != None && Receiver.PlayerReplicationInfo != None
			&& (Receiver.PlayerReplicationInfo.PlayerName@"gave up administrator abilities.") == Msg
			&& (Receiver.GetStateName() == 'PlayerWaiting' || Receiver.PlayerReplicationInfo.bIsSpectator))
	{
		Receiver.GotoState('');
		Receiver.GotoState('PlayerWaiting');
	}

	while (!A.isa('Pawn') && A.Owner != None)
		A=A.Owner;

	if (A.isa('spectator'))
		legalspec=((left(msg,len(spectator(A).playerreplicationinfo.playername)+1))==(spectator(A).playerreplicationinfo.playername$":") || A.IsA('MessagingSpectator'));

	if (legalspec)
		 legalspec=(type=='Event');

	if (A.isa('Pawn') && !legalspec)
		return false;

	return Super.MutatorBroadcastMessage( Sender,Receiver, Msg, bBeep );
}

// ==================================================================================
// MutatorTeamMessage - team chat, copied for server demos
// ==================================================================================
// Broadcasts (BroadcastMessage, BroadcastLocalizedMessage, Say) also go to
// MessagingSpectators, so the engine's DemoRecSpectator already writes them
// into a server demo. Team chat goes to team members only.
function bool MutatorTeamMessage( Actor Sender, Pawn Receiver, PlayerReplicationInfo PRI, coerce string S, name Type, optional bool bBeep )
{
	if (Super.MutatorTeamMessage(Sender, Receiver, PRI, S, Type, bBeep) == false)
		return false;
	// Server demos never record the TeamMessage this becomes.
	if (Type != 'Say' && bbPlayer(Receiver) != none)
		bbPlayer(Receiver).IGPlus_DemoTeamMessage(PRI, S, Type);
	return true;
}

// ==================================================================================
// MutatorBroadcastLocalizedMessage - Stop Message Hacks
// ==================================================================================
function bool MutatorBroadcastLocalizedMessage( Actor Sender, Pawn Receiver, out class<LocalMessage> Message, out optional int Switch, out optional PlayerReplicationInfo RelatedPRI_1, out optional PlayerReplicationInfo RelatedPRI_2, out optional Object OptionalObject )
{
	local Actor A;
	A = Sender;
	while (!A.isa('Pawn') && A.Owner != None)
	  A=A.Owner;

	if (A.isa('Pawn'))
		return false;

	if (Super.MutatorBroadcastLocalizedMessage( Sender, Receiver, Message, Switch, RelatedPRI_1, RelatedPRI_2, OptionalObject ) == false)
		return false;

	// The engine's DemoRecSpectator writes broadcasts into a server demo, and
	// playback shows them to the demo spectator. The stock first blood and
	// death messages give their voice and "You killed" lines only to the player
	// named in them, so the demo copy gets the classes that also give them to a
	// viewer following that player. Message is the caller's loop variable, so
	// it is not changed here: the copy is sent and the stock call skipped.
	if (DemoRecSpectator(Receiver) != None) {
		if (Message == class'FirstBloodMessage') {
			Receiver.ReceiveLocalizedMessage(class'SpecFirstBloodMessage', Switch, RelatedPRI_1, RelatedPRI_2, OptionalObject);
			return false;
		}
		if (Message == class'Botpack.DeathMessagePlus') {
			Receiver.ReceiveLocalizedMessage(class'IGPlus_DeathMessagePlus', Switch, RelatedPRI_1, RelatedPRI_2, OptionalObject);
			return false;
		}
	}
	return true;

} // MutatorBroadcastLocalizedMessage

// ==================================================================================
// HandlePickupQuery - notes pickups so the pickup message is copied for server demos
// ==================================================================================
function bool HandlePickupQuery(Pawn Other, Inventory Item, out byte bAllowPickup)
{
	local bool bResult;

	if (bbPlayer(Other) != none && bbPlayer(Other).IGPlus_MayPickUp(Item) == false) {
		bAllowPickup = 0;
		return true;
	}
	bResult = Super.HandlePickupQuery(Other, Item, bAllowPickup);
	if (bbPlayer(Other) != none)
		bbPlayer(Other).IGPlus_SDNotePickupQuery(Item);
	return bResult;
}

// ==================================================================================
// ScoreKill - copies the killing spree announcement for server demos
// ==================================================================================
// DeathMatchPlus.Killed adds one to the killer's Spree right after this and,
// at 5, 10, 15, 20 and 25, sends KillingSpreeMessage straight to every
// TournamentPlayer (NotifySpree), which a server demo misses.
function ScoreKill(Pawn Killer, Pawn Other)
{
	local DeathMatchPlus DMP;
	local int Num;

	DMP = DeathMatchPlus(Level.Game);
	if (DMP != none && Other != none && Other.bIsPlayer && Killer != none && Killer.bIsPlayer && Killer != Other
		&& Killer.PlayerReplicationInfo != none && Other.PlayerReplicationInfo != none
		&& (DMP.bTeamGame == false || Other.PlayerReplicationInfo.Team != Killer.PlayerReplicationInfo.Team)
	) {
		Num = Killer.Spree + 1;
		if (Num <= 25 && Num % 5 == 0)
			// SpecSpreeMessage: a viewer following the killer hears the spree
			// voice, as the killer does live.
			IGPlus_DemoGlobalMessage(class'SpecSpreeMessage', Num / 5 - 1, Killer.PlayerReplicationInfo, none);
	}
	Super.ScoreKill(Killer, Other);
}

// ==================================================================================
// IGPlus_DemoGlobalMessage - a message stock code sends to every player, once into a server demo
// ==================================================================================
// The killing spree messages go to each TournamentPlayer only, so the
// engine's DemoRecSpectator never gets them.
// Giving it one copy writes it into the server demo, and playback shows it to
// the viewer whoever they follow, as it does broadcasts. Each player's call
// arrives in the same tick with the same values, so repeats are skipped.
function IGPlus_DemoGlobalMessage(class<LocalMessage> Message, int Sw, PlayerReplicationInfo RelatedPRI_1, PlayerReplicationInfo RelatedPRI_2)
{
	if (IGPlus_DemoRecSpec == None || Message == None)
		return;
	if (Message == IGPlus_DemoLastMsg && Sw == IGPlus_DemoLastSw && RelatedPRI_1 == IGPlus_DemoLastPRI1
		&& RelatedPRI_2 == IGPlus_DemoLastPRI2 && Level.TimeSeconds == IGPlus_DemoLastTime)
		return;
	IGPlus_DemoLastMsg = Message;
	IGPlus_DemoLastSw = Sw;
	IGPlus_DemoLastPRI1 = RelatedPRI_1;
	IGPlus_DemoLastPRI2 = RelatedPRI_2;
	IGPlus_DemoLastTime = Level.TimeSeconds;
	IGPlus_DemoRecSpec.ReceiveLocalizedMessage(Message, Sw, RelatedPRI_1, RelatedPRI_2);
}

function string IGPlus_NormalizeServerSettingKey(string Key) {
	if (Key ~= "bAutoPause") return "bAutoPause";
	if (Key ~= "PauseTotalTime") return "PauseTotalTime";
	if (Key ~= "PauseTime") return "PauseTime";
	if (Key ~= "bForceDemo") return "bForceDemo";
	if (Key ~= "bAutoDebugData") return "bAutoDebugData";
	if (Key ~= "bRestrictTrading") return "bRestrictTrading";
	if (Key ~= "MaxTradeTimeMargin") return "MaxTradeTimeMargin";
	if (Key ~= "TradePingMargin") return "TradePingMargin";
	if (Key ~= "bEnableAllWeaponTrades") return "bEnableAllWeaponTrades";
	if (Key ~= "KillCamDelay") return "KillCamDelay";
	if (Key ~= "KillCamDuration") return "KillCamDuration";
	if (Key ~= "bWarmup") return "bWarmup";
	if (Key ~= "bCoaches") return "bCoaches";
	if (Key ~= "Timeouts") return "Timeouts";
	if (Key ~= "bFastTeams") return "bFastTeams";
	if (Key ~= "bUseClickboard") return "bUseClickboard";
	if (Key ~= "bAdvancedTeamSay") return "bAdvancedTeamSay";
	if (Key ~= "bAllowMultiWeapon") return "bAllowMultiWeapon";
	if (Key ~= "bDelayedPickupSpawn") return "bDelayedPickupSpawn";
	if (Key ~= "bUseFastWeaponSwitch") return "bUseFastWeaponSwitch";
	if (Key ~= "bEnablePredictedSwitching") return "bEnablePredictedSwitching";
	if (Key ~= "bEnablePredictedTranslocation") return "bEnablePredictedTranslocation";
	if (Key ~= "bEnablePredictedSelfKnockback") return "bEnablePredictedSelfKnockback";
	if (Key ~= "bEnablePushSafeAim") return "bEnablePushSafeAim";
	if (Key ~= "bEnableDeterministicTranslocator") return "bEnableDeterministicTranslocator";
	if (Key ~= "bEnablePredictedDiscBoost") return "bEnablePredictedDiscBoost";
	if (Key ~= "bTellSpectators") return "bTellSpectators";
	if (Key ~= "bJumpingPreservesMomentum") return "bJumpingPreservesMomentum";
	if (Key ~= "bOldLandingMomentum") return "bOldLandingMomentum";
	if (Key ~= "bEnableSingleButtonDodge") return "bEnableSingleButtonDodge";
	if (Key ~= "bUseFlipAnimation") return "bUseFlipAnimation";
	if (Key ~= "bEnableWallDodging") return "bEnableWallDodging";
	if (Key ~= "bDodgePreserveZMomentum") return "bDodgePreserveZMomentum";
	if (Key ~= "MaxMultiDodges") return "MaxMultiDodges";
	if (Key ~= "BrightskinMode") return "BrightskinMode";
	if (Key ~= "PlayerScale") return "PlayerScale";
	if (Key ~= "bAlwaysRenderFlagCarrier") return "bAlwaysRenderFlagCarrier";
	if (Key ~= "bAlwaysRenderDroppedFlags") return "bAlwaysRenderDroppedFlags";
	if (Key ~= "MaxHitError") return "MaxHitError";
	if (Key ~= "MaxJitterTime") return "MaxJitterTime";
	if (Key ~= "WarpFixDelay") return "WarpFixDelay";
	if (Key ~= "FireTimeout") return "FireTimeout";
	if (Key ~= "MinNetUpdateRate") return "MinNetUpdateRate";
	if (Key ~= "MaxNetUpdateRate") return "MaxNetUpdateRate";
	if (Key ~= "bEnableInputReplication") return "bEnableInputReplication";
	if (Key ~= "bPlayersAlwaysRelevant") return "bPlayersAlwaysRelevant";
	if (Key ~= "bEnablePingCompensatedSpawn") return "bEnablePingCompensatedSpawn";
	if (Key ~= "JitterBoundingMode") return "JitterBoundingMode";
	if (Key ~= "bEnableWarpFix") return "bEnableWarpFix";
	if (Key ~= "bEnableAdaptiveBuffering") return "bEnableAdaptiveBuffering";
	if (Key ~= "AdaptiveBufferingMax") return "AdaptiveBufferingMax";
	if (Key ~= "bEnableTickInterpolation") return "bEnableTickInterpolation";
	if (Key ~= "MinClientRate") return "MinClientRate";
	if (Key ~= "MaxClientRate") return "MaxClientRate";
	if (Key ~= "ShowTouchedPackage") return "ShowTouchedPackage";
	if (Key ~= "HitFeedbackMode") return "HitFeedbackMode";
	if (Key ~= "ShowDamageNumberMode") return "ShowDamageNumberMode";
	if (Key ~= "bEnableHitboxDebugMode") return "bEnableHitboxDebugMode";
	return "";
}

function IGPlus_ApplyServerSettingsToPlayers() {
	local Pawn P;
	local bbPlayer BP;
	local bbCHSpectator BS;

	for (P = Level.PawnList; P != None; P = P.NextPawn) {
		BP = bbPlayer(P);
		if (BP != None) {
			BP.BrightskinMode = Settings.BrightskinMode;
			BP.KillCamDelay = FMax(0.0, Settings.KillCamDelay);
			BP.KillCamDuration = Settings.KillCamDuration;
			BP.bJumpingPreservesMomentum = Settings.bJumpingPreservesMomentum;
		BP.bOldLandingMomentum = Settings.bOldLandingMomentum;
		BP.bEnableSingleButtonDodge = Settings.bEnableSingleButtonDodge;
		BP.bUseFlipAnimation = Settings.bUseFlipAnimation;
		BP.bCanWallDodge = Settings.bEnableWallDodging;
		BP.bDodgePreserveZMomentum = Settings.bDodgePreserveZMomentum;
		BP.bAlwaysRelevant = Settings.bPlayersAlwaysRelevant || (BP.PlayerReplicationInfo != none && BP.PlayerReplicationInfo.HasFlag != none);
		BP.IGPlus_EnableWarpFix = Settings.bEnableWarpFix;
			BP.IGPlus_WarpFixDelay = Settings.WarpFixDelay;
			BP.IGPlus_AlwaysRenderFlagCarrier = Settings.bAlwaysRenderFlagCarrier;
			BP.IGPlus_AlwaysRenderDroppedFlags = Settings.bAlwaysRenderDroppedFlags;
			BP.IGPlus_UseFastWeaponSwitch = Settings.bUseFastWeaponSwitch;
			BP.IGPlus_EnableInputReplication = Settings.bEnableInputReplication;
			// A switch already in flight finishes; only new presses see the change.
			BP.IGPlus_PredictedSwitching = Settings.PredictedSwitchingActive();
			BP.IGPlus_PredictedTranslocation = Settings.PredictedTranslocationActive();
			BP.IGPlus_PredictedSelfKnockback = Settings.PredictedSelfKnockbackActive();
			BP.IGPlus_PushSafeAim = Settings.PushSafeAimActive();
			BP.IGPlus_DetTranslocator = Settings.DeterministicTranslocatorActive();
			BP.IGPlus_PredictedDiscBoost = Settings.bEnablePredictedDiscBoost;
			BP.zzMinimumNetspeed = Settings.MinClientRate;
			BP.zzMaximumNetspeed = Settings.MaxClientRate;
			BP.zzbNoMultiWeapon = !Settings.bAllowMultiWeapon;
			BP.IGPlus_EnableTickInterp = Settings.TickInterpolationActive();
			BP.ShowDamageNumberMode = IGPlus_DamageNumberMode();
			continue;
		}

		BS = bbCHSpectator(P);
		if (BS != None) {
			BS.ShowDamageNumberMode = IGPlus_DamageNumberMode();
		}
	}
}

function IGPlus_PrintServerSetting(PlayerPawn Sender, string Key) {
	local string NormalKey;

	if (Settings == None) {
		Sender.ClientMessage("Server settings unavailable");
		return;
	}

	NormalKey = IGPlus_NormalizeServerSettingKey(Key);
	if (NormalKey == "") {
		Sender.ClientMessage("Unknown server setting:"@Key);
		return;
	}

	Sender.ClientMessage(NormalKey$"="$Settings.GetPropertyText(NormalKey));
}

function IGPlus_SetServerSetting(PlayerPawn Sender, string Key, string Value, optional bool bSendFeedback) {
	local string NormalKey;

	if (Settings == None) {
		Sender.ClientMessage("Server settings unavailable");
		return;
	}

	NormalKey = IGPlus_NormalizeServerSettingKey(Key);
	if (NormalKey == "") {
		Sender.ClientMessage("Unknown server setting:"@Key);
		return;
	}

	Settings.SetPropertyText(NormalKey, Value);
	Settings.SaveConfig();
	IGPlus_ApplyServerSettingsToPlayers();
	// Tick Interpolation on or off changes what the weapon settings lock.
	IGPlus_ApplyWeaponSettings();
	if (bSendFeedback)
		Sender.ClientMessage(NormalKey$"="$Settings.GetPropertyText(NormalKey));
}

function string IGPlus_NormalizeWeaponSettingKey(string Key) {
	if (Key ~= "bEnableEnhancedSplashBio") return "bEnableEnhancedSplashBio";
	if (Key ~= "bEnableEnhancedSplashShockCombo") return "bEnableEnhancedSplashShockCombo";
	if (Key ~= "bEnableEnhancedSplashShockProjectile") return "bEnableEnhancedSplashShockProjectile";
	if (Key ~= "bEnableEnhancedSplashRipperSecondary") return "bEnableEnhancedSplashRipperSecondary";
	if (Key ~= "bEnableEnhancedSplashFlakSlug") return "bEnableEnhancedSplashFlakSlug";
	if (Key ~= "bEnableEnhancedSplashRockets") return "bEnableEnhancedSplashRockets";
	if (Key ~= "bEnhancedSplashIgnoreStationaryPawns") return "bEnhancedSplashIgnoreStationaryPawns";
	if (Key ~= "SplashMaxDiffraction") return "SplashMaxDiffraction";
	if (Key ~= "SplashMinDiffractionDistance") return "SplashMinDiffractionDistance";
	if (Key ~= "SplashWraparoundRadiusScale") return "SplashWraparoundRadiusScale";
	if (Key ~= "HeadHalfHeight") return "HeadHalfHeight";
	if (Key ~= "HeadRadius") return "HeadRadius";
	if (Key ~= "bEnablePingCompensation") return "bEnablePingCompensation";
	if (Key ~= "bEnableTrades") return "bEnableTrades";
	if (Key ~= "bEnableFireTimeOrder") return "bEnableFireTimeOrder";
	if (Key ~= "PreciseRewindTimeMaxDeviationMs") return "PreciseRewindTimeMaxDeviationMs";
	if (Key ~= "PingCompensationMax") return "PingCompensationMax";
	if (Key ~= "bEnableAnimationAdaptiveHeadHitbox") return "bEnableAnimationAdaptiveHeadHitbox";
	if (Key ~= "InvisibilityDuration") return "InvisibilityDuration";
	if (Key ~= "ShieldBeltCharge") return "ShieldBeltCharge";
	if (Key ~= "ArmorCharge") return "ArmorCharge";
	if (Key ~= "ThighPadsCharge") return "ThighPadsCharge";
	if (Key ~= "HealthPackHealingAmount") return "HealthPackHealingAmount";
	if (Key ~= "WarheadSelectTime") return "WarheadSelectTime";
	if (Key ~= "WarheadDownTime") return "WarheadDownTime";
	if (Key ~= "SniperSelectTime") return "SniperSelectTime";
	if (Key ~= "SniperDownTime") return "SniperDownTime";
	if (Key ~= "SniperDamage") return "SniperDamage";
	if (Key ~= "SniperHeadshotDamage") return "SniperHeadshotDamage";
	if (Key ~= "SniperMomentum") return "SniperMomentum";
	if (Key ~= "SniperHeadshotMomentum") return "SniperHeadshotMomentum";
	if (Key ~= "SniperReloadTime") return "SniperReloadTime";
	if (Key ~= "SniperUseReducedHitbox") return "SniperUseReducedHitbox";
	if (Key ~= "EightballSelectTime") return "EightballSelectTime";
	if (Key ~= "EightballDownTime") return "EightballDownTime";
	if (Key ~= "RocketDamage") return "RocketDamage";
	if (Key ~= "RocketSelfDamage") return "RocketSelfDamage";
	if (Key ~= "RocketHurtRadius") return "RocketHurtRadius";
	if (Key ~= "RocketMomentum") return "RocketMomentum";
	if (Key ~= "RocketSpreadSpacingDegrees") return "RocketSpreadSpacingDegrees";
	if (Key ~= "RocketSpeed") return "RocketSpeed";
	if (Key ~= "GrenadeDamage") return "GrenadeDamage";
	if (Key ~= "GrenadeHurtRadius") return "GrenadeHurtRadius";
	if (Key ~= "GrenadeMomentum") return "GrenadeMomentum";
	if (Key ~= "RocketCompensatePing") return "RocketCompensatePing";
	if (Key ~= "FlakSelectTime") return "FlakSelectTime";
	if (Key ~= "FlakPostSelectTime") return "FlakPostSelectTime";
	if (Key ~= "FlakDownTime") return "FlakDownTime";
	if (Key ~= "FlakChunkDamage") return "FlakChunkDamage";
	if (Key ~= "FlakChunkMomentum") return "FlakChunkMomentum";
	if (Key ~= "FlakChunkLifespan") return "FlakChunkLifespan";
	if (Key ~= "FlakChunkDropOffStart") return "FlakChunkDropOffStart";
	if (Key ~= "FlakChunkDropOffEnd") return "FlakChunkDropOffEnd";
	if (Key ~= "FlakChunkDropOffDamageRatio") return "FlakChunkDropOffDamageRatio";
	if (Key ~= "FlakChunkRandomSpread") return "FlakChunkRandomSpread";
	if (Key ~= "FlakChunkRandomSpreadSize") return "FlakChunkRandomSpreadSize";
	if (Key ~= "FlakSlugDamage") return "FlakSlugDamage";
	if (Key ~= "FlakSlugHurtRadius") return "FlakSlugHurtRadius";
	if (Key ~= "FlakSlugMomentum") return "FlakSlugMomentum";
	if (Key ~= "FlakCompensatePing") return "FlakCompensatePing";
	if (Key ~= "RipperSelectTime") return "RipperSelectTime";
	if (Key ~= "RipperDownTime") return "RipperDownTime";
	if (Key ~= "RipperHeadshotDamage") return "RipperHeadshotDamage";
	if (Key ~= "RipperHeadShotDamageWallMultiplier") return "RipperHeadShotDamageWallMultiplier";
	if (Key ~= "RipperHeadshotMomentum") return "RipperHeadshotMomentum";
	if (Key ~= "RipperPrimaryDamage") return "RipperPrimaryDamage";
	if (Key ~= "RipperPrimaryDamageWallMultiplier") return "RipperPrimaryDamageWallMultiplier";
	if (Key ~= "RipperPrimaryMomentum") return "RipperPrimaryMomentum";
	if (Key ~= "RipperSecondaryHurtRadius") return "RipperSecondaryHurtRadius";
	if (Key ~= "RipperSecondaryDamage") return "RipperSecondaryDamage";
	if (Key ~= "RipperSecondaryMomentum") return "RipperSecondaryMomentum";
	if (Key ~= "RipperCompensatePing") return "RipperCompensatePing";
	if (Key ~= "MinigunSelectTime") return "MinigunSelectTime";
	if (Key ~= "MinigunDownTime") return "MinigunDownTime";
	if (Key ~= "MinigunSpinUpTime") return "MinigunSpinUpTime";
	if (Key ~= "MinigunUnwindTime") return "MinigunUnwindTime";
	if (Key ~= "MinigunBulletInterval") return "MinigunBulletInterval";
	if (Key ~= "MinigunAlternateBulletInterval") return "MinigunAlternateBulletInterval";
	if (Key ~= "MinigunMinDamage") return "MinigunMinDamage";
	if (Key ~= "MinigunMaxDamage") return "MinigunMaxDamage";
	if (Key ~= "MinigunAltMinDamage") return "MinigunAltMinDamage";
	if (Key ~= "MinigunAltMaxDamage") return "MinigunAltMaxDamage";
	if (Key ~= "PulseSelectTime") return "PulseSelectTime";
	if (Key ~= "PulseDownTime") return "PulseDownTime";
	if (Key ~= "PulseSphereDamage") return "PulseSphereDamage";
	if (Key ~= "PulseSphereMomentum") return "PulseSphereMomentum";
	if (Key ~= "PulseSphereSpeed") return "PulseSphereSpeed";
	if (Key ~= "PulseSphereFireRate") return "PulseSphereFireRate";
	if (Key ~= "PulseSphereCollisionRadius") return "PulseSphereCollisionRadius";
	if (Key ~= "PulseSphereCollisionHeight") return "PulseSphereCollisionHeight";
	if (Key ~= "PulseBoltDPS") return "PulseBoltDPS";
	if (Key ~= "PulseBoltMomentum") return "PulseBoltMomentum";
	if (Key ~= "PulseBoltMaxAccumulate") return "PulseBoltMaxAccumulate";
	if (Key ~= "PulseBoltGrowthDelay") return "PulseBoltGrowthDelay";
	if (Key ~= "PulseBoltMaxSegments") return "PulseBoltMaxSegments";
	if (Key ~= "PulseCompensatePing") return "PulseCompensatePing";
	if (Key ~= "ShockSelectTime") return "ShockSelectTime";
	if (Key ~= "ShockDownTime") return "ShockDownTime";
	if (Key ~= "ShockBeamDamage") return "ShockBeamDamage";
	if (Key ~= "ShockBeamMomentum") return "ShockBeamMomentum";
	if (Key ~= "ShockBeamUseReducedHitbox") return "ShockBeamUseReducedHitbox";
	if (Key ~= "ShockProjectileDamage") return "ShockProjectileDamage";
	if (Key ~= "ShockProjectileHurtRadius") return "ShockProjectileHurtRadius";
	if (Key ~= "ShockProjectileMomentum") return "ShockProjectileMomentum";
	if (Key ~= "ShockProjectileBlockBullets") return "ShockProjectileBlockBullets";
	if (Key ~= "ShockProjectileBlockFlakChunk") return "ShockProjectileBlockFlakChunk";
	if (Key ~= "ShockProjectileBlockFlakSlug") return "ShockProjectileBlockFlakSlug";
	if (Key ~= "ShockProjectileTakeDamage") return "ShockProjectileTakeDamage";
	if (Key ~= "ShockProjectileHealth") return "ShockProjectileHealth";
	if (Key ~= "ShockComboDamage") return "ShockComboDamage";
	if (Key ~= "ShockComboMomentum") return "ShockComboMomentum";
	if (Key ~= "ShockComboHurtRadius") return "ShockComboHurtRadius";
	if (Key ~= "ShockComboRewindMax") return "ShockComboRewindMax";
	if (Key ~= "BioSelectTime") return "BioSelectTime";
	if (Key ~= "BioDownTime") return "BioDownTime";
	if (Key ~= "BioDamage") return "BioDamage";
	if (Key ~= "BioMomentum") return "BioMomentum";
	if (Key ~= "BioPrimaryInstantExplosion") return "BioPrimaryInstantExplosion";
	if (Key ~= "BioAltDamage") return "BioAltDamage";
	if (Key ~= "BioAltMomentum") return "BioAltMomentum";
	if (Key ~= "BioHurtRadiusBase") return "BioHurtRadiusBase";
	if (Key ~= "BioHurtRadiusMax") return "BioHurtRadiusMax";
	if (Key ~= "BioCompensatePing") return "BioCompensatePing";
	if (Key ~= "EnforcerSelectTime") return "EnforcerSelectTime";
	if (Key ~= "EnforcerDownTime") return "EnforcerDownTime";
	if (Key ~= "EnforcerDamage") return "EnforcerDamage";
	if (Key ~= "EnforcerMomentum") return "EnforcerMomentum";
	if (Key ~= "EnforcerReloadTime") return "EnforcerReloadTime";
	if (Key ~= "EnforcerReloadTimeAlt") return "EnforcerReloadTimeAlt";
	if (Key ~= "EnforcerReloadTimeRepeat") return "EnforcerReloadTimeRepeat";
	if (Key ~= "EnforcerUseReducedHitbox") return "EnforcerUseReducedHitbox";
	if (Key ~= "EnforcerAllowDouble") return "EnforcerAllowDouble";
	if (Key ~= "EnforcerDamageDouble") return "EnforcerDamageDouble";
	if (Key ~= "EnforcerMomentumDouble") return "EnforcerMomentumDouble";
	if (Key ~= "EnforcerShotOffsetDouble") return "EnforcerShotOffsetDouble";
	if (Key ~= "EnforcerReloadTimeDouble") return "EnforcerReloadTimeDouble";
	if (Key ~= "EnforcerReloadTimeAltDouble") return "EnforcerReloadTimeAltDouble";
	if (Key ~= "EnforcerReloadTimeRepeatDouble") return "EnforcerReloadTimeRepeatDouble";
	if (Key ~= "HammerSelectTime") return "HammerSelectTime";
	if (Key ~= "HammerDownTime") return "HammerDownTime";
	if (Key ~= "HammerDamage") return "HammerDamage";
	if (Key ~= "HammerMomentum") return "HammerMomentum";
	if (Key ~= "HammerSelfDamage") return "HammerSelfDamage";
	if (Key ~= "HammerSelfMomentum") return "HammerSelfMomentum";
	if (Key ~= "HammerAltDamage") return "HammerAltDamage";
	if (Key ~= "HammerAltMomentum") return "HammerAltMomentum";
	if (Key ~= "HammerAltSelfDamage") return "HammerAltSelfDamage";
	if (Key ~= "HammerAltSelfMomentum") return "HammerAltSelfMomentum";
	if (Key ~= "TranslocatorSelectTime") return "TranslocatorSelectTime";
	if (Key ~= "TranslocatorOutSelectTime") return "TranslocatorOutSelectTime";
	if (Key ~= "TranslocatorDownTime") return "TranslocatorDownTime";
	if (Key ~= "TranslocatorHealth") return "TranslocatorHealth";
	if (Key ~= "TranslocatorCompensatePing") return "TranslocatorCompensatePing";
	return "";
}

function IGPlus_ApplyWeaponSettings() {
	local IGPlus_WeaponImplementation WImp;

	WImp = GetWeaponImpl();
	if (WImp == none || WImp.WeaponSettings == none || WImp.WSettingsRepl == none)
		return;

	WImp.WSettingsRepl.InitFromWeaponSettings(WImp.WeaponSettings);
}

function IGPlus_PrintWeaponSetting(PlayerPawn Sender, string Key) {
	local string NormalKey;

	if (GetWeaponImpl() == none || GetWeaponImpl().WeaponSettings == none) {
		Sender.ClientMessage("Weapon settings unavailable");
		return;
	}

	NormalKey = IGPlus_NormalizeWeaponSettingKey(Key);
	if (NormalKey == "") {
		Sender.ClientMessage("Unknown weapon setting:"@Key);
		return;
	}

	Sender.ClientMessage(NormalKey$"="$GetWeaponImpl().WeaponSettings.GetPropertyText(NormalKey));
}

function IGPlus_SetWeaponSetting(PlayerPawn Sender, string Key, string Value, optional bool bSendFeedback) {
	local string NormalKey;
	local IGPlus_WeaponImplementation WImp;

	WImp = GetWeaponImpl();
	if (WImp == none || WImp.WeaponSettings == none) {
		Sender.ClientMessage("Weapon settings unavailable");
		return;
	}

	NormalKey = IGPlus_NormalizeWeaponSettingKey(Key);
	if (NormalKey == "") {
		Sender.ClientMessage("Unknown weapon setting:"@Key);
		return;
	}

	WImp.WeaponSettings.SetPropertyText(NormalKey, Value);
	WImp.SaveWeaponSettings();
	IGPlus_ApplyWeaponSettings();
	if (bSendFeedback)
		Sender.ClientMessage(NormalKey$"="$WImp.WeaponSettings.GetPropertyText(NormalKey));
}


// ==================================================================================
// Mutate - Accepts commands from the users
// ==================================================================================
function Mutate(string MutateString, PlayerPawn Sender)
{
	local PlayerPawn zzPP;
	local bbPlayer zzbbPP;
	local Pawn zzP;
	local int zzi;
	local bool zzb;
	local string zzS;
	local string zzS2;
	local PlayerReplicationInfo zzPRI;

	if (MutateString ~= "CheatInfo")
	{
		Sender.ClientMessage("This server is running "$VersionInfo.GetPropertyText("PackageBaseName")@VersionInfo.GetPropertyText("PackageVersion"));
		if (Settings.bUTPureEnabled)
		{
			Settings.DumpServerSettings(Sender);
		}
		else
			Sender.ClientMessage("UTPure is Disabled!");
		Sender.ClientMessage("Fast Teams:"@Settings.bFastTeams);
	}
	else if (MutateString ~= "PlayerHelp")
	{
		Sender.ClientMessage("InstaGib Plus Client Commands: (Type directly into console)");
		Sender.ClientMessage("- PureLogo (Shows Logo and Version Information in lower left corner)");
		Sender.ClientMessage("- ForceModels x (0 = Off, 1 = On. Default = 0) - The models will be forced to the model you select.");
		if (Settings.ImprovedHUD == 2)
			Sender.ClientMessage("- TeamInfo x (0 = Off, 1 = On, Default = 1)");
		Sender.ClientMessage("- MyIGSettings (Displays your current IG+ settings)");
		Sender.ClientMessage("- ShowNetSpeeds (Shows the netspeeds other players currently have)");
		Sender.ClientMessage("- ShowTickrate (Shows the tickrate server is running on)");
		Sender.ClientMessage("- SetForcedTeamSkins maleSkin femaleSkin (Set forced skins for your team mates. Range: 1-18, Default: 0, 9)");
		Sender.ClientMessage("- SetForcedSkins maleSkin femaleSkin (Set forced skins for your enemies. Range: 1-18, Default: 0, 9)");
		Sender.ClientMessage("- Enable(Team)HitSound x (Enables or disables hitsounds, 0 is disabled, 1 is enabled. Default: 1)");
		Sender.ClientMessage("- Set(Team)HitSound x (Sets your current hitsound. Range: 0-16, Default: 0)");
		Sender.ClientMessage("- ListSkins (Lists the available skins that can be forced)");
		Sender.ClientMessage("- SetShockBeam x (1 = Default, 2 = smithY's beam, 3 = No beam, 4 = instant beam) - Sets your Shock Rifle beam type.");
		Sender.ClientMessage("- SetBeamScale x (Sets your Shock Rifle beam scale. Range: 0.1-1, Default 0.45)");
		Sender.ClientMessage("- SetNetUpdateRate x (Changes how often you update the server on your position, Default: 100)");
		Sender.ClientMessage("- ShowFPS (Toggles FPS display in top-right corner)");
		if (Sender.PlayerReplicationInfo.bAdmin)
		{
			Sender.ClientMessage("InstaGib Plus Admin Commands:");
			Sender.ClientMessage("- ShowIPs (Shows the IP of players)");
			Sender.ClientMessage("- ShowID (Shows the ID of players - can be used for:)");
			Sender.ClientMessage("- KickID x (Will Kick player with ID x)");
			Sender.ClientMessage("- BanID x (Will Ban & Kick player with ID x)");
			Sender.ClientMessage("- EnablePure/DisablePure");
			Sender.ClientMessage("- ShowDemos (Will show who is recording demos)");
		}
		if (CHSpectator(Sender) != None)
			Sender.ClientMessage("As spectator, you may need to add 'mutate pure' + command (mutate pureshowtickrate)");
		Sender.ClientMessage("Admin setting commands:");
		Sender.ClientMessage("- mutate IGPlusServerGet <Setting>");
		Sender.ClientMessage("- mutate IGPlusServerSet <Setting> <Value>");
		Sender.ClientMessage("- mutate IGPlusWeaponGet <Setting>");
		Sender.ClientMessage("- mutate IGPlusWeaponSet <Setting> <Value>");
	}
	else if (MutateString ~= "PingCompSettings")
	{
		Sender.ClientMessage("- EnableClientSideAnimations (Enables all client-side weapon animations)");
		Sender.ClientMessage("- DisableClientSideAnimations (Disables all client-side weapon animations)");
		Sender.ClientMessage("- BioClientSideAnimations x (0 = Disabled, 1 = Enabled)");
		Sender.ClientMessage("- ShockBeamClientSideAnimations x (0 = Disabled, 1 = Enabled)");
		Sender.ClientMessage("- ShockProjectileClientSideAnimations x (0 = Disabled, 1 = Enabled)");
		Sender.ClientMessage("- PulseClientSideAnimations x (0 = Disabled, 1 = Enabled)");
		Sender.ClientMessage("- RipperClientSideAnimations x (0 = Disabled, 1 = Enabled)");
		Sender.ClientMessage("- FlakClientSideAnimations x (0 = Disabled, 1 = Enabled)");
		Sender.ClientMessage("- SniperClientSideAnimations x (0 = Disabled, 1 = Enabled)");
		Sender.ClientMessage("- TranslocatorClientSideAnimations x (0 = Disabled, 1 = Enabled)");
	}
	else if (MutateString ~= "ready")
	{
		bbPlayer(Sender).Ready();
	}
	else if (MutateString ~= "IGPlusMenu")
	{
		if (Sender.IsA('bbPlayer'))
			bbPlayer(Sender).IGPlusMenu();
		else if (Sender.IsA('bbCHSpectator'))
			bbCHSpectator(Sender).IGPlusMenu();
	}
	else if (MutateString ~= "IGPlusServerGet")
	{
		Sender.ClientMessage("Usage: mutate IGPlusServerGet <Setting>");
	}
	else if (Left(MutateString, 16) ~= "IGPlusServerGet ")
	{
		if (Sender.bAdmin == false)
		{
			Sender.ClientMessage(BADminText);
		}
		else
		{
			zzS = class'StringUtils'.static.Trim(Mid(MutateString, 16));
			if (zzS == "")
				Sender.ClientMessage("Usage: mutate IGPlusServerGet <Setting>");
			else
				IGPlus_PrintServerSetting(Sender, zzS);
		}
	}
	else if (Left(MutateString, 22) ~= "IGPlusServerSetSilent ")
	{
		if (Sender.bAdmin == false)
		{
			Sender.ClientMessage(BADminText);
		}
		else
		{
			zzS = class'StringUtils'.static.Trim(Mid(MutateString, 22));
			zzi = InStr(zzS, " ");
			if (zzi < 0)
			{
				Sender.ClientMessage("Usage: mutate IGPlusServerSetSilent <Setting> <Value>");
			}
			else
			{
				zzS2 = class'StringUtils'.static.Trim(Left(zzS, zzi));
				zzS = class'StringUtils'.static.Trim(Mid(zzS, zzi + 1));
				if (zzS2 == "" || zzS == "")
					Sender.ClientMessage("Usage: mutate IGPlusServerSetSilent <Setting> <Value>");
				else
					IGPlus_SetServerSetting(Sender, zzS2, zzS, false);
			}
		}
	}
	else if (Left(MutateString, 16) ~= "IGPlusServerSet ")
	{
		if (Sender.bAdmin == false)
		{
			Sender.ClientMessage(BADminText);
		}
		else
		{
			zzS = class'StringUtils'.static.Trim(Mid(MutateString, 16));
			zzi = InStr(zzS, " ");
			if (zzi < 0)
			{
				Sender.ClientMessage("Usage: mutate IGPlusServerSet <Setting> <Value>");
			}
			else
			{
				zzS2 = class'StringUtils'.static.Trim(Left(zzS, zzi));
				zzS = class'StringUtils'.static.Trim(Mid(zzS, zzi + 1));
				if (zzS2 == "" || zzS == "")
					Sender.ClientMessage("Usage: mutate IGPlusServerSet <Setting> <Value>");
				else
					IGPlus_SetServerSetting(Sender, zzS2, zzS, true);
			}
		}
	}
	else if (MutateString ~= "IGPlusServerSetSilent")
	{
		Sender.ClientMessage("Usage: mutate IGPlusServerSetSilent <Setting> <Value>");
	}
	else if (MutateString ~= "IGPlusServerSet")
	{
		Sender.ClientMessage("Usage: mutate IGPlusServerSet <Setting> <Value>");
	}
	else if (MutateString ~= "IGPlusWeaponGet")
	{
		Sender.ClientMessage("Usage: mutate IGPlusWeaponGet <Setting>");
	}
	else if (Left(MutateString, 16) ~= "IGPlusWeaponGet ")
	{
		if (Sender.bAdmin == false)
		{
			Sender.ClientMessage(BADminText);
		}
		else
		{
			zzS = class'StringUtils'.static.Trim(Mid(MutateString, 16));
			if (zzS == "")
				Sender.ClientMessage("Usage: mutate IGPlusWeaponGet <Setting>");
			else
				IGPlus_PrintWeaponSetting(Sender, zzS);
		}
	}
	else if (Left(MutateString, 22) ~= "IGPlusWeaponSetSilent ")
	{
		if (Sender.bAdmin == false)
		{
			Sender.ClientMessage(BADminText);
		}
		else
		{
			zzS = class'StringUtils'.static.Trim(Mid(MutateString, 22));
			zzi = InStr(zzS, " ");
			if (zzi < 0)
			{
				Sender.ClientMessage("Usage: mutate IGPlusWeaponSetSilent <Setting> <Value>");
			}
			else
			{
				zzS2 = class'StringUtils'.static.Trim(Left(zzS, zzi));
				zzS = class'StringUtils'.static.Trim(Mid(zzS, zzi + 1));
				if (zzS2 == "" || zzS == "")
					Sender.ClientMessage("Usage: mutate IGPlusWeaponSetSilent <Setting> <Value>");
				else
					IGPlus_SetWeaponSetting(Sender, zzS2, zzS, false);
			}
		}
	}
	else if (Left(MutateString, 16) ~= "IGPlusWeaponSet ")
	{
		if (Sender.bAdmin == false)
		{
			Sender.ClientMessage(BADminText);
		}
		else
		{
			zzS = class'StringUtils'.static.Trim(Mid(MutateString, 16));
			zzi = InStr(zzS, " ");
			if (zzi < 0)
			{
				Sender.ClientMessage("Usage: mutate IGPlusWeaponSet <Setting> <Value>");
			}
			else
			{
				zzS2 = class'StringUtils'.static.Trim(Left(zzS, zzi));
				zzS = class'StringUtils'.static.Trim(Mid(zzS, zzi + 1));
				if (zzS2 == "" || zzS == "")
					Sender.ClientMessage("Usage: mutate IGPlusWeaponSet <Setting> <Value>");
				else
					IGPlus_SetWeaponSetting(Sender, zzS2, zzS, true);
			}
		}
	}
	else if (MutateString ~= "IGPlusWeaponSetSilent")
	{
		Sender.ClientMessage("Usage: mutate IGPlusWeaponSetSilent <Setting> <Value>");
	}
	else if (MutateString ~= "IGPlusWeaponSet")
	{
		Sender.ClientMessage("Usage: mutate IGPlusWeaponSet <Setting> <Value>");
	}
	else if (MutateString ~= "EnablePure")
	{
		if (Sender.bAdmin)
		{
			Settings.bUTPureEnabled = True;
			StaticSaveConfig();
			Sender.ClientMessage("UTPure will be ENABLED after next map change!");
		}
		else
			Sender.ClientMessage(BADminText);
	}
	else if (MutateString ~= "DisablePure")
	{
		if (Sender.bAdmin)
		{
			Settings.bUTPureEnabled = False;
			StaticSaveConfig();
			Sender.ClientMessage("UTPure will be DISABLED after next map change!");
		}
		else
			Sender.ClientMessage(BADminText);
	}
	else if (MutateString ~= "PureShowIPs")
	{
		if (Sender.bAdmin)
		{
			Sender.ClientMessage("------- IP List -------");
			for (zzP = Level.PawnList; zzP != None; zzP = zzP.NextPawn)
			{
				zzPP = PlayerPawn(zzP);
				if (zzPP != None)
				{
					zzS = zzPP.GetPlayerNetworkAddress();
					zzS = Left(zzS,InStr(zzS,":"));
					Sender.ClientMessage(zzPP.PlayerReplicationInfo.PlayerName@"-"@zzS);
				}
			}
			Sender.ClientMessage("-----------------------");
		}
		else
			Sender.ClientMessage(BADminText);
	}
	else if (MutateString ~= "PureShowDemos")
	{
		if (Sender.bAdmin)
		{
			Sender.ClientMessage("------- Demo List -------");
			for (zzP = Level.PawnList; zzP != None; zzP = zzP.NextPawn)
			{
				zzbbPP = bbPlayer(zzP);
				if (zzbbPP != None)
				{
					Sender.ClientMessage(zzbbPP.PlayerReplicationInfo.PlayerName@"-"@zzbbPP.zzbDemoRecording);
				}
			}
			Sender.ClientMessage("-------------------------");
		}
		else
			Sender.ClientMessage(BADminText);
	}
	else if (MutateString ~= "PureShowTickrate")
	{
		Sender.ClientMessage("Server Tickrate is set at"@Sender.ConsoleCommand("get IpDrv.TcpNetDriver NetServerMaxTickRate")$".");
	}
	else if (MutateString ~= "PureShowNetspeeds")
	{
		for (zzP = Level.PawnList; zzP != None; zzP = zzP.NextPawn)
		{
			zzbbPP = bbPlayer(zzP);
			if (zzbbPP != None)
			{
				Sender.ClientMessage(zzbbPP.PlayerReplicationInfo.PlayerName@"-"@zzbbPP.zzNetspeed);
			}
		}

	}
	else if (MutateString ~= "ShowID")
	{
		if (Sender.bAdmin)
		{
			Sender.ClientMessage("------- ID List -------");
			for (zzP = Level.PawnList; zzP != None; zzP = zzP.NextPawn)
			{
				zzPP = PlayerPawn(zzP);
				if (zzPP != None && zzPP.bIsPlayer && NetConnection(zzPP.Player) != None)
				{
					zzPRI = zzPP.PlayerReplicationInfo;
					Sender.ClientMessage("ID:"$zzPRI.PlayerID@":"@zzPRI.PlayerName);
				}
			}
			Sender.ClientMessage("-----------------------");
		}
		else
			Sender.ClientMessage(BADminText);
	}
	else if (Left(MutateString,7) ~= "KICKID ")
	{
		zzi = int(Mid(MutateString,7));
		if (Sender.bAdmin)
		{
			for (zzP = Level.PawnList; zzP != None; zzP = zzP.NextPawn)
			{
				if (zzP.PlayerReplicationInfo.PlayerID == zzi)
				{
					Sender.ClientMessage(zzP.PlayerReplicationInfo.PlayerName@"has been removed from the server!");
					Sender.Kick(zzP.PlayerReplicationInfo.PlayerName);
					zzb = True;
					break;
				}
			}
			if (!zzb)
			{
				Sender.ClientMessage("Failed to find Player with ID"@zzi);
			}

		}
		else
			Sender.ClientMessage(BADminText);
	}
	else if (Left(MutateString,6) ~= "BANID ")
	{
		zzi = int(Mid(MutateString,6));
		if (Sender.bAdmin)
		{
			for (zzP = Level.PawnList; zzP != None; zzP = zzP.NextPawn)
			{
				if (zzP.PlayerReplicationInfo.PlayerID == zzi)
				{
					Sender.ClientMessage(zzP.PlayerReplicationInfo.PlayerName@"has been banned and removed from the server!");
					Sender.KickBan(zzP.PlayerReplicationInfo.PlayerName);
					zzb = True;
					break;
				}
			}
			if (!zzb)
			{
				Sender.ClientMessage("Failed to find Player with ID"@zzi);
			}

		}
		else
			Sender.ClientMessage(BADminText);
	}
	else if (Left(MutateString,9) ~= "PURESHOT ")
	{
		zzi = int(Mid(MutateString,9));
		if (Sender.bAdmin)
		{
			zzS = rand(10)$rand(10)$rand(10)$rand(10)$"-"$Level.TimeSeconds;
			for (zzP = Level.PawnList; zzP != None; zzP = zzP.NextPawn)
			{
				if (bbPlayer(zzP) != None && (zzi < 0 || zzP.PlayerReplicationInfo.PlayerID == zzi))
				{
					bbPlayer(zzP).zzMagicCode = zzS;
					bbPlayer(zzP).xxClientDoScreenshot(zzS);
					Sender.ClientMessage("Screenshots requested from:"@zzP.PlayerReplicationInfo.PlayerName@"Text:"@zzS);
				}
			}
		}
		else
			Sender.ClientMessage(BADminText);
	}

	if (Settings.bFastTeams)
	{
		if (MutateString ~= "FixTeams")
			MakeTeamsEven(Sender);
		else if (MutateString ~= "NextTeam")
			NextTeam(Sender);
		else if (Left(MutateString, 11) ~= "ChangeTeam")
			SetTeam(Sender, Mid(MutateString, 12));
	}

	if ( NextMutator != None )
		NextMutator.Mutate(MutateString, Sender);

} // Process the mutate commands

// ==================================================================================
// NextTeam - Allow a player to switch team (DB Request)
// ==================================================================================
// This is where i would like to put my personal contribution to the project. See
// it as the big brother of EZTeams.

function NextTeam(PlayerPawn zzP)
{
	local int nWantedTeam;
	local TeamGamePlus tgp;
	local float zzOldTeam;

	if (zzDMP.bTeamGame && zzDMP.IsA('TeamGamePlus')
			 && (((Level.TimeSeconds - zzTeamChangeTime) > 60) || (!xxGameIsPlaying() && (Level.TimeSeconds - zzTeamChangeTime) > 5)))
	{
		tgp = TeamGamePlus(zzDMP);
		zzOldTeam = zzP.PlayerReplicationInfo.Team;
		nWantedTeam = zzOldTeam + 1;

		if (nWantedTeam >= tgp.MaxTeams)
			nWantedTeam = 0;

		zzP.ChangeTeam(nWantedTeam);
		if (zzP.PlayerReplicationInfo.Team != zzOldTeam)
		{
			// View from self if changing team is valid
			if (zzP.ViewTarget != None)
			{
				zzP.bBehindView = false;
				zzP.ViewTarget = None;
			}
			zzTeamChangeTime = Level.TimeSeconds;
		}
	}
}

// ==================================================================================
// MakeTeamsEven - Switch player from team if teams are uneven. (DB Request)
// ==================================================================================
// This is where i would like to put my personal contribution to the project. See
// it as the big brother of EZTeams. I will put code if allowed to.
//
function MakeTeamsEven(PlayerPawn zzP)
{
	local int zzOldTeam, lowTeam, i, lowTeamSize;
	local TeamGamePlus tgp;

	// Start by checking if fix is needed base on gametype
	if (zzDMP.IsA('TeamGamePlus') && zzDMP.bTeamGame)
	{
		tgp = TeamGamePlus(zzDMP);

		lowTeamSize = 128;
		for (i = 0; i<tgp.MaxTeams; i++)
		{
			if (tgp.Teams[i].Size < lowTeamSize)
			{
				lowTeamSize = tgp.Teams[i].Size;
				lowTeam = i;
			}
		}

		zzOldTeam = zzP.PlayerReplicationInfo.Team;
		if ((tgp.Teams[zzOldTeam].Size - lowTeamSize) < 2)
			return;

		Level.Game.ChangeTeam(zzP, lowTeam);
		if (zzP.PlayerReplicationInfo.Team != zzOldTeam )
		{
			// @@TODO : Handling of warshell ?
			if (zzP.ViewTarget != None)
			{
				zzP.bBehindView = false;
				zzP.ViewTarget = None;
			}
			// Use our own implementation of died
			xxDied(zzP);
			zzTeamChangeTime = Level.TimeSeconds;
		}
	}
}

function SetTeam(PlayerPawn zzP, string zzsteam)
{
	local bool zzbvalid;
	local int zzOldTeam, zzteam;

	if (zzDMP.bTeamGame && zzDMP.IsA('TeamGamePlus')
			 && (((Level.TimeSeconds - zzTeamChangeTime) > 60) || (!xxGameIsPlaying() && (Level.TimeSeconds - zzTeamChangeTime) > 5)))
	{
		zzbvalid = true;
		if (zzsteam ~= "red" || zzsteam ~= "0")
			zzteam = 0;
		else if (zzsteam ~="blue" || zzsteam ~= "1")
			zzteam = 1;
		else if (zzsteam ~="green" || zzsteam ~= "2")
			zzteam = 2;
		else if (zzsteam ~="gold" || zzsteam ~= "3")
			zzteam = 3;
		else
			zzbvalid = false;

		if (!zzbvalid && zzteam >= TeamGamePlus(zzDMP).MaxTeams)
			zzbvalid = false;

		if (!zzbvalid)
		{
			zzP.ClientMessage("Wrong team selected : "$zzsteam);
			return;
		}

		// Ok .. chosen a good team
		zzOldTeam = zzP.PlayerReplicationInfo.Team;
		zzP.ChangeTeam(zzteam);
		if (zzP.PlayerReplicationInfo.Team != zzOldTeam)
		{
			// View from self if changing team is valid
			if (zzP.ViewTarget != None)
			{
				zzP.bBehindView = false;
				zzP.ViewTarget = None;
			}
			zzTeamChangeTime = Level.TimeSeconds;
		}
	}
}

// This is my own version of Died used when player makes teams even,
// Using xxDies() will just report a team change but no suicide to ngStats.
function xxDied(pawn zzP)
{
	local pawn zzOtherPawn;
	local actor zzA;

	if (xxGameIsPlaying())
	{
		zzP.Health = Min(0, zzP.Health);
		for ( zzOtherPawn=Level.PawnList; zzOtherPawn!=None; zzOtherPawn=zzOtherPawn.nextPawn )
			zzOtherPawn.Killed(zzP, zzP, '');

		if( zzP.Event != '' )
			foreach AllActors( class 'Actor', zzA, zzP.Event )
				zzA.Trigger( zzP, None );

		// Stop any spree's players had
		zzP.Spree = 0;

		// Make sure flag is dropped
		if (zzP.PlayerReplicationInfo.HasFlag != None)
			CTFFlag(zzP.PlayerReplicationInfo.HasFlag).Drop(0.5 * zzP.Velocity);

		// Discard all inventory
		Level.Game.DiscardInventory(zzP);

		Velocity.Z *= 1.3;
		if ( zzP.Gibbed('Suicided') )
		{
			zzP.SpawnGibbedCarcass();
			zzP.HidePlayer();
		}
		zzP.PlayDying('Suicided', zzP.Location);

		if ( zzP.RemoteRole == ROLE_AutonomousProxy )
			zzP.ClientDying('Suicided', zzP.Location);

		zzP.GotoState('Dying');
	}
}

// ==================================================================================
// GameIsPlaying - Tells if game is currently in progress
// ==================================================================================
function bool xxGameIsPlaying()
{
	if (zzDMP.bGameEnded || (zzDMP.bRequireReady && (zzDMP.CountDown > 0)))
			return false;
	return true;
}

static function xxLogDate(coerce string zzS, LevelInfo zzLevel)
{
	local string zzDate, zzTime;

	zzDate = zzLevel.Year$"-"$xxPrePad(zzLevel.Month,"0",2)$"-"$xxPrePad(zzLevel.Day,"0",2);
	zzTime = xxPrePad(zzLevel.Hour,"0",2)$":"$xxPrePad(zzLevel.Minute,"0",2)$"."$xxPrePad(zzLevel.Second,"0",2);

	xxLog(zzDate@zzTime@zzS);
}

static function xxLog(coerce string zzS)
{
	Log(zzS, 'UTPure');
}

static function string xxPrePad(coerce string zzS, string zzPad, int zzCount)
{
	while (Len(zzS) < zzCount)
	{
		zzS = zzPad$zzS;
	}
	return zzS;
}

event Destroyed()	// Make sure config is stored. (Don't think this is ever called?)
{
	SaveConfig();
	Super.Destroyed();
}

function string GetForcedSettingKey(int Index) {
	return Settings.ForcedSettings[Index].Key;
}

function string GetForcedSettingValue(int Index) {
	return Settings.ForcedSettings[Index].Value;
}

function int GetForcedSettingMode(int Index) {
	return Settings.ForcedSettings[Index].Mode;
}

function float RealPlayTime(float TimeStamp, float DeltaTime) {
	return GameEventChain.RealPlayTime(TimeStamp, DeltaTime);
}

defaultproperties
{
	BADminText="Not allowed - Log in as admin!"
	bAlwaysTick=True
}
