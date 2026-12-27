// Development server only. Exercise the real send path without posting to the API.
#include <sourcemod>
#include <SteamWorks>
#include <gokz/core>
#include <gokz/top>
#undef REQUIRE_PLUGIN
#include <GlobalAPI>

#define OnPluginStart Unused_OnPluginStart
#define OnAllPluginsLoaded Unused_OnAllPluginsLoaded
#define OnMapStart Unused_OnMapStart
#define OnMapEnd Unused_OnMapEnd
#define OnLibraryAdded Unused_OnLibraryAdded
#define OnLibraryRemoved Unused_OnLibraryRemoved
#define GOKZTop_GetServerSteamID TestServerID
#define GetCurrentMap TestCurrentMap
#define SteamWorks_IsConnected TestConnected
#define GlobalAPI_IsInit TestGlobalReady
#define GlobalAPI_GetModes TestGetModes
#define GOKZTop_PostJSON CapturePost
#define LogError CaptureError
#include "gokz-top-servers.sp"
#undef OnPluginStart
#undef GOKZTop_GetServerSteamID
#undef SteamWorks_IsConnected

bool gAuthenticated;
bool gConnected;
char gTestMap[64] = "kz_default";
int gPosts;
int gWarnings;
bool gReady;
int gModeRequests;

bool TestGlobalReady()
{
	return gReady;
}

bool TestGetModes(OnAPICallFinished callback)
{
	if (callback == INVALID_FUNCTION) SetFailState("Mode check has no completion handler");
	gModeRequests++;
	return false;
}

bool TestConnected()
{
	return gConnected;
}

int TestCurrentMap(char[] buffer, int maxLength)
{
	return strcopy(buffer, maxLength, gTestMap);
}

bool TestServerID(char[] buffer, int maxLength)
{
	if (!gAuthenticated) return false;
	strcopy(buffer, maxLength, "85568392920000001");
	return true;
}

bool CapturePost(const char[] path, const char[] body)
{
	if (!StrEqual(path, GOKZ_TOP_STATUS_PATH) || StrContains(body, "\"server_steamid64\":\"85568392920000001\"") == -1)
	{
		SetFailState("Missing authenticated identity");
	}
	char expected[96];
	Format(expected, sizeof(expected), "\"map\":\"%s\"", gTestMap);
	if (StrContains(body, expected) == -1) SetFailState("Stale map in heartbeat");
	gPosts++;
	return true;
}

void CaptureError(const char[] format, any ...)
{
	char message[256];
	VFormat(message, sizeof(message), format, 2);
	if (StrContains(message, "Server heartbeat payload exceeded 16383 bytes") == -1)
	{
		SetFailState("Unexpected error: %s", message);
	}
	gWarnings++;
}

public void OnPluginStart()
{
	char identity[32];
	if (!SteamWorks_IsConnected() || !GOKZTop_GetServerSteamID(identity, sizeof(identity)))
	{
		SetFailState("Development server has no Steam identity");
	}
	PrintToServer("[heartbeat-auth-test] engine SteamID64=%s", identity);
	FindRequiredConVars();
	gStatusEnabled = FindConVar("gokz_top_servers_enabled");
	strcopy(gC_PublicIP, sizeof(gC_PublicIP), "192.0.2.1");
	gI_PublicIPLastRefresh = GetTime();
	gMapActive = true;

	// Force the optional mode service through late startup without calling a
	// real global plugin. Stay Steam-disconnected during the simulated checks.
	gB_GlobalAPIAvailable = gB_GokzGlobalAvailable = true;
	RefreshGlobalStatus();
	if (gModeRequests || !gI_GlobalLastRefresh) SetFailState("Uninitialized mode lookup");
	gReady = true;
	Timer_SendHeartbeat(null);
	if (gModeRequests) SetFailState("Global check ignored the refresh interval");
	gI_GlobalLastRefresh -= GOKZ_TOP_GLOBAL_REFRESH_INTERVAL;
	gStatusSleeping = true;
	Timer_SendHeartbeat(null);
	if (gModeRequests) SetFailState("Mode check during hibernation");
	gStatusSleeping = false;
	Timer_SendHeartbeat(null);
	if (gModeRequests != 1 || gB_GlobalRefreshInFlight) SetFailState("Global check did not resume");
	Timer_SendHeartbeat(null);
	if (gModeRequests != 1) SetFailState("Failed mode lookup retried too soon");
	gB_GlobalAPIAvailable = gB_GokzGlobalAvailable = false;

	SendServerHeartbeat();
	if (gWarnings || gPosts) SetFailState("Startup must wait silently");
	gConnected = true;
	SendServerHeartbeat();
	if (gWarnings || gPosts) SetFailState("Missing engine identity must wait silently");
	gAuthenticated = true;
	SendServerHeartbeat();
	if (gWarnings || gPosts != 1) SetFailState("First authenticated heartbeat failed");
	gAuthenticated = false;
	SendServerHeartbeat();
	if (gWarnings || gPosts != 1) SetFailState("Lost authentication must pause reporting");
	gAuthenticated = true;
	SendServerHeartbeat();
	if (gWarnings || gPosts != 2) SetFailState("Reporting did not resume");
	gConnected = false;
	SendServerHeartbeat();
	if (gWarnings || gPosts != 2) SetFailState("Disconnected with a cached ID");
	gConnected = true;
	Unused_OnMapEnd();
	SendServerHeartbeat();
	if (gWarnings || gPosts != 2) SetFailState("Heartbeat during map transition");
	gMapActive = true;
	strcopy(gTestMap, sizeof(gTestMap), "workshop/2824447327/kz_tranquillity");
	SendServerHeartbeat();
	SendServerHeartbeat();
	if (gWarnings || gPosts != 4) SetFailState("New map was not reported");

	static char body[GOKZ_TOP_STATUS_BODY_LENGTH];
	for (int i = 0; i < sizeof(body) - 2; i++) body[i] = 'x';
	body[sizeof(body) - 2] = '\0';
	if (!AppendJSONString(body, sizeof(body), "}") || gWarnings) SetFailState("Exact fit rejected");
	if (AppendJSONString(body, sizeof(body), "x") || gWarnings != 1) SetFailState("Overflow warning missing");
	PrintToServer("[heartbeat-auth-test] PASS");
}
