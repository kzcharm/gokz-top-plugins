// csgotest only: production parser and ban handler with synthetic clients.
#include <sourcemod>
#include <gokz/core>
#include <SteamWorks>

#define AskPluginLoad2 Unused_AskPluginLoad2
#define OnPluginStart Unused_OnPluginStart
#define OnAllPluginsLoaded Unused_OnAllPluginsLoaded
#define OnPluginEnd Unused_OnPluginEnd
#define OnMapStart Unused_OnMapStart
#define OnConfigsExecuted Unused_OnConfigsExecuted
#define OnMapEnd Unused_OnMapEnd
#define OnClientConnected Unused_OnClientConnected
#define OnClientPostAdminCheck Unused_OnClientPostAdminCheck
#define OnClientPutInServer Unused_OnClientPutInServer
#define OnClientDisconnect Unused_OnClientDisconnect
#define GOKZ_OnOptionsLoaded Unused_GOKZ_OnOptionsLoaded
#define GOKZ_OnOptionChanged Unused_GOKZ_OnOptionChanged
#define GOKZ_OnTimerEnd_Post Unused_GOKZ_OnTimerEnd_Post
#define GOKZTop_OnRecordAccepted Unused_GOKZTop_OnRecordAccepted
#define IsClientInGame TestClientInGame
#define KickClient CaptureKick
#define SteamWorks_CreateHTTPRequest CaptureRequest
#define SteamWorks_GetHTTPResponseBodySize NoResponseBody
#define CreateTimer CaptureTimer
#define LogError CaptureError
#include "gokz-top-core.sp"
#undef OnPluginStart

int gAssertions;
int gKicks;
bool gInGame = true;
char gKickMessage[512];
int gRequests;
int gHeartbeats;
int gDisconnects;
DataPack gRetry;

bool NoResponseBody(Handle request, int &size)
{
	if (request != null) SetFailState("Unexpected live request");
	size = 0;
	return false;
}

Handle CaptureRequest(EHTTPMethod method, const char[] url)
{
	if (method != k_EHTTPMethodPOST) SetFailState("Unexpected request method");
	if (StrEqual(url, "https://test.invalid/api/v1/player-sessions/connect")) gRequests++;
	else if (StrEqual(url, "https://test.invalid/api/v1/player-sessions/heartbeat")) gHeartbeats++;
	else if (StrEqual(url, "https://test.invalid/api/v1/player-sessions/disconnect")) gDisconnects++;
	else SetFailState("Unexpected request to %s", url);
	return null;
}

Handle CaptureTimer(float interval, Timer callback, any data = 0, int flags = 0)
{
	if (interval != 5.0 || callback != Timer_RetryRequest || !data || flags || gRetry != null)
		SetFailState("Unexpected retry timer");
	gRetry = view_as<DataPack>(data);
	return gRetry;
}

void CaptureError(const char[] format, any ...)
{
	if (StrContains(format, "Failed to create HTTP request") < 0 && StrContains(format, "Dropping request") < 0
		&& StrContains(format, "failed failure=") < 0 && StrContains(format, "Dropping non-retryable") < 0)
		SetFailState("Unexpected error: %s", format);
}

bool TestClientInGame(int client)
{
	return client == 1 && gInGame;
}

void CaptureKick(int client, const char[] format, any ...)
{
	Check(client == 1, "only the matching synthetic client is kicked");
	VFormat(gKickMessage, sizeof(gKickMessage), format, 3);
	gKicks++;
}

void Check(bool condition, const char[] message)
{
	if (!condition) SetFailState("Ban enforcement regression: %s", message);
	gAssertions++;
}

void ResetSession()
{
	gB_SessionActive[1] = true;
	strcopy(gC_SessionID[1], sizeof(gC_SessionID[]), "01a1e287-091c-76ed-8901-fb2d70956e39");
}

void TestSessionRegistration()
{
	gCV_APIBaseURL = CreateConVar("gokz_test_sessions_url", "https://test.invalid/api/v1");
	gCV_APIKey = CreateConVar("gokz_test_sessions_key", "");
	gCV_RetryCount = CreateConVar("gokz_test_sessions_retries", "0");
	gCV_RetryDelay = CreateConVar("gokz_test_sessions_delay", "5.0");
	gCV_Debug = CreateConVar("gokz_test_sessions_debug", "0");
	gCV_RetryCount.IntValue = 0;
	gCV_APIKey.SetString("");
	gInGame = true;
	ResetSession();
	strcopy(gC_ClientLanguage[1], sizeof(gC_ClientLanguage[]), "en");
	SendConnectEventOnce(1);
	Timer_SendHeartbeats(null);
	Check(gRegistration[1] == Registration_Unsent && !gRequests && !gHeartbeats, "no registration or heartbeat without a key");
	gCV_APIKey.SetString("fixture");
	RetryPendingSessions();
	Check(gRegistration[1] == Registration_Failed && gRequests == 1, "failed dispatch is not a registration");
	gCV_RetryCount.IntValue = 1;
	RetryPendingSessions();
	Check(gRegistration[1] == Registration_Queued && gRequests == 2 && gRetry != null, "queued registration is not yet dispatched");
	RetryPendingSessions();
	Timer_SendHeartbeats(null);
	Check(gRequests == 2 && !gHeartbeats, "a queued retry already owns this registration");
	int remaining;
	Check(ReadRequestPack(gRetry, remaining) && remaining == 0 && StrContains(gC_RequestBodyBuffer, gC_SessionID[1]) >= 0,
		"retry retains the session on the same endpoint");
	DataPack oldStatus = CreateRequestPack("/v1/servers/status", "{}", 0);
	sStatusBusy = true;
	InvalidateEndpointRequests();
	Check(!sStatusBusy && !gB_SessionActive[1], "endpoint switch clears status and old registration");
	Timer_RetryRequest(null, gRetry);
	gRetry = null;
	Check(gRequests == 2, "stale retry never reaches transport");
	sStatusBusy = true;
	OnHTTPComplete(null, false, true, k_EHTTPStatusCode200OK, oldStatus);
	Check(sStatusBusy, "stale completion cannot unlock the new endpoint");
}

DataPack DispatchedRegistration()
{
	ResetSession();
	strcopy(gC_ClientLanguage[1], sizeof(gC_ClientLanguage[]), "en");
	gRegistration[1] = Registration_Dispatched;
	char body[96];
	Format(body, sizeof(body), "{\"session_id\":\"%s\"}", gC_SessionID[1]);
	return CreateRequestPack("/v1/player-sessions/connect", body, 1);
}

void TestConnectConfirmation()
{
	gCV_RetryCount.IntValue = 0;
	DataPack connect = DispatchedRegistration();
	Timer_SendHeartbeats(null);
	RetryPendingSessions();
	Check(!gHeartbeats && gRequests == 2, "first heartbeat waits for a delayed connect response");
	OnHTTPComplete(null, false, true, k_EHTTPStatusCode503ServiceUnavailable, connect);
	Timer_SendHeartbeats(null);
	Check(!gHeartbeats && gRequests == 2 && gRetry != null, "pending retry keeps heartbeats paused");
	OnHTTPComplete(null, false, true, k_EHTTPStatusCode200OK, gRetry);
	gRetry = null;
	Timer_SendHeartbeats(null);
	Check(gRegistration[1] == Registration_Confirmed && gHeartbeats == 1, "connect confirmation releases heartbeats");

	connect = DispatchedRegistration();
	strcopy(gC_SessionID[1], sizeof(gC_SessionID[]), "01a1e287-091c-76ed-8901-fb2d70956e40");
	OnHTTPComplete(null, false, true, k_EHTTPStatusCode200OK, connect);
	Timer_SendHeartbeats(null);
	Check(gRegistration[1] == Registration_Dispatched && gHeartbeats == 1, "old response cannot confirm replacement session");
	EndSession(1);
	Check(gDisconnects == 1, "disconnect is sent after dispatch even before confirmation");

	connect = DispatchedRegistration();
	OnHTTPComplete(null, false, true, k_EHTTPStatusCode401Unauthorized, connect);
	Timer_SendHeartbeats(null);
	Timer_SendHeartbeats(null);
	Check(gRegistration[1] == Registration_Failed && gRequests == 2 && gHeartbeats == 1 && gRetry == null,
		"permanent rejection cannot loop or send unregistered heartbeats");
	ClearSession(1);
}

public void OnPluginStart()
{
	char uuid[37];
	Check(ExtractJsonString("{\"id\":\"01a1e287-091c-76ed-8901-fb2d70956e39\"}", "id", uuid, sizeof(uuid)), "36-character UUID fits a 37-byte buffer");
	Check(StrEqual(uuid, "01a1e287-091c-76ed-8901-fb2d70956e39"), "UUID is preserved");
	char small[4];
	Check(ExtractJsonString("{\"v\":\"ab\"}", "v", small, sizeof(small)), "short string accepted");
	Check(ExtractJsonString("{\"v\":\"abc\"}", "v", small, sizeof(small)), "exact-fit string accepted");
	Check(StrEqual(small, "abc"), "exact-fit string is terminated");
	Check(!ExtractJsonString("{\"v\":\"abcd\"}", "v", small, sizeof(small)), "oversized string rejected");
	Check(StrEqual(small, "abc"), "oversized output remains terminated");
	Check(!ExtractJsonString("{\"v\":\"abc", "v", small, sizeof(small)), "missing closing quote rejected");
	Check(!ExtractJsonString("{\"v\":null}", "v", small, sizeof(small)), "non-string rejected");
	Check(!ExtractJsonString("{}", "v", small, sizeof(small)), "missing key rejected");
	Check(ExtractJsonString("{\"v\":\"a\\\"b\"}", "v", small, sizeof(small)), "escaped exact-fit string accepted");
	Check(StrEqual(small, "a\"b"), "escaped quote preserved");
	char empty[1];
	Check(ExtractJsonString("{\"v\":\"\"}", "v", empty, sizeof(empty)), "empty string fits one byte");
	Check(!ExtractJsonString("{\"v\":\"a\"}", "v", empty, sizeof(empty)), "one-byte buffer rejects nonempty string");

	char response[] = "{\"id\":\"01a1e287-091c-76ed-8901-fb2d70956e39\",\"ban_enforcement\":{\"required\":true,\"ban\":{\"ban_type\":\"ban_evasion\"},\"kick_message\":\"Permanent ban\"}}";
	ResetSession();
	HandleConnectResponse(response);
	Check(gKicks == 1, "active ban reaches the kick");
	Check(StrEqual(gKickMessage, "Permanent ban"), "API kick message preserved");
	Check(!gB_SessionActive[1], "kicked session cleared");
	HandleConnectResponse(response);
	Check(gKicks == 1, "stale response cannot kick twice");
	ResetSession();
	HandleConnectResponse("{\"id\":\"01a1e287-091c-76ed-8901-fb2d70956e39\",\"ban_enforcement\":null}");
	Check(gKicks == 1 && gB_SessionActive[1], "unbanned player is retained");
	HandleConnectResponse("{\"id\":\"01a1e287-091c-76ed-8901-fb2d70956e39\",\"required\":false}");
	Check(gKicks == 1, "explicit no-kick response respected");
	gInGame = false;
	HandleConnectResponse(response);
	Check(gKicks == 1, "disconnected client is not kicked");
	ClearSession(1);
	TestSessionRegistration();
	TestConnectConfirmation();
	PrintToServer("[ban-enforcement-test] PASS assertions=%d", gAssertions);
}
