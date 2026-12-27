// Each viewer sees their own timed markers. Admin review overrides the
// display temporarily and never writes to the player's saved preferences.
#define REVIEW_NEARBY 3

static int sBeam;
static Handle sDrawing[MAXPLAYERS + 1];
static int sLast[MAXPLAYERS + 1], sFrame[MAXPLAYERS + 1];
static bool sNumbers[MAXPLAYERS + 1];
static bool sReviewing[MAXPLAYERS + 1];

void Review_Init()
{
	RegAdminCmd("sm_splitview", Review_View, ADMFLAG_ROOT, "Toggle your split outlines. Usage: sm_splitview [on|off]");
	RegAdminCmd("sm_splittp", Review_Visit, ADMFLAG_ROOT, "Visit a timed split with the timer stopped. Usage: sm_splittp [number|next|prev]");
}

void Review_Map()
{
	sBeam = PrecacheModel("materials/sprites/laserbeam.vmt");
}

void Review_Reset(int client)
{
	delete sDrawing[client];
	sReviewing[client] = false;
	sNumbers[client] = false;
	sLast[client] = 0;
	sFrame[client] = 0;
}

static bool Review_Authorized(int client)
{
	return client > 0 && IsClientInGame(client) && !IsFakeClient(client) && IsClientAuthorized(client)
		&& (GetUserFlagBits(client) & ADMFLAG_ROOT) != 0;
}

static int Review_Slot(int client)
{
	if (!gMapStarted || sBeam <= 0 || GOKZ_GetCourse(client) != 0) return -1;
	int slot = Layout_For(GOKZ_GetCoreOption(client, Option_Mode));
	return slot >= 0 && gCount[slot] > 0 ? slot : -1;
}

static void Review_StartDrawing(int client)
{
	sFrame[client] = 0;
	if (sDrawing[client] == null)
		sDrawing[client] = CreateTimer(0.18, Review_Draw, GetClientSerial(client), TIMER_REPEAT);
}

void Review_Refresh(int client, bool changed = false)
{
	if (changed) sReviewing[client] = false;
	if (sReviewing[client] || !IsClientInGame(client) || IsFakeClient(client)) return;
	SplitView view = view_as<SplitView>(Options_Value(client, Pref_View));
	sNumbers[client] = view == View_Numbered;
	int slot = Layout_For(GOKZ_GetCoreOption(client, Option_Mode));
	if (slot >= 0 && gCount[slot] && view != View_Off)
		Review_StartDrawing(client);
	else delete sDrawing[client];
}

static void Review_Enable(int client)
{
	sReviewing[client] = true;
	Review_StartDrawing(client);
}

// Stagger one polygon per tick of this timer so a long map cannot flood
// the viewer with temporary entities. Prioritize a just-visited marker.
public Action Review_Draw(Handle timer, int serial)
{
	int client = GetClientFromSerial(serial);
	if (!client || sDrawing[client] != timer) return Plugin_Stop;
	if (!IsClientInGame(client) || (sReviewing[client] && !Review_Authorized(client)))
	{
		sDrawing[client] = null;
		sReviewing[client] = false;
		sLast[client] = 0;
		if (IsClientInGame(client)) Review_Refresh(client);
		return Plugin_Stop;
	}
	// Bonus runs temporarily hide the main course. Resume when it is active.
	int slot = Review_Slot(client);
	if (slot < 0) return Plugin_Continue;

	float eye[3], distance[REVIEW_NEARBY];
	int nearby[REVIEW_NEARBY], count;
	GetClientEyePosition(client, eye);
	for (int i = 0; i < gCount[slot]; i++)
	{
		float d = GetVectorDistance(eye, gMarks[slot][i].center, true);
		if (d > 2048.0 * 2048.0) continue;
		if (sLast[client] == i + 1 && d < 384.0 * 384.0) d = -1.0;
		if (count == REVIEW_NEARBY && d >= distance[count - 1]) continue;
		if (count < REVIEW_NEARBY) count++;
		int j = count - 1;
		while (j > 0 && distance[j - 1] > d)
		{
			distance[j] = distance[j - 1];
			nearby[j] = nearby[j - 1];
			j--;
		}
		distance[j] = d;
		nearby[j] = i;
	}
	if (count > 0)
	{
		int frame = sFrame[client] % count;
		Outline_Draw(client, slot, nearby[frame], sBeam, sReviewing[client] || sNumbers[client]);
		sFrame[client] = (frame + 1) % count;
	}
	return Plugin_Continue;
}

public Action Review_View(int client, int args)
{
	if (!Review_Authorized(client)) return Plugin_Handled;
	char arg[16];
	if (args) GetCmdArg(1, arg, sizeof(arg));
	if (args > 1 || (args && !StrEqual(arg, "on", false) && !StrEqual(arg, "off", false)))
	{
		GOKZ_PrintToChat(client, true, "%t", "Split view usage");
		return Plugin_Handled;
	}
	bool enable = args ? StrEqual(arg, "on", false) : sDrawing[client] == null;
	int slot = Review_Slot(client);
	if (!enable)
	{
		Review_Reset(client);
		GOKZ_PrintToChat(client, true, "%t", "Split view off");
	}
	else if (slot < 0) GOKZ_PrintToChat(client, true, "%t", "Split unavailable");
	else
	{
		Review_Enable(client);
		GOKZ_PrintToChat(client, true, "%t", "Split view on", gCount[slot]);
	}
	return Plugin_Handled;
}

static int Review_Number(const char[] arg, int last, int count)
{
	if (StrEqual(arg, "next", false)) return last % count + 1;
	if (StrEqual(arg, "prev", false)) return last <= 1 ? count : last - 1;
	int number;
	if (!arg[0] || strlen(arg) > 2 || StringToIntEx(arg, number) != strlen(arg)) return 0;
	return number > 0 && number <= count ? number : 0;
}

static bool Review_Locked(int client)
{
	MoveType move = GetEntityMoveType(client);
	return !IsPlayerAlive(client) || (move != MOVETYPE_WALK && move != MOVETYPE_NOCLIP && move != MOVETYPE_LADDER)
		|| (GetEntityFlags(client) & FL_FROZEN) != 0 || GetEntPropEnt(client, Prop_Data, "m_hMoveParent") != -1
		|| (GetFeatureStatus(FeatureType_Native, "fnemotes_IsClientEmoting") == FeatureStatus_Available && fnemotes_IsClientEmoting(client))
		|| (GetFeatureStatus(FeatureType_Native, "GOKZ_SP_IsActive") == FeatureStatus_Available && GOKZ_SP_IsActive(client))
		|| (GetFeatureStatus(FeatureType_Native, "GOKZ_RC_GetStatus") == FeatureStatus_Available && GOKZ_RC_GetStatus(client) != RacerStatus_Available)
		|| (GetFeatureStatus(FeatureType_Native, "GOKZ_Fun_Race_IsRacer") == FeatureStatus_Available && GOKZ_Fun_Race_IsRacer(client))
		|| (GetFeatureStatus(FeatureType_Native, "GOKZ_Relay_IsRestoring") == FeatureStatus_Available && GOKZ_Relay_IsRestoring(client));
}

public Action Review_Visit(int client, int args)
{
	if (!Review_Authorized(client)) return Plugin_Handled;
	int slot = Review_Slot(client);
	if (slot < 0)
	{
		GOKZ_PrintToChat(client, true, "%t", "Split unavailable");
		return Plugin_Handled;
	}
	char arg[16] = "next";
	if (args) GetCmdArg(1, arg, sizeof(arg));
	int number = Review_Number(arg, sLast[client], gCount[slot]);
	if (args > 1 || !number)
	{
		GOKZ_PrintToChat(client, true, "%t", "Split visit usage", gCount[slot]);
		return Plugin_Handled;
	}
	if (GOKZ_GetTimerRunning(client) || GOKZ_GetPaused(client))
	{
		GOKZ_PrintToChat(client, true, "%t", "Split running");
		return Plugin_Handled;
	}
	if (Review_Locked(client))
	{
		GOKZ_PrintToChat(client, true, "%t", "Split locked");
		return Plugin_Handled;
	}
	float origin[3], angles[3];
	if (!Review_Viewpoint(gMarks[slot][number - 1], origin, angles))
	{
		GOKZ_PrintToChat(client, true, "%t", "Split blocked", number);
		return Plugin_Handled;
	}
	// A review must never stop, invalidate or advance an active run.
	if (!Review_Authorized(client) || Review_Slot(client) != slot || Review_Locked(client)
		|| GOKZ_GetTimerRunning(client) || GOKZ_GetPaused(client)) return Plugin_Handled;
	Detect_Break(client);
	TeleportPlayer(client, origin, angles, true, GetEntityMoveType(client) != MOVETYPE_NOCLIP);
	sLast[client] = number;
	// Preserve outlines-only when inspecting a marker.
	if (sDrawing[client] == null) Review_Enable(client);
	GOKZ_PrintToChat(client, true, "%t", "Split visited", number, gCount[slot]);
	return Plugin_Handled;
}
