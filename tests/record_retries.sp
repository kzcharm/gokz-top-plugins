// Dedicated test server only. Private file queue; synthetic requests never leave the server.
#include <sourcemod>
#include <SteamWorks>
#include <gokz/top>

#define AskPluginLoad2 RecordsUnusedAsk
#define GOKZTop_OnDiagnostics IgnoreDiagnostics
#define OnPluginStart RecordsUnusedStart
#define OnMapStart RecordsUnusedMap
// Keep included production forwards private to this probe; real events must
// never enter synthetic fixtures, even while another test is running.
#define GOKZ_Relay_OnCaptureEvidence ProbeRecordRetries_GOKZ_Relay_OnCaptureEvidence
#define GOKZ_Relay_OnResume ProbeRecordRetries_GOKZ_Relay_OnResume
#define GOKZ_Relay_OnResumeCheck ProbeRecordRetries_GOKZ_Relay_OnResumeCheck
#define GOKZ_Relay_OnCompleted ProbeRecordRetries_GOKZ_Relay_OnCompleted
#define GOKZ_Relay_OnReplaySaved ProbeRecordRetries_GOKZ_Relay_OnReplaySaved
#define GOKZ_OnTimerStart_Post ProbeRecordRetries_GOKZ_OnTimerStart_Post
#define GOKZ_OnTimerEnd_Post ProbeRecordRetries_GOKZ_OnTimerEnd_Post
#define GOKZ_OnTimerStopped ProbeRecordRetries_GOKZ_OnTimerStopped
#define GOKZ_AC_OnPlayerSuspected ProbeRecordRetries_GOKZ_AC_OnPlayerSuspected
#define GOKZ_OnOptionChanged ProbeRecordRetries_GOKZ_OnOptionChanged
#define GOKZ_OnModeUnloaded ProbeRecordRetries_GOKZ_OnModeUnloaded
#define GOKZ_RP_OnReplaySaved ProbeRecordRetries_GOKZ_RP_OnReplaySaved
#define GOKZ_RP_OnRelayReplaySaved ProbeRecordRetries_GOKZ_RP_OnRelayReplaySaved
#define GlobalAPI_OnRequestStarted ProbeRecordRetries_GlobalAPI_OnRequestStarted
#define GlobalAPI_OnRequestFinished ProbeRecordRetries_GlobalAPI_OnRequestFinished
#define OnClientPutInServer ProbeRecordRetries_OnClientPutInServer
#define OnClientDisconnect ProbeRecordRetries_OnClientDisconnect
#define OnLibraryRemoved ProbeRecordRetries_OnLibraryRemoved
#define SteamWorks_GetHTTPResponseBodySize TestBodySize
#define SteamWorks_GetHTTPResponseHeaderValue TestHeader
#include "../addons/sourcemod/scripting/gokz-top-records.sp"
#undef OnPluginStart

int sAssertions;
char sID[] = "01900000-0000-7000-8000-000000000098";
char sPayload[sizeof(RecordJob::payload)];
bool TestBodySize(Handle request, int &size) { size = 0; return request == null; }
bool TestHeader(Handle request, const char[] header, char[] value, int capacity)
{
 if (request == null || !StrEqual(header, "Retry-After")) return false;
 strcopy(value, capacity, "120"); return true;
}
void Check(bool condition, const char[] label) { if (!condition) SetFailState("record-retries-test: %s", label); sAssertions++; }
void CheckSplitPayload()
{
 char base[] = "{\"mode\":\"SKZ\",\"teleports\":1,\"time\":\"35.288\"}";
 char fields[] = ",\"course_split_id\":\"01900000-0000-7000-8000-000000000099\",\"split_times\":{\"schema_version\":1,\"arrival_ms\":{\"cp1\":11392,\"cp2\":null,\"cp3\":28622}}";
 strcopy(sPayload, sizeof(sPayload), base);
 int size = strlen(base) + strlen(fields) + 1;
 Check(!Capture_AppendSplits(sPayload, size - 1, fields), "reject one-byte overflow");
 Check(!Capture_AppendSplits(sPayload, sizeof(sPayload), ",\"split_times\":{"), "reject incomplete fields");
 Check(StrEqual(sPayload, base), "omitted fields keep base bytes");
 Check(Capture_AppendSplits(sPayload, size, fields), "exact fit including terminator");
 JSON_Object body = json_decode(sPayload);
 Check(body != null && body.GetInt("teleports") == 1, "unchanged base metadata");
 JSON_Object splits = body.GetObject("split_times");
 JSON_Object arrivals = splits.GetObject("arrival_ms");
 Check(arrivals.GetInt("cp1") == 11392 && arrivals.GetKeyType("cp2") == Type_Null && arrivals.GetInt("cp3") == 28622, "sparse split arrivals");
 body.Cleanup(); delete body;
}
void Response(const char[] state, int status, const char[] expected)
{
 RecordJob job;
 JobRead(sID, job);
 job.attempts = job.due = 0;
 strcopy(job.state, sizeof(job.state), state);
 SaveJob(job);
 DataPack context = new DataPack(); context.WriteString(sID); context.WriteString(state); context.WriteCell(0);
 Handle request = new DataPack(); int before = GetTime();
 OnRecordHTTPComplete(request, status == 0, status != 0, view_as<EHTTPStatusCode>(status), context);
 Check(JobRead(sID, job), "job retained");
 Check(job.version == 2 && StrEqual(job.payload, sPayload), "split payload preserved byte for byte");
 Check(StrEqual(job.state, expected), "correct retry state");
 bool retry = StrEqual(state, expected);
 Check(job.attempts == (retry ? 1 : 0), "attempt accounting");
 Check(!retry || job.due >= before + 120, "Retry-After respected");
 Check(StrEqual(job.canonical, sID), "canonical UUID preserved");
 Check(StrEqual(job.replay, "private.replay"), "spool reference preserved");
}
public void OnPluginStart()
{
 BuildPath(Path_SM, gSpool, sizeof(gSpool), "data/record_retries-fixture-%d", GetTime());
 CreateDirectory(gSpool, 448);
 Queue_Init();
 Check(gDue != null, "private file queue");
 RecordJob job;
 strcopy(job.id, sizeof(job.id), sID);
 strcopy(job.environment, sizeof(job.environment), "http://127.0.0.1");
 strcopy(job.canonical, sizeof(job.canonical), sID);
 strcopy(job.replay, sizeof(job.replay), "private.replay");
 CheckSplitPayload();
 strcopy(job.payload, sizeof(job.payload), sPayload);
 Check(SaveJob(job), "save initial run");
 Response("record",404,"record"); Response("replay",404,"replay"); Response("reconcile",404,"reconcile");
 Response("record",408,"record"); Response("replay",429,"replay"); Response("replay",503,"replay"); Response("replay",0,"replay");
 Response("record",401,"auth"); Response("record",403,"auth"); Response("replay",409,"rejected"); Response("record",422,"rejected");
 PrintToServer("[record-retries-test] PASS assertions=%d",sAssertions);
}
