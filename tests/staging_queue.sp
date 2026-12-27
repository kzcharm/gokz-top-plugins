// Explicit staging-only negative tests. No player, valid record or replay is sent.
#include <sourcemod>
#include <SteamWorks>
#include <gokz/top>

#define STAGING_URL "https://staging-api.gokz.top"

void StagingConfig(char[] url, int size, char[] key, int length)
{
	GOKZTop_GetHTTPConfig(url, size, key, length);
	if (!StrEqual(url, STAGING_URL) || !key[0])
		SetFailState("This probe requires the configured GOKZ.TOP staging server");
}

#define GOKZTop_GetHTTPConfig StagingConfig
#if defined TEST_JUMP
int observedStatus;
public void StagingResponse(Handle request, bool failed, bool success, EHTTPStatusCode code, int upload)
{
	observedStatus = !failed && success ? view_as<int>(code) : 0;
	OnJobComplete(request, failed, success, code, upload);
}

void ObserveJump(Handle request)
{
	SteamWorks_SetHTTPCallbacks(request, StagingResponse);
}

#define SteamWorks_SetHTTPCallbacks(%1,%2) ObserveJump(%1)
#define GOKZ_RP_OnJumpReplaySaved TestSaved
#define GOKZ_DB_OnJumpstatPB TestPB
#define GOKZ_JS_OnLanding TestLanding
#define GOKZTop_OnDiagnostics TestDiagnostics
#define OnPluginStart UploaderStart
#define OnPluginEnd UploaderEnd
#define OnAllPluginsLoaded UploaderLoaded
#include "../addons/sourcemod/scripting/gokz-top-jumpstats.sp"
#undef OnPluginStart
#undef OnPluginEnd
#undef OnAllPluginsLoaded
#else
#define AskPluginLoad2 RecordsUnusedAsk
#define GOKZTop_OnDiagnostics IgnoreDiagnostics
#define OnPluginStart RecordsUnusedStart
#define OnMapStart RecordsUnusedMap
// Keep included production forwards private to this probe; real events must
// never enter synthetic fixtures, even while another test is running.
#define GOKZ_Relay_OnCaptureEvidence ProbeRecordHTTP_GOKZ_Relay_OnCaptureEvidence
#define GOKZ_Relay_OnResume ProbeRecordHTTP_GOKZ_Relay_OnResume
#define GOKZ_Relay_OnResumeCheck ProbeRecordHTTP_GOKZ_Relay_OnResumeCheck
#define GOKZ_Relay_OnCompleted ProbeRecordHTTP_GOKZ_Relay_OnCompleted
#define GOKZ_Relay_OnReplaySaved ProbeRecordHTTP_GOKZ_Relay_OnReplaySaved
#define GOKZ_OnTimerStart_Post ProbeRecordHTTP_GOKZ_OnTimerStart_Post
#define GOKZ_OnTimerEnd_Post ProbeRecordHTTP_GOKZ_OnTimerEnd_Post
#define GOKZ_OnTimerStopped ProbeRecordHTTP_GOKZ_OnTimerStopped
#define GOKZ_AC_OnPlayerSuspected ProbeRecordHTTP_GOKZ_AC_OnPlayerSuspected
#define GOKZ_OnOptionChanged ProbeRecordHTTP_GOKZ_OnOptionChanged
#define GOKZ_OnModeUnloaded ProbeRecordHTTP_GOKZ_OnModeUnloaded
#define GOKZ_RP_OnReplaySaved ProbeRecordHTTP_GOKZ_RP_OnReplaySaved
#define GOKZ_RP_OnRelayReplaySaved ProbeRecordHTTP_GOKZ_RP_OnRelayReplaySaved
#define GlobalAPI_OnRequestStarted ProbeRecordHTTP_GlobalAPI_OnRequestStarted
#define GlobalAPI_OnRequestFinished ProbeRecordHTTP_GlobalAPI_OnRequestFinished
#define OnClientPutInServer ProbeRecordHTTP_OnClientPutInServer
#define OnClientDisconnect ProbeRecordHTTP_OnClientDisconnect
#define OnLibraryRemoved ProbeRecordHTTP_OnLibraryRemoved
#include "../addons/sourcemod/scripting/gokz-top-records.sp"
#undef OnPluginStart
#endif

char testID[37];
public void OnPluginStart()
{
	char url[512], key[256];
	StagingConfig(url, sizeof(url), key, sizeof(key));
	UUID_GenerateV7(testID, sizeof(testID));
	BuildPath(Path_SM, gSpool, sizeof(gSpool), "data/top-staging-%s", testID);
	if (!CreateDirectory(gSpool, 448)) SetFailState("Private directory creation failed");
#if defined TEST_JUMP
	QueueInit();
	if (!RefreshEnvironment() || !PublishJob(testID, Queue_Report, "{}")) SetFailState("Cannot publish test report");
	QueueTick();
#else
	Queue_Init();
	Eligibility_Init();
	gCV_Server = CreateConVar("test_top_staging_legacy", "");
	char server[37];
	if (!GOKZTop_GetServerSteamID(server, sizeof(server))) SetFailState("No server identity");
	RecordJob job;
	strcopy(job.id, sizeof(job.id), testID);
	strcopy(job.server, sizeof(job.server), server);
	strcopy(job.environment, sizeof(job.environment), url);
	strcopy(job.state, sizeof(job.state), "record");
	// Minimal local routing fields only. Missing player, time and run evidence.
	strcopy(job.payload, sizeof(job.payload), "{\"map_name\":\"probe_invalid\",\"stage\":0,\"mode\":\"VNL\",\"teleports\":0}");
	int flags[256];
	flags[0] = 3;
	Eligibility_Store(url, "probe_invalid", flags);
	if (!SaveJob(job)) SetFailState("Cannot persist test record");
	HTTP_Next();
#endif
	CreateTimer(0.5, VerifyStaging, _, TIMER_REPEAT);
}

public Action VerifyStaging(Handle timer)
{
	if (gBusy) return Plugin_Continue;
#if defined TEST_JUMP
	if (gRejected != 1 || FileExists(gClaim)) SetFailState("Unexpected jump queue disposition");
	if (observedStatus != 418 && observedStatus != 422) SetFailState("Unexpected jump HTTP %d", observedStatus);
	PrintToServer("[staging-jump] PASS HTTP %d rejected=1 retired=1", observedStatus);
#else
	RecordJob job;
	if (!JobRead(testID, job)) SetFailState("Test job missing");
	int status = StringToInt(gLastStatus[5]);
	if (!StrEqual(job.state, "rejected") || job.attempts || (status != 418 && status != 422)
		|| StrContains(gLastStatus, "missing") == -1)
		SetFailState("Unexpected record HTTP %d state=%s", status, job.state);
	PrintToServer("[staging-record] PASS HTTP %d missing fields, state=%s attempts=%d", status, job.state, job.attempts);
	DropJob(testID);
#endif
	return Plugin_Stop;
}
