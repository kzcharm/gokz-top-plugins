// Dedicated test server only. Private file queue; synthetic requests never leave the server.
#include <sourcemod>
#include <SteamWorks>
#include <gokz/top>

#define AskPluginLoad2 RecordsUnusedAsk
#define GOKZTop_OnDiagnostics IgnoreDiagnostics
#define OnPluginStart RecordsUnusedStart
#define OnMapStart RecordsUnusedMap
#define GOKZTop_GetHTTPConfig TestHTTPConfig
#define GOKZTop_GetServerSteamID TestServerIdentity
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

// Real SteamWorks requests, dedicated localhost fixture only. No game runs/API writes.
char sID[] = "01900000-0000-7000-8000-000000000099";
char sPath[PLATFORM_MAX_PATH];
int sPhase, sAssertions;
float sStarted;
void TestHTTPConfig(char[] url, int urlLength, char[] key, int keyLength)
{
 strcopy(url, urlLength, "http://127.0.0.1:18092"); strcopy(key, keyLength, "fixture-only");
}
bool TestServerIdentity(char[] server, int capacity) { strcopy(server, capacity, "85568392936085241"); return true; }
void Check(bool condition, const char[] label)
{
 if (!condition) SetFailState("record-http-test: %s", label);
 sAssertions++;
}
public void OnPluginStart()
{
 BuildPath(Path_SM, gSpool, sizeof(gSpool), "data/record_http-fixture-%d", GetTime());
 CreateDirectory(gSpool, 448);
 Queue_Init();
 Check(gDue != null, "private file queue");
 Eligibility_Init();
 gCV_Server = CreateConVar("gokz_top_records_http_test_server", "");
 gCV_ReplayTimeout = CreateConVar("gokz_top_records_http_test_timeout", "900");
 BuildPath(Path_SM, sPath, sizeof(sPath), "data/record-http-fixture.replay");
 File file = OpenFile(sPath, "wb"); for (int i = 0; i < 1024; i++) file.WriteInt8(42); delete file;
 RecordJob job;
 strcopy(job.id, sizeof(job.id), sID);
 strcopy(job.canonical, sizeof(job.canonical), sID);
 strcopy(job.state, sizeof(job.state), "replay");
 strcopy(job.replay, sizeof(job.replay), sPath);
 strcopy(job.environment, sizeof(job.environment), "http://127.0.0.1:18092");
 strcopy(job.server, sizeof(job.server), "85568392936085241");
 job.eligible = true;
 Check(SaveJob(job), "fixture job");
 // Reproduce the previous hard-coded60-second absolute deadline before retesting900.
 gCV_ReplayTimeout.IntValue = 60; sStarted = GetEngineTime(); HTTP_Next();
 CreateTimer(0.5, CheckHTTP, _, TIMER_REPEAT);
 PrintToServer("[record-http-test] started deadline=60 response_delay=65");
}
public Action CheckHTTP(Handle timer)
{
 if (gBusy) return Plugin_Continue;
 RecordJob job; Check(JobRead(sID, job), "durable job retained");
 if (sPhase == 0)
 {
  Check(StrEqual(job.state, "replay") && job.attempts == 1 && !job.replayDone, "60second transfer is queued for retry");
  Check(GetEngineTime() - sStarted >= 59.0 && FileExists(sPath), "deadline reproduced and spool retained");
  PrintToServer("[record-http-test] reproduced deadline=60; retrying deadline=900");
  gCV_ReplayTimeout.IntValue = 900;
  job.due = job.attempts = 0; SaveJob(job); sPhase = 1; sStarted = GetEngineTime(); HTTP_Next();
  return Plugin_Continue;
 }
 Check(StrEqual(job.state, "done") && job.replayDone, "65-second upload acknowledged and persisted");
 Check(GetEngineTime() - sStarted >= 64.0 && FileExists(sPath), "transfer exceeded old deadline");
 PrintToServer("[record-http-test] PASS assertions=%d elapsed=%.1f", sAssertions, GetEngineTime() - sStarted);
 DeleteFile(sPath); DropJob(sID);
 return Plugin_Stop;
}
