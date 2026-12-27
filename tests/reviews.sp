// Synthetic player, private ConVars and unsent SteamWorks requests on csgotest.
#include <sourcemod>
#include <SteamWorks>
#include <gokz/core>
#include <gokz/top>

#define OnPluginStart Unused_Start
#define OnAllPluginsLoaded Unused_Loaded
#define OnPluginEnd Unused_End
#define OnMapStart Unused_Map
#define OnConfigsExecuted Unused_Configs
#define OnClientDisconnect Unused_ClientDisconnect
#define GOKZ_OnTimerEnd_Post Unused_TimerEnd
#define GOKZTop_OnModeSummary Unused_Summary
#define GOKZTop_OnDiagnostics Unused_Diagnostics
#define GOKZTop_OnEndpointChanged TestEndpointChanged
#define GetClientAuthId TestAuth
#define GetClientName TestName
#define GetClientUserId TestUser
#define GetClientOfUserId TestUser
#define IsFakeClient TestFake
#define IsValidClient TestClient
#define GetCmdArg TestArg
#define GetCmdArgString TestArgs
#define GOKZ_PrintToChat CaptureChat
#define SetGlobalTransTarget TestTranslationTarget
#define SteamWorks_SetHTTPRequestContextValue CaptureContext
#define SteamWorks_SetHTTPRequestRawPostBody CaptureBody
#define SteamWorks_SendHTTPRequest SimulateSend
#define SteamWorks_GetHTTPResponseBodySize TestSize
#define SteamWorks_GetHTTPResponseBodyData TestBody
#include "gokz-top-maps.sp"
#undef OnPluginStart
#undef SetGlobalTransTarget

int gAssertions, gSent;
Handle gRequests[12];
DataPack gContexts[12];
char gLastBody[1536], gResponse[256], gChat[256], gArgs[128];

void Check(bool ok, const char[] label)
{
	if (!ok) SetFailState("reviews-test: %s", label);
	gAssertions++;
}

bool TestClient(int client) { return client == 1; }
bool TestFake(int client) { return client != 1; }
int TestUser(int client) { return client; }
void TestTranslationTarget(int client) { if (client == 1) SetGlobalTransTarget(LANG_SERVER); }

bool TestAuth(int client, AuthIdType type, char[] auth, int length, bool validate)
{
	strcopy(auth, length, "76561197960278073");
	return TestClient(client) && type == AuthId_SteamID64 && validate;
}

bool TestName(int client, char[] name, int length)
{
	strcopy(name, length, "Reviewer");
	return TestClient(client);
}

int TestArg(int index, char[] arg, int length)
{
	return index == 1 ? strcopy(arg, 2 <= length ? 2 : length, gArgs) : 0;
}

int TestArgs(char[] args, int length) { return strcopy(args, length, gArgs); }

void CaptureChat(int client, bool prefix, const char[] fmt, any ...)
{
	if (client != 1 || prefix) SetFailState("Unexpected chat recipient");
	char message[256];
	VFormat(message, sizeof(message), fmt, 4);
	if (StrContains(message, "rated:") >= 0) strcopy(gChat, sizeof(gChat), message);
}

bool CaptureContext(Handle request, DataPack context)
{
	gContexts[gSent] = context;
	return request != null;
}

bool CaptureBody(Handle request, const char[] mime, const char[] data, int length)
{
	strcopy(gLastBody, sizeof(gLastBody), data);
	return request != null && StrEqual(mime, "application/json") && strlen(data) == length;
}

bool SimulateSend(Handle request)
{
	gRequests[gSent++] = request;
	return true;
}

bool TestSize(Handle request, int &length)
{
	length = strlen(gResponse);
	return request != null;
}

bool TestBody(Handle request, char[] body, int length)
{
	strcopy(body, length + 1, gResponse);
	return request != null;
}

void Complete(int index, const char[] body = "", int status = 200)
{
	strcopy(gResponse, sizeof(gResponse), body);
	OnHTTPCompleted(gRequests[index], false, true, view_as<EHTTPStatusCode>(status), gContexts[index]);
}

void Rate(const char[] args)
{
	strcopy(gArgs, sizeof(gArgs), args);
	Command_Rate(1, StrContains(args, " ") < 0 ? 1 : 2);
}

public void OnPluginStart()
{
	LoadTranslations("gokz-top-reviews.phrases");
	gReviewsEnabled = CreateConVar("test_top_reviews_enabled", "1");
	gCV_APIBaseURL = CreateConVar("test_top_reviews_base", "https://example.invalid/api/v1/");
	gCV_APIKey = CreateConVar("test_top_reviews_key", "fixture");
	char url[128];
	Check(BuildAPIURL(url, sizeof(url), "/v1/maps/reviews?limit=1")
		&& StrEqual(url, "https://example.invalid/api/v1/maps/reviews?limit=1"), "versioned path preserves query");

	ResetMapReviewState();
	FetchMyReview(1);
	ResetMapReviewState();
	gI_CurrentMapID = 17;
	gB_CurrentMapInfoInFlight = true; // Suppress summary reads on successful PUTs.
	Complete(0, "{\"data\":[{\"map\":{\"id\":12},\"content\":{\"overall\":1}}]}");
	Check(gI_CurrentMapID == 17 && !gB_MyReviewFetched[1], "prior map response ignored");

	FetchMyReview(1);
	Rate("3 First");
	Rate("5");
	Check(gSent == 3 && StrContains(gLastBody, "\"overall\":3") >= 0, "serialize quick submissions");
	Complete(2);
	Check(gI_MyRating[1][ReviewAspect_Overall] == 3 && StrContains(gChat, "★★★☆☆") >= 0, "announce first submitted rating");
	Check(gSent == 4 && gB_SubmitInFlight[1] && StrContains(gLastBody, "\"overall\":5") >= 0
		&& StrContains(gLastBody, "First") >= 0, "send latest draft with original comment");
	Complete(3);
	Check(gI_MyRating[1][ReviewAspect_Overall] == 5 && StrContains(gChat, "★★★★★") >= 0
		&& !HasAnyDirtyDraftField(1) && !gB_SubmitInFlight[1], "confirm latest submission");
	Complete(1, "{\"data\":[{\"map\":{\"id\":17},\"content\":{\"overall\":1}}]}");
	Check(gI_MyRating[1][ReviewAspect_Overall] == 5, "earlier read cannot overwrite accepted changes");

	Rate("2");
	TestEndpointChanged();
	Check(gI_CurrentMapID == 0 && !gB_SubmitInFlight[1] && !HasAnyCachedReview(1), "reset endpoint-specific state");
	gI_CurrentMapID = 42;
	gB_CurrentMapInfoInFlight = true;
	Rate("4");
	Complete(4);
	Check(gB_SubmitInFlight[1] && !HasAnyCachedReview(1) && StrContains(gLastBody, "\"map_id\":42") >= 0,
		"stale PUT cannot finish a new submission");
	gI_DraftRating[1][ReviewAspect_Overall] = 1;
	Complete(5);
	Check(gI_MyRating[1][ReviewAspect_Overall] == 4 && gB_DraftDirtyRating[1][ReviewAspect_Overall]
		&& gSent == 6, "retain a menu edit without submitting it automatically");

	Rate("3");
	Rate("5");
	Complete(6, "", 503);
	Check(gSent == 8 && gB_SubmitInFlight[1] && StrContains(gLastBody, "\"overall\":5") >= 0,
		"a failed write still releases the next explicit submission");
	Complete(7);
	Check(!gB_SubmitInFlight[1] && !HasAnyDirtyDraftField(1), "final response clears pending state");
	PrintToServer("[reviews-test] PASS assertions=%d", gAssertions);
}
