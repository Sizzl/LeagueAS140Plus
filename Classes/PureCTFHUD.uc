class PureCTFHUD extends ChallengeCTFHUD;

// Server demo playback while following a player: no "Live Feed from <name>"
// line. ChallengeHUD.PostRender draws it when the viewed pawn bIsPlayer, and
// reads bIsPlayer nowhere else for the viewed pawn. A client demo of that
// player shows no such line either. Live spectators keep it.
simulated function PostRender(canvas Canvas)
{
	local bbPlayer Followed;
	local Pawn Dead;
	local Weapon DeadWeapon, DeadPending;
	local Inventory DeadInventory;
	local int DeadArmor, DeadBoots;

	// Dead: draw as stock does once the inventory is gone (see HideDead).
	Dead = class'PureHUDHelper'.static.HideDead(self, DeadWeapon, DeadPending, DeadInventory, DeadArmor, DeadBoots);

	if (PlayerPawn(Owner) != none)
		Followed = bbPlayer(PlayerPawn(Owner).ViewTarget);
	if (Followed != none && Followed.IGPlus_SDIsServerDemoProxy() && Followed.bIsPlayer) {
		Followed.bIsPlayer = false;
		Super.PostRender(Canvas);
		Followed.bIsPlayer = true;
	} else {
		Super.PostRender(Canvas);
	}

	class'PureHUDHelper'.static.RestoreDead(Dead, DeadWeapon, DeadPending, DeadInventory, DeadArmor, DeadBoots);
}


simulated function DrawStatus(Canvas Canvas)
{
	local float StatScale, ChestAmount, ThighAmount, H1, H2, X, Y, DamageTime;
	Local int ArmorAmount,i;
	Local inventory Inv;
	local bool bChestArmor, bShieldbelt, bThighArmor, bJumpBoots, bHasDoll;
	local Bot BotOwner;
	local TournamentPlayer TPOwner;
	local texture Doll, DollBelt;
	local int BootCharges;

	ArmorAmount = 0;
	i = 0;
	for( Inv=PawnOwner.Inventory; Inv!=None; Inv=Inv.Inventory )
	{
		if (Inv.bIsAnArmor)
		{
			if ( Inv.IsA('UT_Shieldbelt') )
			bShieldbelt = true;
			else if ( Inv.IsA('Thighpads') )
			{
				ThighAmount += Inv.Charge;
				bThighArmor = true;
			}
			else
			{
				bChestArmor = true;
				ChestAmount += Inv.Charge;
			}
			ArmorAmount += Inv.Charge;
		}
		else if ( Inv.IsA('UT_JumpBoots') )
		{
			bJumpBoots = true;
			BootCharges = Inv.Charge;
		}

		// avoid infinite loops in netplay
		// assumes no player will have more than 100 items in their inventory
		i++;
		if (i > 100) break;
	}

	// Someone else's pawn (spectating, demos): their inventory never reaches
	// us, the boots come with their PlayerReplicationInfo (like the armor).
	if (bJumpBoots == false
		&& (PawnOwner.IsA('PlayerPawn') == false || PlayerPawn(PawnOwner).Player == none || PlayerPawn(PawnOwner).Player.IsA('ViewPort') == false)
		&& bbPlayerReplicationInfo(PawnOwner.PlayerReplicationInfo) != none
		&& bbPlayerReplicationInfo(PawnOwner.PlayerReplicationInfo).Boots > 0) {
		bJumpBoots = true;
		BootCharges = bbPlayerReplicationInfo(PawnOwner.PlayerReplicationInfo).Boots;
	}

	if ( !bHideStatus )
	{
		TPOwner = TournamentPlayer(PawnOwner);
		if ( Canvas.ClipX < 400 )
			bHasDoll = false;
		else if ( TPOwner != None)
		{
			Doll = TPOwner.StatusDoll;
			DollBelt = TPOwner.StatusBelt;
			bHasDoll = true;
		}
		else
		{
			BotOwner = Bot(PawnOwner);
			if ( BotOwner != None )
			{
				Doll = BotOwner.StatusDoll;
				DollBelt = BotOwner.StatusBelt;
				bHasDoll = true;
			}
		}
		if ( bHasDoll )
		{
			Canvas.Style = ERenderStyle.STY_Translucent;
			StatScale = Scale * StatusScale;
			X = Canvas.ClipX - 128 * StatScale;
			Canvas.SetPos(X, 0);
			if (PawnOwner.DamageScaling > 2.0)
				Canvas.DrawColor = PurpleColor;
			else
				Canvas.DrawColor = HUDColor;
			Canvas.DrawTile(Doll, 128*StatScale, 256*StatScale, 0, 0, 128.0, 256.0);
			Canvas.DrawColor = HUDColor;
			if ( bShieldBelt )
			{
				Canvas.DrawColor = BaseColor;
				Canvas.DrawColor.B = 0;
				Canvas.SetPos(X, 0);
				Canvas.DrawIcon(DollBelt, StatScale);
			}
			if ( bChestArmor )
			{
				ChestAmount = FMin(0.01 * ChestAmount,1);
				Canvas.DrawColor = HUDColor * ChestAmount;
				Canvas.SetPos(X, 0);
				Canvas.DrawTile(Doll, 128*StatScale, 64*StatScale, 128, 0, 128, 64);
			}
			if ( bThighArmor )
			{
				ThighAmount = FMin(0.02 * ThighAmount,1);
				Canvas.DrawColor = HUDColor * ThighAmount;
				Canvas.SetPos(X, 64*StatScale);
				Canvas.DrawTile(Doll, 128*StatScale, 64*StatScale, 128, 64, 128, 64);
			}
			if ( bJumpBoots )
			{
				Canvas.DrawColor = HUDColor;
				Canvas.SetPos(X, 128*StatScale);
				Canvas.DrawTile(Doll, 128*StatScale, 64*StatScale, 128, 128, 128, 64);
			}
			Canvas.Style = Style;
			if ( (PawnOwner == PlayerOwner) && Level.bHighDetailMode && !Level.bDropDetail )
			{
				for ( i=0; i<4; i++ )
				{
					DamageTime = Level.TimeSeconds - HitTime[i];
					if ( DamageTime < 1 )
					{
						Canvas.SetPos(X + HitPos[i].X * StatScale, HitPos[i].Y * StatScale);
						if ( (HUDColor.G > 100) || (HUDColor.B > 100) )
							Canvas.DrawColor = RedColor;
						else
							Canvas.DrawColor = (WhiteColor - HudColor) * FMin(1, 2 * DamageTime);
						Canvas.DrawColor.R = 255 * FMin(1, 2 * DamageTime);
						Canvas.DrawTile(Texture'BotPack.HudElements1', StatScale * HitDamage[i] * 25, StatScale * HitDamage[i] * 64, 0, 64, 25.0, 64.0);
					}
				}
			}
		}
	}
	Canvas.DrawColor = HUDColor;
	if ( bHideStatus && bHideAllWeapons )
	{
		X = 0.5 * Canvas.ClipX;
		Y = Canvas.ClipY - 64 * Scale;
	}
	else
	{
		X = Canvas.ClipX - 128 * StatScale - 160 * Scale;
		Y = 64 * Scale;
	}
	Canvas.SetPos(X,Y);
	if ( PawnOwner.Health < 50 )
	{
		H1 = 1.5 * TutIconBlink;
		H2 = 1 - H1;
		Canvas.DrawColor = WhiteColor * H2 + (HUDColor - WhiteColor) * H1;
	}
	else
		Canvas.DrawColor = HUDColor;
	Canvas.DrawTile(Texture'BotPack.HudElements1', 148*Scale, 64*Scale, 128, 128, 128.0, 64.0);

	if ( PawnOwner.Health < 50 )
	{
		H1 = 1.5 * TutIconBlink;
		H2 = 1 - H1;
		Canvas.DrawColor = Canvas.DrawColor * H2 + (WhiteColor - Canvas.DrawColor) * H1;
	}
	else
		Canvas.DrawColor = WhiteColor;

	DrawBigNum(Canvas, Max(0, PawnOwner.Health), X + 14 * Scale, Y + 16 * Scale, 1);

	Canvas.DrawColor = HUDColor;

	if ( bHideStatus && bHideAllWeapons )
	{
		X = 0.5 * Canvas.ClipX - 128 * Scale;
		Y = Canvas.ClipY - 64 * Scale;
	}
	else
	{
		X = Canvas.ClipX - 128 * StatScale - 160 * Scale;
		Y = 0;
	}
	Canvas.SetPos(X, Y);
	Canvas.DrawTile(Texture'BotPack.HudElements1', 148*Scale, 64*Scale, 0, 192, 128.0, 64.0);
	if ( bHideStatus && bShieldBelt )
		Canvas.DrawColor = GoldColor;
	else
		Canvas.DrawColor = WhiteColor;
	if (PawnOwner.IsA('PlayerPawn') == false || PlayerPawn(PawnOwner).Player == none || PlayerPawn(PawnOwner).Player.IsA('ViewPort') == false) {
		if (PawnOwner.PlayerReplicationInfo.IsA('bbPlayerReplicationInfo'))
			ArmorAmount = bbPlayerReplicationInfo(PawnOwner.PlayerReplicationInfo).Armor;
	}
	DrawBigNum(Canvas, ArmorAmount, X + 14 * Scale, Y + 16 * Scale, 1);

	// Spectators, and demo playback viewers (udemo's DemoPlaybackSpec, the
	// stock CHSpectator of console demoplay).
	if ((bbPlayer(PlayerOwner) != None && bbPlayer(PlayerOwner).HUDInfo > 0) || CHSpectator(PlayerOwner) != None)
	{
		class'PureHUDHelper'.static.DrawTime(self, Canvas);

		if (bJumpBoots)
		{
			Canvas.DrawColor = HUDColor;
			if ( bHideStatus && bHideAllWeapons )
			{	// Draw after ammo.
				X = 0.5 * Canvas.ClipX + 256 * Scale;
				Y = Canvas.ClipY - 64 * Scale;
			}
			else
			{
			X = Canvas.ClipX - 128 * StatScale - 160 * Scale;
			Y = 192 * Scale;
		}
		Canvas.SetPos(X,Y);
		Canvas.DrawTile(class'IGPlus_Assets'.static.Tex(Texture'PureBoots', "PureBoots"), 148*Scale, 64*Scale, 0, 0, 128.0, 64.0);
		Canvas.DrawColor = WhiteColor;
		DrawBigNum(Canvas, BootCharges, X + 14 * Scale, Y + 16 * Scale, 1);
		}
	}
}

function Timer()
{
	if ((PawnOwner != None) && PawnOwner.PlayerReplicationInfo.HasFlag != None && PawnOwner.PlayerReplicationInfo.HasFlag.IsA('PureFlag'))
		Super(ChallengeTeamHUD).Timer();
	else
		Super.Timer();
}

// Predicted switching: on the client, UPlayer::Exec offers a bound command to
// myHUD before the PlayerPawn, so IG+ sees the switch binds here first.
// See bbPlayer.IGPlus_ClientWeaponCommand.
exec function SwitchWeapon(byte F) { class'bbPlayer'.static.IGPlus_HUDWeaponCommand(Owner, 1, F, none); }
exec function GetWeapon(class<Weapon> NewWeaponClass) { class'bbPlayer'.static.IGPlus_HUDWeaponCommand(Owner, 2, 0, NewWeaponClass); }
exec function NextWeapon() { class'bbPlayer'.static.IGPlus_HUDWeaponCommand(Owner, 3, 0, none); }
exec function PrevWeapon() { class'bbPlayer'.static.IGPlus_HUDWeaponCommand(Owner, 4, 0, none); }
exec function SwitchToBestWeapon() { class'bbPlayer'.static.IGPlus_HUDWeaponCommand(Owner, 5, 0, none); }
