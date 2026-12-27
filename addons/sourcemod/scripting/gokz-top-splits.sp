#include <sourcemod>
#include <clientprefs>
#include <sdktools>
#include <sdkhooks>
#include <movementapi>
#include <gokz/core>
#include <gokz/localdb>
#include <json>

#undef REQUIRE_PLUGIN
#include <gokz/racing>
#include <gokz/top>
#define REQUIRE_PLUGIN

#pragma newdecls required
#pragma semicolon 1
#pragma dynamic 524288

// The official LocalDB ABI predates AXE's UUID extension.
#if !defined GOKZ_DB_TIME_GUID_MAX
native int GOKZ_DB_GetRunGUID(int client, char[] guid);
#endif
native bool GOKZ_Relay_IsResumed(int client);
native bool GOKZ_Relay_IsRestoring(int client);
native bool GOKZ_SP_IsActive(int client);
native bool GOKZ_Fun_Race_IsRacer(int client);
native bool fnemotes_IsClientEmoting(int client);

#define MAX_SPLITS 64
#define MAX_POINTS 24
#define SPLIT_MISSING -2147483647
#define PAYLOAD_SIZE 4096

public Plugin myinfo =
{
	name = "GOKZ.TOP Course Splits",
	author = "KZCharm",
	description = "Versioned course splits and GOKZ.TOP personal best comparisons",
	version = "0.6.2",
	url = "https://gokz.top"
};

enum SplitKind { Split_Gate, Split_Landing, Split_Teleport };
enum struct SplitMarker
{
	SplitKind kind;
	int count;
	float xyz[MAX_POINTS * 3];
	float center[3];
	bool flat;
	int axis;
	int sign;
	int hammer;
	char destination[128];
	char key[32];
	int version;
}

enum struct SplitRun
{
	bool active;
	int slot;
	int mode;
	int style;
	int next;
	int serial;
	int finishTick;
	int arrival[MAX_SPLITS + 1];
	char guid[45];
	char watermark[24];
}
SplitRun gRun[MAXPLAYERS + 1];
int gMapEpoch, gCourseID;
char gBspHash[65], gSeedId[37], gSeedJson[65536];
int gSeedMode, gSeedRevision, gSeedTiming;
bool gSeedEnabled, gMapStarted;

#include "gokz-top-splits/site.sp"
#include "gokz-top-splits/database.sp"
#include "gokz-top-splits/layout.sp"
#include "gokz-top-splits/detection.sp"
#include "gokz-top-splits/options.sp"
#include "gokz-top-splits/display.sp"
#include "gokz-top-splits/personal_best.sp"
#include "gokz-top-splits/records.sp"
#include "gokz-top-splits/api.sp"
#include "gokz-top-splits/sound.sp"
#include "gokz-top-splits/timing.sp"
#include "gokz-top-splits/viewpoint.sp"
#include "gokz-top-splits/outline.sp"
#include "gokz-top-splits/review.sp"

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int errMax)
{
	RegPluginLibrary("gokz-top-splits");
	CreateNative("GOKZTop_GetRunSplits", Native_GetRunSplits);
	MarkNativeAsOptional("GOKZTop_GetHTTPConfig");
	MarkNativeAsOptional("GOKZ_DB_GetRunGUID");
	MarkNativeAsOptional("GOKZ_Relay_IsResumed");
	MarkNativeAsOptional("GOKZ_Relay_IsRestoring");
	MarkNativeAsOptional("GOKZ_SP_IsActive");
	MarkNativeAsOptional("GOKZ_Fun_Race_IsRacer");
	MarkNativeAsOptional("fnemotes_IsClientEmoting");
	return APLRes_Success;
}

public void OnPluginStart()
{
	LoadTranslations("gokz-top-splits.phrases");
	RegConsoleCmd("sm_splits", Command_Splits, "Open your split settings.");
	HookEvent("player_spawn", Split_Spawn);
	Records_Init();
	Split_InitHud();
	Review_Init();
	for (int client = 1; client <= MaxClients; client++)
		if (IsClientInGame(client)) OnClientPutInServer(client);
}

public void OnAllPluginsLoaded()
{
	TopMenu menu = GOKZ_GetOptionsTopMenu();
	if (menu != null) GOKZ_OnOptionsMenuReady(menu);
	if (gDB == null) SplitDB_Connect();
	if (gMapStarted) SplitDB_Map();
}

public void OnMapStart()
{
	gMapStarted = true;
	Layout_Clear();
	Layout_Seed();
	Site_Start();
	Review_Map();
	Sound_Map();
	Detect_Map();
	if (gDB != null) SplitDB_Map();
}

public void OnMapEnd()
{
	gMapStarted = false;
	Site_Stop();
	Layout_Clear();
}

public void OnPluginEnd()
{
	SplitDB_Close();
}

public void GOKZ_DB_OnDatabaseConnect(DatabaseType dbType)
{
	Layout_Clear();
	SplitDB_Connect();
	if (gMapStarted) SplitDB_Map();
}

public void GOKZ_DB_OnMapSetup(int mapID)
{
	if (!gMapStarted) return;
	Layout_Clear();
	SplitDB_Map();
}

void Split_Loaded()
{
	for (int i = 0; i <= MODE_COUNT; i++)
	{
		if (!gEnabled[i]) continue;
		LogMessage("Main course %d ready, layout %s, mode %d, %d timed sections",
			gCourseID, gLayoutId[i], i - 1, gCount[i] + 1);
	}
	for (int client = 1; client <= MaxClients; client++)
	{
		if (!IsClientInGame(client)) continue;
		Review_Refresh(client);
		PB_Load(client);
	}
}

public void GOKZ_DB_OnClientSetup(int client, int steamID, bool cheater)
{
	PB_Load(client);
}

public void OnClientPutInServer(int client)
{
	Split_Cancel(client);
	PB_Clear(client);
	Detect_Client(client);
	Review_Refresh(client);
	PB_Load(client);
}

public void OnClientDisconnect(int client)
{
	Review_Reset(client);
	Split_Cancel(client);
	PB_Clear(client);
}

public void GOKZ_OnOptionChanged(int client, const char[] option, any value)
{
	if (client < 1 || client > MaxClients) return;
	if (Options_VisualChanged(option))
	{
		Review_Refresh(client, true);
		return;
	}
	if (!StrEqual(option, gC_CoreOptionNames[Option_Mode]) && !StrEqual(option, gC_CoreOptionNames[Option_Style])) return;
	Review_Reset(client);
	Review_Refresh(client);
	Split_Cancel(client);
	PB_Clear(client);
	if (IsClientInGame(client)) RequestFrame(PB_Refresh, GetClientSerial(client));
}

public void Split_Spawn(Event event, const char[] name, bool dontBroadcast)
{
	int client = GetClientOfUserId(event.GetInt("userid"));
	if (client) Detect_Break(client);
}

public void GOKZ_OnCountedTeleport_Post(int client) { Detect_Break(client); }
public void GOKZ_OnUndoTeleport_Post(int client) { Detect_Break(client); }
public void GOKZ_OnTeleportToCheckpoint_Post(int client) { Detect_Break(client); }
public void GOKZ_OnTimerStopped(int client) { Split_Cancel(client); }
public void GOKZ_OnRunInvalidated(int client) { Split_Cancel(client); }
