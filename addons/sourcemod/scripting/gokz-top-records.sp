#include <sourcemod>
#include "gokz-top-settings.inc"
#include <sdktools>
#include <SteamWorks>
#include <json>
#include "include/uuid.inc"
#include <gokz/core>
#undef REQUIRE_PLUGIN
#include <gokz/replays>
#include <gokz/anticheat>
#include <gokz/relay>
#include <gokz/top-splits>
#include <GlobalAPI>
#define REQUIRE_PLUGIN
#include <gokz/top>

#pragma newdecls required
#pragma semicolon 1
#pragma dynamic 524288

native int GOKZ_DB_GetRunGUID(int client, char guid[37]);

public Plugin myinfo =
{
	name = "GOKZ Top Records",
	author = "KZCharm",
	description = "Durable direct records and replay uploads to gokz.top",
	version = GOKZ_VERSION,
	url = "https://gokz.top"
};

ConVar gRecordsEnabled;
GlobalForward gH_OnRecordAccepted;
GlobalForward gH_OnRecordCheck;
ConVar gCV_Server, gCV_ReplayTimeout;
bool gFreshMap, gLateMap, gBusy, gRun[MAXPLAYERS + 1], gValid[MAXPLAYERS + 1];
int gMode[MAXPLAYERS + 1], gVersion[MAXPLAYERS + 1];
char gGUID[MAXPLAYERS + 1][37], gEnvironment[MAXPLAYERS + 1][512], gServer[MAXPLAYERS + 1][37];
char gSpool[PLATFORM_MAX_PATH], gLastStatus[256], gAuthKey[256];
char gModeNames[][] = {"VNL", "SKZ", "KZT", "NKZ"};

#include "gokz-top-records/validation.sp"
#include "gokz-top-queue.inc"
#include "gokz-top-records/queue.sp"
#include "gokz-top-records/eligibility.sp"
#include "gokz-top-records/capture.sp"
#include "gokz-top-records/http.sp"
#include "gokz-top-records/forwards.sp"
#include "gokz-top-records/replays.sp"
#include "gokz-top-records/reconciliation.sp"
#include "gokz-top-records/commands.sp"
#include "gokz-top-records/relay.sp"

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int errMax)
{
	CreateNative("GOKZTop_GetRecordsStatus", Native_GetRecordsStatus);
	CreateNative("GOKZTop_CheckRecordStart", Native_CheckRecordStart);
	MarkNativeAsOptional("GOKZ_DB_GetRunGUID");
	gFreshMap = !late;
	gLateMap = late;
	return APLRes_Success;
}

public void OnPluginStart()
{
	gH_OnRecordCheck = new GlobalForward("GOKZTop_OnRecordStartChecked", ET_Ignore, Param_Cell, Param_Cell, Param_Cell);
	gH_OnRecordAccepted = new GlobalForward("GOKZTop_OnRecordAccepted", ET_Ignore, Param_String, Param_String, Param_String, Param_Cell, Param_Cell, Param_Float, Param_Cell, Param_String);
	gCV_Server = CreateConVar("gokz_top_records_server_id", "", "Deprecated: previous server UUID, used only to drain legacy queued jobs. New runs use the authenticated server SteamID.");
	CreateConVar("gokz_top_records_spool_gib", "10", "Deprecated: only reusable and temporary stock replay paths require private snapshots.", _, true, 0.0);
	gCV_ReplayTimeout = CreateConVar("gokz_top_records_replay_timeout", "900", "Total replay upload deadline in seconds; metadata requests retain their 60-second deadline.", _, true, 60.0, true, 3600.0);
	BuildPath(Path_SM, gSpool, sizeof(gSpool), "data/gokz-top-records");
	CreateDirectory(gSpool, 448);
	gRecordsEnabled = CreateConVar("gokz_top_records_enabled", "1", "Enable run submissions.");
	ApplyTopSettings("gokz_top_records_");
	Queue_Init();
	Eligibility_Init();
	Validation_Init();
	Relay_Init();
	RegConsoleCmd("sm_topcheck", Command_Check);
	RegConsoleCmd("sm_tc", Command_Check);
	CreateTimer(1.0, Timer_Worker, _, TIMER_REPEAT);
}

public void OnMapStart()
{
	Eligibility_PrefetchCurrent();
	if (gLateMap)
	{
		gLateMap = false;
		return;
	}
	gFreshMap = true;
	for (int client = 1; client <= MaxClients; client++)
	{
		gRun[client] = false;
		Relay_ResetClient(client);
	}
}

public void OnClientDisconnect(int client)
{
	Relay_ResetClient(client);
	gRun[client] = false;
}

public void OnLibraryRemoved(const char[] name)
{
	Relay_OnLibraryRemoved(name);
	if (StrEqual(name, "gokz-anticheat") || StrEqual(name, "gokz-core") || StrEqual(name, "movementapi"))
	{
		gFreshMap = false;
		InvalidateAll();
	}
}

public int Native_GetRecordsStatus(Handle plugin, int numParams)
{
	JSON_Object body = new JSON_Object();
	body.SetBool("plugins_valid", LibraryExists("gokz-anticheat") && LibraryExists("movementapi"));
	body.SetBool("settings_enforcer_valid", gFreshMap && ServerSettingsValid());
	char map[PLATFORM_MAX_PATH], path[PLATFORM_MAX_PATH];
	GetCurrentMap(map, sizeof(map));
	Format(path, sizeof(path), "maps/%s.bsp", map);
	int size = FileSize(path, true);
	body.SetInt("bsp_size", size > 0 ? size : 0);
	JSON_Object versions = new JSON_Object();
	for (int mode = 0; mode < 4; mode++)
	{
		if (mode == 3 && FindPluginByFile("gokz-mode-noperfkz.smx") == null) continue;
		if (GOKZ_GetModeLoaded(mode)) versions.SetInt(gModeNames[mode], GOKZ_GetModeVersion(mode));
	}
	body.SetObject("mode_versions", versions);
	char encoded[512];
	json_encode(body, encoded, sizeof(encoded));
	SetNativeString(1, encoded, GetNativeCell(2));
	body.Cleanup();
	delete body;
	return true;
}
