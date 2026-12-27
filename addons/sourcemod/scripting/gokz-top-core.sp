#include <sourcemod>
#include <sdktools>
#include <clientprefs>
#include <SteamWorks>
#include "gokz-top-settings.inc"
#include "gokz-top-core/migration.sp"

#include "include/uuid.inc"
#include <json>

#include <gokz/top>

#pragma newdecls required
#pragma semicolon 1

#include <gokz>
#define GOKZ_TOP_VERSION GOKZ_VERSION
#define GOKZ_TOP_DEFAULT_API_BASE_URL "https://api.gokz.top"
#define GOKZ_TOP_MAX_URL_LENGTH 512
#define GOKZ_TOP_MAX_BODY_LENGTH 16384
#define GOKZ_TOP_MAX_PATH_LENGTH 512
#define GOKZ_TOP_CFG_FOLDER "sourcemod/gokz-top"
#define GOKZ_TOP_USER_AGENT "gokz-top-core/" ... GOKZ_TOP_VERSION

public Plugin myinfo =
{
	name = "GOKZ Top Core",
	author = "Cinyan10",
	description = "API wrapper and shared HTTP utilities for gokz-top plugins",
	version = GOKZ_TOP_VERSION,
	url = "https://gokz.top"
};

ConVar gCV_APIBaseURL;
ConVar gCV_APIKey;
ConVar gCV_RequestTimeout;
ConVar gCV_RetryCount;
ConVar gCV_RetryDelay;
ConVar gCV_Debug;
char gC_RequestPathBuffer[GOKZ_TOP_MAX_PATH_LENGTH];
char gC_RequestBodyBuffer[GOKZ_TOP_MAX_BODY_LENGTH];
char gC_RequestURLBuffer[GOKZ_TOP_MAX_URL_LENGTH];
GOKZTopLeaderboardDataState gI_LeaderboardState[MAXPLAYERS + 1][GOKZTOP_MODE_COUNT];
float gF_LeaderboardRating[MAXPLAYERS + 1][GOKZTOP_MODE_COUNT];
int gI_LeaderboardRank[MAXPLAYERS + 1][GOKZTOP_MODE_COUNT];
int gI_LeaderboardGlobalRank[MAXPLAYERS + 1][GOKZTOP_MODE_COUNT];
int gI_LeaderboardRegionalRank[MAXPLAYERS + 1][GOKZTOP_MODE_COUNT];
int gI_LeaderboardPoints[MAXPLAYERS + 1][GOKZTOP_MODE_COUNT];
char gC_LeaderboardRegion[MAXPLAYERS + 1][GOKZTOP_MODE_COUNT][8];
GlobalForward gH_OnLeaderboardDataFetched;

#pragma dynamic 524288
#include "gokz-top-core/players.sp"
#include "gokz-top-core/records.sp"
#include "gokz-top-core/service.sp"



// =====[ PLUGIN EVENTS ]=====

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int errMax)
{
	CreateNative("GOKZTop_ReadStats", Native_ReadStats);
	CreateNative("GOKZTop_InvalidateMap", Native_InvalidateMap);
	CreateNative("GOKZTop_GetCurrentMapTier", Native_GetCurrentMapTier);
	CreateNative("GOKZTop_PostJSON", Native_PostJSON);
	CreateNative("GOKZTop_GetHTTPConfig", Native_GetHTTPConfig);
	CreateNative("GOKZTop_RefreshLeaderboardData", Native_RefreshLeaderboardData);
	CreateNative("GOKZTop_GetLeaderboardDataState", Native_GetLeaderboardDataState);
	CreateNative("GOKZTop_IsLeaderboardDataLoaded", Native_IsLeaderboardDataLoaded);
	CreateNative("GOKZTop_IsLeaderboardDataPending", Native_IsLeaderboardDataPending);
	CreateNative("GOKZTop_HasLeaderboardDataError", Native_HasLeaderboardDataError);
	CreateNative("GOKZTop_GetRating", Native_GetRating);
	CreateNative("GOKZTop_GetRank", Native_GetRank);
	CreateNative("GOKZTop_GetGlobalRank", Native_GetGlobalRank);
	CreateNative("GOKZTop_HasRegionalRank", Native_HasRegionalRank);
	CreateNative("GOKZTop_GetRegionalRank", Native_GetRegionalRank);
	CreateNative("GOKZTop_GetRegionCode", Native_GetRegionCode);
	CreateNative("GOKZTop_GetPoints", Native_GetPoints);
	RegPluginLibrary("gokz-top-core");

	GOKZTopPlayers_AskPluginLoad2(late);

	return APLRes_Success;
}

public void OnPluginStart()
{
	gCV_APIBaseURL = CreateConVar("gokz_top_api_base_url", GOKZ_TOP_DEFAULT_API_BASE_URL,
		"Base URL for the gokz-top API, without a trailing slash.");
	gCV_RequestTimeout = CreateConVar("gokz_top_request_timeout", "10",
		"HTTP request timeout in seconds.", _, true, 1.0, true, 60.0);
	gCV_RetryCount = CreateConVar("gokz_top_retry_count", "2",
		"Number of retry attempts after the initial HTTP request fails.", _, true, 0.0, true, 5.0);
	gCV_RetryDelay = CreateConVar("gokz_top_retry_delay", "5.0",
		"Delay in seconds before retrying a failed HTTP request.", _, true, 1.0, true, 30.0);
	gCV_Debug = CreateConVar("gokz_top_debug", "0",
		"Log gokz-top HTTP request attempts and failures.", _, true, 0.0, true, 1.0);

	CreateAPIKeyConfigIfNotExists();
	if (!MigrateTopSettings(TOP_CONFIG_DIR))
		SetFailState("Cannot migrate GOKZ.TOP settings. Check cfg/sourcemod/gokz-top permissions and .settings-import");
	ApplyTopSettings();
	gCV_APIKey = CreateConVar("gokz_top_api_key", "",
		"Server group API key sent to authenticated gokz-top endpoints. Set in cfg/sourcemod/gokz-top/apikey.cfg.",
		FCVAR_PROTECTED);
	RegServerCmd("gokz_top_reload_api_key", Command_ReloadAPIKey,
		"Reload the server group API key from cfg/sourcemod/gokz-top/apikey.cfg.");
	LoadAPIKeyConfig();

	GOKZTopPlayers_OnPluginStart();
	GOKZTopRecords_OnPluginStart();
	InitService();

	gH_OnLeaderboardDataFetched = new GlobalForward(
		"GOKZTop_OnLeaderboardDataFetched",
		ET_Ignore,
		Param_Cell,
		Param_Cell,
		Param_Float,
		Param_Cell,
		Param_Cell,
		Param_Cell,
		Param_String);
}

public void OnAllPluginsLoaded()
{
	RetireTopPlugins();
	GOKZTopPlayers_OnAllPluginsLoaded();
	for (int client = 1; client <= MaxClients; client++)
	{
		gI_LastSummaryMode[client] = -1;
		PrintModeRecords(client);
	}
}

public void OnPluginEnd()
{
	GOKZTopPlayers_OnPluginEnd();
}

public void OnMapStart()
{
	ResetStatistics();
	gI_TierMapSerial++;
	gI_CurrentMapTier = 0;
	gI_NextTierRequest = 0;
	GOKZTopPlayers_OnMapStart();
}

public void OnConfigsExecuted()
{
	ApplyTopSettings();
	RefreshCurrentMapTier();
}

public void OnMapEnd()
{
	GOKZTopPlayers_OnMapEnd();
}

public void OnClientConnected(int client)
{
	ClearClientLeaderboardCache(client);
	GOKZTopRecords_OnClientConnected(client);
}

public void OnClientPostAdminCheck(int client)
{
	GOKZTopPlayers_OnClientPostAdminCheck(client);
	PrintModeRecords(client);
}

public void OnClientPutInServer(int client)
{
	GOKZTopPlayers_OnClientPutInServer(client);
}

public void OnClientDisconnect(int client)
{
	if (!IsFakeClient(client))
	{
		char steam[32];
		if (!GetClientAuthId(client, AuthId_SteamID64, steam, sizeof(steam)))
			strcopy(steam, sizeof(steam), gC_PlayerSteamID64[client]);
		if (steam[0]) InvalidateStats(steam, false);
		ClearClientPBStorage(client);
		ClearClientLeaderboardCache(client);
	}
	ClearPendingPBFinishes(client);
	GOKZTopPlayers_OnClientDisconnect(client);
}



// =====[ NATIVES ]=====

public int Native_PostJSON(Handle plugin, int numParams)
{
	GetNativeString(1, gC_RequestPathBuffer, sizeof(gC_RequestPathBuffer));

	int bodyLength;
	GetNativeStringLength(2, bodyLength);
	if (bodyLength >= GOKZ_TOP_MAX_BODY_LENGTH)
	{
		ThrowNativeError(SP_ERROR_NATIVE, "JSON body exceeds %d bytes", GOKZ_TOP_MAX_BODY_LENGTH - 1);
		return false;
	}

	GetNativeString(2, gC_RequestBodyBuffer, sizeof(gC_RequestBodyBuffer));

	return PostJSON(gC_RequestPathBuffer, gC_RequestBodyBuffer);
}

public int Native_RefreshLeaderboardData(Handle plugin, int numParams)
{
	return RefreshLeaderboardData(GetNativeCell(1), GetNativeCell(2));
}

public int Native_GetLeaderboardDataState(Handle plugin, int numParams)
{
	int client = GetNativeCell(1);
	int mode = NormalizeMode(GetNativeCell(2));
	if (!IsValidLeaderboardCacheSlot(client, mode))
	{
		return view_as<int>(GOKZTopLeaderboardData_Error);
	}

	return view_as<int>(gI_LeaderboardState[client][mode]);
}

public int Native_IsLeaderboardDataLoaded(Handle plugin, int numParams)
{
	int client = GetNativeCell(1);
	int mode = NormalizeMode(GetNativeCell(2));
	return IsValidLeaderboardCacheSlot(client, mode)
		&& gI_LeaderboardState[client][mode] == GOKZTopLeaderboardData_Loaded;
}

public int Native_IsLeaderboardDataPending(Handle plugin, int numParams)
{
	int client = GetNativeCell(1);
	int mode = NormalizeMode(GetNativeCell(2));
	return IsValidLeaderboardCacheSlot(client, mode)
		&& gI_LeaderboardState[client][mode] == GOKZTopLeaderboardData_Pending;
}

public int Native_HasLeaderboardDataError(Handle plugin, int numParams)
{
	int client = GetNativeCell(1);
	int mode = NormalizeMode(GetNativeCell(2));
	return IsValidLeaderboardCacheSlot(client, mode)
		&& gI_LeaderboardState[client][mode] == GOKZTopLeaderboardData_Error;
}

public int Native_GetRating(Handle plugin, int numParams)
{
	int client = GetNativeCell(1);
	int mode = NormalizeMode(GetNativeCell(2));
	if (!IsValidLeaderboardCacheSlot(client, mode))
	{
		return view_as<int>(0.0);
	}

	return view_as<int>(gF_LeaderboardRating[client][mode]);
}

public int Native_GetRank(Handle plugin, int numParams)
{
	int client = GetNativeCell(1);
	int mode = NormalizeMode(GetNativeCell(2));
	return IsValidLeaderboardCacheSlot(client, mode) ? gI_LeaderboardRank[client][mode] : 0;
}

public int Native_GetGlobalRank(Handle plugin, int numParams)
{
	int client = GetNativeCell(1);
	int mode = NormalizeMode(GetNativeCell(2));
	return IsValidLeaderboardCacheSlot(client, mode) ? gI_LeaderboardGlobalRank[client][mode] : 0;
}

public int Native_HasRegionalRank(Handle plugin, int numParams)
{
	int client = GetNativeCell(1);
	int mode = NormalizeMode(GetNativeCell(2));
	return IsValidLeaderboardCacheSlot(client, mode) && gI_LeaderboardRegionalRank[client][mode] > 0;
}

public int Native_GetRegionalRank(Handle plugin, int numParams)
{
	int client = GetNativeCell(1);
	int mode = NormalizeMode(GetNativeCell(2));
	return IsValidLeaderboardCacheSlot(client, mode) ? gI_LeaderboardRegionalRank[client][mode] : 0;
}

public int Native_GetRegionCode(Handle plugin, int numParams)
{
	int client = GetNativeCell(1);
	int mode = NormalizeMode(GetNativeCell(2));
	int maxLength = GetNativeCell(4);

	if (!IsValidLeaderboardCacheSlot(client, mode))
	{
		SetNativeString(3, "", maxLength);
		return 0;
	}

	SetNativeString(3, gC_LeaderboardRegion[client][mode], maxLength);
	return 0;
}

public int Native_GetPoints(Handle plugin, int numParams)
{
	int client = GetNativeCell(1);
	int mode = NormalizeMode(GetNativeCell(2));
	return IsValidLeaderboardCacheSlot(client, mode) ? gI_LeaderboardPoints[client][mode] : 0;
}



// =====[ API WRAPPER ]=====

bool PostSessionEvent(const char[] event, const char[] body)
{
	if (!IsValidSessionEvent(event))
	{
		LogError("[gokz-top-core] Invalid player-session event: %s", event);
		return false;
	}

	if (!HasAPIKey())
	{
		LogError("[gokz-top-core] Cannot post player-session event '%s': gokz_top_api_key is empty", event);
		return false;
	}

	char path[GOKZ_TOP_MAX_PATH_LENGTH];
	Format(path, sizeof(path), "/v1/player-sessions/%s", event);

	return PostJSON(path, body);
}

bool PostJSON(const char[] path, const char[] body)
{
	if (path[0] != '/')
	{
		LogError("[gokz-top-core] API path must begin with '/': %s", path);
		return false;
	}

	if (StrEqual(path, "/v1/servers/status"))
	{
		if (sSleeping || sStatusBusy || GetTime() < sStatusDue) return false;
		sStatusBusy = SendRequestFromPack(CreateRequestPack(path, body, 0));
		return sStatusBusy;
	}
	DataPack pack = CreateRequestPack(path, body, gCV_RetryCount.IntValue);
	return SendRequestFromPack(pack);
}

bool IsValidSessionEvent(const char[] event)
{
	return StrEqual(event, "connect")
		|| StrEqual(event, "heartbeat")
		|| StrEqual(event, "disconnect");
}

bool HasAPIKey()
{
	char apiKey[4];
	gCV_APIKey.GetString(apiKey, sizeof(apiKey));
	return apiKey[0] != '\0';
}

public Action Command_ReloadAPIKey(int args)
{
	LoadAPIKeyConfig();
	RetryPendingSessions();
	return Plugin_Handled;
}

void LoadAPIKeyConfig()
{
	char configPath[PLATFORM_MAX_PATH];
	Format(configPath, sizeof(configPath), "cfg/%s/apikey.cfg", GOKZ_TOP_CFG_FOLDER);

	File file = OpenFile(configPath, "r");
	if (file == null)
	{
		LogError("[gokz-top-core] Failed to read cfg/%s/apikey.cfg", GOKZ_TOP_CFG_FOLDER);
		return;
	}

	gCV_APIKey.SetString("");

	char line[256];
	while (!file.EndOfFile() && file.ReadLine(line, sizeof(line)))
	{
		TrimString(line);
		if (line[0] == '\0' || StrContains(line, "//", false) == 0)
		{
			continue;
		}

		if (!IsAPIKeyConVarCommand(line))
		{
			gCV_APIKey.SetString(line);
		}
		else
		{
			SetAPIKeyFromConVarCommand(line);
		}

		break;
	}

	delete file;
}

bool IsAPIKeyConVarCommand(const char[] line)
{
	char command[] = "gokz_top_api_key";
	int commandLength = strlen(command);
	if (StrContains(line, command, false) != 0)
	{
		return false;
	}

	return line[commandLength] == '\0'
		|| line[commandLength] == ' '
		|| line[commandLength] == '\t';
}

void SetAPIKeyFromConVarCommand(const char[] line)
{
	char command[] = "gokz_top_api_key";
	char apiKey[256];
	strcopy(apiKey, sizeof(apiKey), line[strlen(command)]);
	TrimString(apiKey);
	StripAPIKeyQuotes(apiKey);
	gCV_APIKey.SetString(apiKey);
}

void StripAPIKeyQuotes(char[] value)
{
	int length = strlen(value);
	if (length < 2 || value[0] != '"' || value[length - 1] != '"')
	{
		return;
	}

	value[length - 1] = '\0';
	for (int index = 1; index < length - 1; index++)
	{
		value[index - 1] = value[index];
	}
	value[length - 2] = '\0';
}

void CreateAPIKeyConfigIfNotExists()
{
	char configPath[PLATFORM_MAX_PATH];
	Format(configPath, sizeof(configPath), "cfg/%s/apikey.cfg", GOKZ_TOP_CFG_FOLDER);
	if (FileExists(configPath))
	{
		return;
	}

	char dirPath[PLATFORM_MAX_PATH];
	Format(dirPath, sizeof(dirPath), "cfg/%s", GOKZ_TOP_CFG_FOLDER);
	if (!DirExists(dirPath))
	{
		CreateDirectory(dirPath, 511);
	}

	File file = OpenFile(configPath, "w");
	if (file == null)
	{
		LogError("[gokz-top-core] Failed to create cfg/%s/apikey.cfg", GOKZ_TOP_CFG_FOLDER);
		return;
	}

	file.WriteLine("// This file was auto-generated by GOKZ Top Core.");
	file.WriteLine("// Server group API key used by server-side gokz-top plugins.");
	file.WriteLine("// Paste the API key from your gokz.top server group on the next non-comment line.");
	file.WriteLine("// Example: paste-your-server-group-api-key-here");
	file.WriteLine("// The old format, gokz_top_api_key \"your-key\", is still supported.");
	file.WriteLine("");
	file.WriteLine("");
	file.WriteLine("");
	delete file;
}



// =====[ LEADERBOARD PROFILE CACHE ]=====

bool RefreshLeaderboardData(int client, int mode)
{
	mode = NormalizeMode(mode);
	if (!IsValidLeaderboardCacheSlot(client, mode)
		|| !IsClientInGame(client)
		|| IsFakeClient(client))
	{
		return false;
	}

	if (gI_LeaderboardState[client][mode] == GOKZTopLeaderboardData_Pending)
	{
		return true;
	}

	char steamID64[32];
	if (!GetClientAuthId(client, AuthId_SteamID64, steamID64, sizeof(steamID64), true))
	{
		gI_LeaderboardState[client][mode] = GOKZTopLeaderboardData_Error;
		return false;
	}

	gI_LeaderboardState[client][mode] = GOKZTopLeaderboardData_Pending;

	DataPack pack = CreateLeaderboardRequestPack(GetClientUserId(client), mode, gCV_RetryCount.IntValue);
	return SendLeaderboardRequestFromPack(pack);
}

DataPack CreateLeaderboardRequestPack(int userID, int mode, int retriesRemaining)
{
	DataPack pack = new DataPack();
	pack.WriteCell(userID);
	pack.WriteCell(mode);
	pack.WriteCell(retriesRemaining);
	pack.WriteCell(sLeaderboardEpoch);
	return pack;
}

bool SendLeaderboardRequestFromPack(DataPack pack)
{
	int userID;
	int mode;
	int retriesRemaining;
	ReadLeaderboardRequestPack(pack, userID, mode, retriesRemaining);

	int client = GetClientOfUserId(userID);
	if (pack.ReadCell() != sLeaderboardEpoch || !IsValidLeaderboardCacheSlot(client, mode)
		|| !IsClientInGame(client)
		|| IsFakeClient(client))
	{
		delete pack;
		return false;
	}

	char steamID64[32];
	if (!GetClientAuthId(client, AuthId_SteamID64, steamID64, sizeof(steamID64), true))
	{
		gI_LeaderboardState[client][mode] = GOKZTopLeaderboardData_Error;
		delete pack;
		return false;
	}

	char scope[8];
	GetLeaderboardScopeForMode(mode, scope, sizeof(scope));

	char path[160];
	Format(path, sizeof(path), "/v1/leaderboards/players/%s?scope=%s", steamID64, scope);
	if (!BuildAPIURL(path, gC_RequestURLBuffer, sizeof(gC_RequestURLBuffer)))
	{
		gI_LeaderboardState[client][mode] = GOKZTopLeaderboardData_Error;
		delete pack;
		return false;
	}

	Handle request = SteamWorks_CreateHTTPRequest(k_EHTTPMethodGET, gC_RequestURLBuffer);
	if (request == null)
	{
		LogError("[gokz-top-core] Failed to create leaderboard request for client=%d mode=%d", client, mode);
		RetryLeaderboardOrDelete(userID, mode, retriesRemaining, "create-request");
		delete pack;
		return false;
	}

	SteamWorks_SetHTTPRequestContextValue(request, pack);
	SteamWorks_SetHTTPCallbacks(request, OnLeaderboardHTTPComplete);
	SteamWorks_SetHTTPRequestHeaderValue(request, "Accept", "application/json");
	SteamWorks_SetHTTPRequestHeaderValue(request, "X-Request-Origin", "gokz-top-core/" ... GOKZ_TOP_VERSION);
	SteamWorks_SetHTTPRequestHeaderValue(request, "User-Agent", GOKZ_TOP_USER_AGENT);
	SteamWorks_SetHTTPRequestUserAgentInfo(request, GOKZ_TOP_USER_AGENT);
	SteamWorks_SetHTTPRequestAbsoluteTimeoutMS(request, gCV_RequestTimeout.IntValue * 1000);

	if (gCV_Debug.BoolValue)
	{
		LogMessage("[gokz-top-core] GET %s retries_remaining=%d", path, retriesRemaining);
	}

	if (!SteamWorks_SendHTTPRequest(request))
	{
		LogError("[gokz-top-core] Failed to send leaderboard request client=%d mode=%d", client, mode);
		RetryLeaderboardOrDelete(userID, mode, retriesRemaining, "send-request");
		delete pack;
		delete request;
		return false;
	}

	return true;
}

public void OnLeaderboardHTTPComplete(Handle request, bool failure, bool requestSuccessful, EHTTPStatusCode statusCode, DataPack pack)
{
	int userID;
	int mode;
	int retriesRemaining;
	ReadLeaderboardRequestPack(pack, userID, mode, retriesRemaining);

	int client = GetClientOfUserId(userID);
	if (pack.ReadCell() != sLeaderboardEpoch || !IsValidLeaderboardCacheSlot(client, mode)
		|| !IsClientInGame(client)
		|| IsFakeClient(client))
	{
		delete pack;
		delete request;
		return;
	}

	if (!IsHTTPResponseOK(failure, requestSuccessful, statusCode))
	{
		if (ShouldRetryHTTPFailure(failure, requestSuccessful, statusCode))
		{
			RetryLeaderboardOrDelete(userID, mode, retriesRemaining, "http-complete");
		}
		else
		{
			gI_LeaderboardState[client][mode] = GOKZTopLeaderboardData_Error;
			LogError("[gokz-top-core] Leaderboard request failed client=%d mode=%d status=%d", client, mode, statusCode);
		}

		delete pack;
		delete request;
		return;
	}

	char body[GOKZ_TOP_MAX_BODY_LENGTH];
	if (!ReadHTTPResponseBody(request, body, sizeof(body)) || !ParseLeaderboardResponse(client, mode, body))
	{
		gI_LeaderboardState[client][mode] = GOKZTopLeaderboardData_Error;
		LogError("[gokz-top-core] Failed to parse leaderboard response client=%d mode=%d", client, mode);
		delete pack;
		delete request;
		return;
	}

	gI_LeaderboardState[client][mode] = GOKZTopLeaderboardData_Loaded;
	Call_OnLeaderboardDataFetched(client, mode);

	delete pack;
	delete request;
}

public Action Timer_RetryLeaderboardRequest(Handle timer, DataPack pack)
{
	SendLeaderboardRequestFromPack(pack);
	return Plugin_Stop;
}

void ReadLeaderboardRequestPack(DataPack pack, int &userID, int &mode, int &retriesRemaining)
{
	pack.Reset();
	userID = pack.ReadCell();
	mode = pack.ReadCell();
	retriesRemaining = pack.ReadCell();
}

void RetryLeaderboardOrDelete(int userID, int mode, int retriesRemaining, const char[] reason)
{
	int client = GetClientOfUserId(userID);
	if (retriesRemaining <= 0)
	{
		if (IsValidLeaderboardCacheSlot(client, mode))
		{
			gI_LeaderboardState[client][mode] = GOKZTopLeaderboardData_Error;
		}
		LogError("[gokz-top-core] Dropping leaderboard request userid=%d mode=%d reason=%s", userID, mode, reason);
		return;
	}

	DataPack retryPack = CreateLeaderboardRequestPack(userID, mode, retriesRemaining - 1);
	CreateTimer(gCV_RetryDelay.FloatValue, Timer_RetryLeaderboardRequest, retryPack);

	if (gCV_Debug.BoolValue)
	{
		LogMessage("[gokz-top-core] Queued leaderboard retry userid=%d mode=%d retries_remaining=%d reason=%s",
			userID, mode, retriesRemaining - 1, reason);
	}
}

bool ParseLeaderboardResponse(int client, int mode, const char[] body)
{
	float rating;
	int rank;
	int globalRank;
	int regionalRank;
	int points;
	char region[8];

	ExtractJsonFloat(body, "rating", rating);
	ExtractJsonInt(body, "rank", rank);
	ExtractJsonInt(body, "global_rank", globalRank);
	ExtractJsonInt(body, "rank_regional", regionalRank);
	ExtractJsonInt(body, "points", points);
	ExtractJsonString(body, "region", region, sizeof(region));

	gF_LeaderboardRating[client][mode] = rating;
	gI_LeaderboardRank[client][mode] = rank;
	gI_LeaderboardGlobalRank[client][mode] = globalRank;
	gI_LeaderboardRegionalRank[client][mode] = regionalRank;
	gI_LeaderboardPoints[client][mode] = points;
	strcopy(gC_LeaderboardRegion[client][mode], sizeof(gC_LeaderboardRegion[][]), region);
	return true;
}

void Call_OnLeaderboardDataFetched(int client, int mode)
{
	Call_StartForward(gH_OnLeaderboardDataFetched);
	Call_PushCell(client);
	Call_PushCell(mode);
	Call_PushFloat(gF_LeaderboardRating[client][mode]);
	Call_PushCell(gI_LeaderboardRank[client][mode]);
	Call_PushCell(gI_LeaderboardRegionalRank[client][mode]);
	Call_PushCell(gI_LeaderboardRegionalRank[client][mode] > 0);
	Call_PushString(gC_LeaderboardRegion[client][mode]);
	Call_Finish();
}

void ClearClientLeaderboardCache(int client)
{
	if (client <= 0 || client > MaxClients)
	{
		return;
	}

	for (int mode = 0; mode < GOKZTOP_MODE_COUNT; mode++)
	{
		gI_LeaderboardState[client][mode] = GOKZTopLeaderboardData_NotLoaded;
		gF_LeaderboardRating[client][mode] = 0.0;
		gI_LeaderboardRank[client][mode] = 0;
		gI_LeaderboardGlobalRank[client][mode] = 0;
		gI_LeaderboardRegionalRank[client][mode] = 0;
		gI_LeaderboardPoints[client][mode] = 0;
		gC_LeaderboardRegion[client][mode][0] = '\0';
	}
}

bool IsValidLeaderboardCacheSlot(int client, int mode)
{
	return client > 0 && client <= MaxClients && mode >= 0 && mode < GOKZTOP_MODE_COUNT;
}

int NormalizeMode(int mode)
{
	if (mode >= 0 && mode < GOKZTOP_MODE_COUNT)
	{
		return mode;
	}

	return -1;
}

void GetLeaderboardScopeForMode(int mode, char[] scope, int maxLength)
{
	switch (mode)
	{
		case GOKZTOP_MODE_VNL:
		{
			strcopy(scope, maxLength, "VNL");
		}
		case GOKZTOP_MODE_SKZ:
		{
			strcopy(scope, maxLength, "SKZ");
		}
		case GOKZTOP_MODE_OVR:
		{
			strcopy(scope, maxLength, "OVR");
		}
		default:
		{
			strcopy(scope, maxLength, "KZT");
		}
	}
}



// =====[ HTTP ]=====

DataPack CreateRequestPack(const char[] path, const char[] body, int retriesRemaining)
{
	DataPack pack = new DataPack();
	pack.WriteCell(sEndpointEpoch);
	pack.WriteString(path);
	pack.WriteString(body);
	pack.WriteCell(retriesRemaining);
	return pack;
}

bool SendRequestFromPack(DataPack pack)
{
	int retriesRemaining;
	if (!ReadRequestPack(pack, retriesRemaining))
	{
		delete pack;
		return false;
	}

	// A connect may first reach SteamWorks on a retry. Only its eventual
	// successful response permits heartbeats for this session.
	int client;
	if (StrEqual(gC_RequestPathBuffer, "/v1/player-sessions/connect"))
	{
		client = GetConnectClient(gC_RequestBodyBuffer);
		if (!client || !HasAPIKey())
		{
			if (client) gRegistration[client] = Registration_Unsent;
			delete pack;
			return false;
		}
	}

	bool queued;
	bool sent = DispatchPreparedRequest(pack, retriesRemaining, queued);
	if (client)
	{
		if (sent) gRegistration[client] = Registration_Dispatched;
		else if (!queued) gRegistration[client] = Registration_Failed;
		else if (gRegistration[client] != Registration_Dispatched) gRegistration[client] = Registration_Queued;
	}
	return sent || queued;
}

bool DispatchPreparedRequest(DataPack pack, int retriesRemaining, bool &queued)
{
	if (!BuildAPIURL(gC_RequestPathBuffer, gC_RequestURLBuffer, sizeof(gC_RequestURLBuffer)))
	{
		delete pack;
		return false;
	}

	EHTTPMethod method = GetHTTPMethodForPath(gC_RequestPathBuffer);
	Handle request = SteamWorks_CreateHTTPRequest(method, gC_RequestURLBuffer);
	if (request == null)
	{
		LogError("[gokz-top-core] Failed to create HTTP request for %s", gC_RequestPathBuffer);
		delete pack;
		queued = RetryOrDelete(gC_RequestPathBuffer, gC_RequestBodyBuffer, retriesRemaining, "create-request");
		return false;
	}

	SteamWorks_SetHTTPRequestContextValue(request, pack);
	SteamWorks_SetHTTPCallbacks(request, OnHTTPComplete);
	SteamWorks_SetHTTPRequestHeaderValue(request, "Accept", "application/json");
	SteamWorks_SetHTTPRequestHeaderValue(request, "Content-Type", "application/json");
	SteamWorks_SetHTTPRequestHeaderValue(request, "X-Request-Origin", "gokz-top-core/" ... GOKZ_TOP_VERSION);
	SteamWorks_SetHTTPRequestHeaderValue(request, "User-Agent", GOKZ_TOP_USER_AGENT);
	SteamWorks_SetHTTPRequestUserAgentInfo(request, GOKZ_TOP_USER_AGENT);
	SteamWorks_SetHTTPRequestRawPostBody(
		request,
		"application/json",
		gC_RequestBodyBuffer,
		strlen(gC_RequestBodyBuffer));
	SteamWorks_SetHTTPRequestAbsoluteTimeoutMS(request, gCV_RequestTimeout.IntValue * 1000);
	ApplyAuthHeaders(request);

	if (gCV_Debug.BoolValue)
	{
		LogMessage("[gokz-top-core] POST %s retries_remaining=%d", gC_RequestPathBuffer, retriesRemaining);
	}

	if (!SteamWorks_SendHTTPRequest(request))
	{
		LogError("[gokz-top-core] Failed to send HTTP request for %s", gC_RequestPathBuffer);
		delete pack;
		delete request;
		queued = RetryOrDelete(gC_RequestPathBuffer, gC_RequestBodyBuffer, retriesRemaining, "send-request");
		return false;
	}

	return true;
}

EHTTPMethod GetHTTPMethodForPath(const char[] path)
{
	if (StrEqual(path, "/v1/servers/status"))
	{
		return k_EHTTPMethodPUT;
	}

	return k_EHTTPMethodPOST;
}

public void OnHTTPComplete(Handle request, bool failure, bool requestSuccessful, EHTTPStatusCode statusCode, DataPack pack)
{
	int retriesRemaining;
	if (!ReadRequestPack(pack, retriesRemaining))
	{
		delete pack;
		delete request;
		return;
	}

	if (StrEqual(gC_RequestPathBuffer, "/v1/servers/status"))
	{
		sStatusBusy = false;
		if (IsHTTPResponseOK(failure, requestSuccessful, statusCode))
		{
			if (sStatusFailures) LogMessage("Server status reporting recovered");
			sStatusFailures = sStatusDue = 0;
		}
		else
		{
			if (!sStatusFailures) LogError("Server status failed (HTTP %d). Backing off", statusCode);
			sStatusFailures++;
			int delay = sStatusFailures >= 5 ? 60 : (2 << sStatusFailures);
			char retry[32];
			if (SteamWorks_GetHTTPResponseHeaderValue(request, "Retry-After", retry, sizeof(retry)) && StringToInt(retry) > delay) delay = StringToInt(retry);
			sStatusDue = GetTime() + delay;
		}
		delete request;
		delete pack;
		return;
	}
	int client;
	if (StrEqual(gC_RequestPathBuffer, "/v1/player-sessions/connect"))
	{
		client = GetConnectClient(gC_RequestBodyBuffer);
		if (!client)
		{
			delete pack;
			delete request;
			return;
		}
	}
	if (IsHTTPResponseOK(failure, requestSuccessful, statusCode))
	{
		if (client)
		{
			gRegistration[client] = Registration_Confirmed;
			char body[GOKZ_TOP_MAX_BODY_LENGTH];
			if (ReadHTTPResponseBody(request, body, sizeof(body))) HandleConnectResponse(body);
		}

		if (gCV_Debug.BoolValue)
		{
			LogMessage("[gokz-top-core] %s %s completed status=%d",
				StrEqual(gC_RequestPathBuffer, "/v1/servers/status") ? "PUT" : "POST",
				gC_RequestPathBuffer,
				statusCode);
		}

		delete pack;
		delete request;
		return;
	}

	LogHTTPFailure(request, gC_RequestPathBuffer, failure, requestSuccessful, statusCode, retriesRemaining);
	bool queued;
	if (ShouldRetryHTTPFailure(failure, requestSuccessful, statusCode))
	{
		queued = RetryOrDelete(gC_RequestPathBuffer, gC_RequestBodyBuffer, retriesRemaining, "http-complete");
	}
	else
	{
		LogError("[gokz-top-core] Dropping non-retryable request path=%s status=%d", gC_RequestPathBuffer, statusCode);
	}
	if (client && !queued) gRegistration[client] = Registration_Failed;

	delete pack;
	delete request;
}

int GetConnectClient(const char[] requestBody)
{
	char id[GOKZ_TOP_SESSION_ID_LENGTH];
	return ExtractJsonString(requestBody, "session_id", id, sizeof(id)) ? FindClientBySessionID(id) : 0;
}

public Action Timer_RetryRequest(Handle timer, DataPack pack)
{
	SendRequestFromPack(pack);
	return Plugin_Stop;
}

bool ReadRequestPack(DataPack pack, int &retriesRemaining)
{
	pack.Reset();
	// Requests can outlive a map, but must never cross API environments.
	if (pack.ReadCell() != sEndpointEpoch) return false;
	pack.ReadString(gC_RequestPathBuffer, sizeof(gC_RequestPathBuffer));
	pack.ReadString(gC_RequestBodyBuffer, sizeof(gC_RequestBodyBuffer));
	retriesRemaining = pack.ReadCell();
	return true;
}

bool RetryOrDelete(const char[] path, const char[] body, int retriesRemaining, const char[] reason)
{
	if (retriesRemaining <= 0)
	{
		LogError("[gokz-top-core] Dropping request path=%s reason=%s", path, reason);
		return false;
	}

	DataPack retryPack = CreateRequestPack(path, body, retriesRemaining - 1);
	if (CreateTimer(gCV_RetryDelay.FloatValue, Timer_RetryRequest, retryPack) == null)
	{
		delete retryPack;
		return false;
	}

	if (gCV_Debug.BoolValue)
	{
		LogMessage("[gokz-top-core] Queued retry path=%s retries_remaining=%d reason=%s",
			path, retriesRemaining - 1, reason);
	}
	return true;
}

bool IsHTTPResponseOK(bool failure, bool requestSuccessful, EHTTPStatusCode statusCode)
{
	return !failure
		&& requestSuccessful
		&& statusCode >= k_EHTTPStatusCode200OK
		&& statusCode < k_EHTTPStatusCode300MultipleChoices;
}

bool ShouldRetryHTTPFailure(bool failure, bool requestSuccessful, EHTTPStatusCode statusCode)
{
	return failure
		|| !requestSuccessful
		|| statusCode == k_EHTTPStatusCodeInvalid
		|| statusCode == k_EHTTPStatusCode408RequestTimeout
		|| statusCode == k_EHTTPStatusCode429TooManyRequests
		|| statusCode >= k_EHTTPStatusCode500InternalServerError;
}

void LogHTTPFailure(Handle request, const char[] path, bool failure, bool requestSuccessful, EHTTPStatusCode statusCode, int retriesRemaining)
{
	char response[512];
	response[0] = '\0';
	int responseSize;
	if (SteamWorks_GetHTTPResponseBodySize(request, responseSize) && responseSize > 0)
	{
		int responseLength = responseSize;
		if (responseLength >= sizeof(response))
		{
			responseLength = sizeof(response) - 1;
		}

		if (SteamWorks_GetHTTPResponseBodyData(request, response, responseLength))
		{
			response[responseLength] = '\0';
		}
		else
		{
			response[0] = '\0';
		}
	}

	LogError("[gokz-top-core] %s %s failed failure=%d request_successful=%d status=%d retries_remaining=%d response=%s",
		StrEqual(path, "/v1/servers/status") ? "PUT" : "POST",
		path,
		failure,
		requestSuccessful,
		statusCode,
		retriesRemaining,
		response);
}

void ApplyAuthHeaders(Handle request)
{
	char apiKey[256];
	gCV_APIKey.GetString(apiKey, sizeof(apiKey));
	TrimString(apiKey);
	if (apiKey[0] != '\0')
	{
		SteamWorks_SetHTTPRequestHeaderValue(request, "X-Server-Group-Key", apiKey);
	}
}

bool BuildAPIURL(const char[] path, char[] url, int maxLength)
{
	char baseURL[512];
	gCV_APIBaseURL.GetString(baseURL, sizeof(baseURL));
	if (GOKZTop_BuildAPIURL(baseURL, path, url, maxLength)) return true;
	LogError("[gokz-top-core] Cannot build API URL for %s", path);
	return false;
}

bool ReadHTTPResponseBody(Handle request, char[] out, int maxLength)
{
	out[0] = '\0';

	int size;
	if (!SteamWorks_GetHTTPResponseBodySize(request, size) || size <= 0)
	{
		return false;
	}

	if (size >= maxLength)
	{
		size = maxLength - 1;
	}

	bool ok = SteamWorks_GetHTTPResponseBodyData(request, out, size);
	out[size] = '\0';
	return ok;
}

bool FindJsonValueStart(const char[] json, const char[] key, int &pos)
{
	char pattern[64];
	Format(pattern, sizeof(pattern), "\"%s\"", key);

	int keyPos = StrContains(json, pattern, false);
	if (keyPos == -1)
	{
		return false;
	}

	pos = keyPos + strlen(pattern);
	while (json[pos] != '\0' && json[pos] != ':')
	{
		pos++;
	}

	if (json[pos] != ':')
	{
		return false;
	}

	pos++;
	while (json[pos] == ' ' || json[pos] == '\t' || json[pos] == '\r' || json[pos] == '\n')
	{
		pos++;
	}

	return json[pos] != '\0';
}

bool ExtractJsonInt(const char[] json, const char[] key, int &value)
{
	value = 0;

	int pos;
	if (!FindJsonValueStart(json, key, pos)
		|| StrContains(json[pos], "null", false) == 0)
	{
		return false;
	}

	char buffer[32];
	int outPos;
	while (json[pos] != '\0' && outPos < sizeof(buffer) - 1)
	{
		char c = json[pos];
		if ((c < '0' || c > '9') && c != '-')
		{
			break;
		}
		buffer[outPos++] = c;
		pos++;
	}
	buffer[outPos] = '\0';

	if (outPos == 0)
	{
		return false;
	}

	value = StringToInt(buffer);
	return true;
}

bool ExtractJsonFloat(const char[] json, const char[] key, float &value)
{
	value = 0.0;

	int pos;
	if (!FindJsonValueStart(json, key, pos)
		|| StrContains(json[pos], "null", false) == 0)
	{
		return false;
	}

	char buffer[32];
	int outPos;
	while (json[pos] != '\0' && outPos < sizeof(buffer) - 1)
	{
		char c = json[pos];
		if ((c < '0' || c > '9') && c != '-' && c != '.')
		{
			break;
		}
		buffer[outPos++] = c;
		pos++;
	}
	buffer[outPos] = '\0';

	if (outPos == 0)
	{
		return false;
	}

	value = StringToFloat(buffer);
	return true;
}

bool ExtractJsonString(const char[] json, const char[] key, char[] out, int maxLength)
{
	out[0] = '\0';

	int pos;
	if (!FindJsonValueStart(json, key, pos)
		|| json[pos] != '"')
	{
		return false;
	}

	pos++;
	int outPos;
	while (json[pos] != '\0')
	{
		char c = json[pos++];
		if (c == '"')
		{
			out[outPos] = '\0';
			return true;
		}

		if (outPos >= maxLength - 1)
		{
			break;
		}

		if (c == '\\' && json[pos] != '\0')
		{
			c = json[pos++];
		}

		out[outPos++] = c;
	}

	out[outPos] = '\0';
	return false;
}

public any Native_GetHTTPConfig(Handle plugin, int numParams)
{
	char baseURL[512], apiKey[256];
	gCV_APIBaseURL.GetString(baseURL, sizeof(baseURL));
	gCV_APIKey.GetString(apiKey, sizeof(apiKey));
	SetNativeString(1, baseURL, GetNativeCell(2));
	SetNativeString(3, apiKey, GetNativeCell(4));
	return 0;
}
