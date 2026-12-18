#include <sourcemod>
#include "gokz-top-settings.inc"
#include <sdktools>
#include <SteamWorks>
#include <json>

#include <gokz/core>

#if !defined REQUIRE_PLUGIN
 #define REQUIRE_PLUGIN
#endif
#include <gokz/top>
#undef REQUIRE_PLUGIN

#include <gokz/jumpstats>
#include <gokz/replays>
#include <uuid>

#pragma newdecls required
#pragma semicolon 1

#define GOKZ_TOP_REPLAYS_VERSION GOKZ_VERSION
#define GOKZ_TOP_REPLAYS_USER_AGENT "gokz-top-jumpstats/" ... GOKZ_TOP_REPLAYS_VERSION
#define GOKZ_TOP_REPLAYS_MAX_URL_LENGTH 512
#define GOKZ_TOP_REPLAYS_MAX_PATH_LENGTH 512
#define GOKZ_TOP_REPLAYS_MAX_RESPONSE_LENGTH 1024
#define GOKZ_TOP_REPLAY_MAGIC 0x676F6B7A
#define GOKZ_TOP_REPLAY_FORMAT_VERSION 2

enum struct JumpReplayUploadHeader
{
	char steamID64[32];
	char mode[8];
	char jumpType[8];
	char distanceText[32];
	int timestamp;
	int account;
	int modeIndex;
	int typeIndex;
	int block;
	float distance;
}

public Plugin myinfo =
{
	name = "GOKZ Top Jumpstats",
	author = "Cinyan10",
	description = "Jump personal bests and replay uploads",
	version = GOKZ_TOP_REPLAYS_VERSION,
	url = "https://gokz.top"
};

ConVar gCV_RequestTimeout;
ConVar gCV_Hibernate, gJumpEnabled;
char gSpool[PLATFORM_MAX_PATH], gEnvironment[512], gKey[256], gActiveEnvironment[512];
int gAttempts, gNextPoll;
char gActiveID[UUID_STRING_LENGTH];
bool gBusy, gHibernating, gOwnsCopy;
Handle gActiveRequest;
ArrayList gPendingLandings;
char gActivePath[PLATFORM_MAX_PATH];

#include "gokz-top-jumpstats/header.sp"
#include "gokz-top-jumpstats/helpers.sp"
#include "gokz-top-jumpstats/reports.sp"
#include "gokz-top-queue.inc"
#include "gokz-top-jumpstats/queue.sp"
#include "gokz-top-jumpstats/landing.sp"
#include "gokz-top-jumpstats/events.sp"
#include "gokz-top-jumpstats/http.sp"

public void OnPluginStart()
{
	BuildPath(Path_SM, gSpool, sizeof(gSpool), "data/gokz-top-replays");
	CreateDirectory(gSpool, 448);
	QueueInit();
	gJumpEnabled = CreateConVar("gokz_top_jumpstats_enabled", "1", "Enable jump reports and uploads.");
	ApplyTopSettings("gokz_top_jumpstats_");
	gCV_Hibernate = FindConVar("sv_hibernate_when_empty");
	CreateTimer(0.5, TimerWorker, _, TIMER_REPEAT);
	LogMessage("[gokz-top-jumpstats] version=%s uploads=event-driven queue=files", GOKZ_TOP_REPLAYS_VERSION);
}

public void OnAllPluginsLoaded()
{
	gCV_RequestTimeout = FindConVar("gokz_top_request_timeout");
}

public void OnPluginEnd()
{
	// An unfinished claim expires even if this process exits abruptly.
	FlushLandings(true);
	delete gActiveRequest;
	delete gQueueListing;
}

public Action TimerWorker(Handle timer)
{
	FlushLandings();
	UpdateWorkerSleep(gCV_Hibernate != null && gCV_Hibernate.BoolValue, GetClientCount(true));
	if (gJumpEnabled.BoolValue && !gHibernating && !gBusy && GetTime() >= gNextPoll && RefreshEnvironment())
	{
		QueueTick();
	}
	return Plugin_Continue;
}

bool RefreshEnvironment()
{
	GOKZTop_GetHTTPConfig(gEnvironment, sizeof(gEnvironment), gKey, sizeof(gKey));
	TrimString(gEnvironment);
	int length = strlen(gEnvironment);
	if (length && gEnvironment[length - 1] == '/') gEnvironment[length - 1] = '\0';
	return gEnvironment[0] != 0 && gKey[0] != 0;
}

public void GOKZ_JS_OnLanding(Jump jump)
{
	if (!IsValidUploadClient(jump.jumper) || !IsRetainableJumpType(jump.type)) return;
	int mode = GOKZ_GetCoreOption(jump.jumper, Option_Mode);
	if (mode >= 0 && mode < MODE_COUNT && GOKZ_GetCoreOption(jump.jumper, Option_Style) == 0)
	{
		RememberLanding(jump, mode);
	}
}

public void GOKZ_RP_OnJumpReplaySaved(int client, const char[] jumpID, const char[] filePath)
{
	if (gJumpEnabled.BoolValue && RefreshEnvironment()) QueueSavedJump(jumpID, filePath);
}

void UpdateWorkerSleep(bool enabled, int clients)
{
	gHibernating = enabled && clients == 0;
}

public void OnServerEnterHibernation()
{
	gHibernating = true;
}

public void OnServerExitHibernation()
{
	gHibernating = false;
	gNextPoll = 0;
}
