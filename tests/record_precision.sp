// Dedicated test server only; private SQLite and synthetic GlobalAPI responses.
#include <sourcemod>
#include <SteamWorks>
#define AskPluginLoad2 RecordsPrecisionUnusedAsk
#define GOKZTop_OnDiagnostics IgnoreDiagnostics
#define OnPluginStart RecordsPrecisionUnusedStart
#define OnMapStart RecordsPrecisionUnusedMap
#define SteamWorks_GetHTTPResponseBodySize PrecisionBodySize
#define SteamWorks_GetHTTPResponseBodyData PrecisionBodyData
// Keep included production forwards private to this probe; real events must
// never enter synthetic fixtures, even while another test is running.
#define GOKZ_Relay_OnCaptureEvidence ProbeRecordPrecision_GOKZ_Relay_OnCaptureEvidence
#define GOKZ_Relay_OnResume ProbeRecordPrecision_GOKZ_Relay_OnResume
#define GOKZ_Relay_OnResumeCheck ProbeRecordPrecision_GOKZ_Relay_OnResumeCheck
#define GOKZ_Relay_OnCompleted ProbeRecordPrecision_GOKZ_Relay_OnCompleted
#define GOKZ_Relay_OnReplaySaved ProbeRecordPrecision_GOKZ_Relay_OnReplaySaved
#define GOKZ_OnTimerStart_Post ProbeRecordPrecision_GOKZ_OnTimerStart_Post
#define GOKZ_OnTimerEnd_Post ProbeRecordPrecision_GOKZ_OnTimerEnd_Post
#define GOKZ_OnTimerStopped ProbeRecordPrecision_GOKZ_OnTimerStopped
#define GOKZ_AC_OnPlayerSuspected ProbeRecordPrecision_GOKZ_AC_OnPlayerSuspected
#define GOKZ_OnOptionChanged ProbeRecordPrecision_GOKZ_OnOptionChanged
#define GOKZ_OnModeUnloaded ProbeRecordPrecision_GOKZ_OnModeUnloaded
#define GOKZ_RP_OnReplaySaved ProbeRecordPrecision_GOKZ_RP_OnReplaySaved
#define GOKZ_RP_OnRelayReplaySaved ProbeRecordPrecision_GOKZ_RP_OnRelayReplaySaved
#define GlobalAPI_OnRequestStarted ProbeRecordPrecision_GlobalAPI_OnRequestStarted
#define GlobalAPI_OnRequestFinished ProbeRecordPrecision_GlobalAPI_OnRequestFinished
#define OnClientPutInServer ProbeRecordPrecision_OnClientPutInServer
#define OnClientDisconnect ProbeRecordPrecision_OnClientDisconnect
#define OnLibraryRemoved ProbeRecordPrecision_OnLibraryRemoved
#include "../addons/sourcemod/scripting/gokz-top-records.sp"
#undef OnPluginStart

char sResponse[128];
int sAssertions;

bool PrecisionBodySize(Handle request, int &size)
{
	if (request == null) return false;
	size = strlen(sResponse);
	return true;
}

bool PrecisionBodyData(Handle request, char[] body, int capacity)
{
	if (request == null) return false;
	strcopy(body, capacity + 1, sResponse);
	return true;
}

void Check(bool condition, const char[] label)
{
	if (!condition) SetFailState("record-precision-test: %s", label);
	sAssertions++;
}

void Precision(float time, const char[] expected)
{
	char value[32];
	Capture_FormatGlobalTime(time, value, sizeof(value));
	Check(StrEqual(value, expected), expected);
	// Verify the exact same float serialization used by GlobalAPI's JSON body.
	JSON_Object body = new JSON_Object();
	body.SetFloat("time", time);
	char encoded[128], serialized[32];
	json_encode(body, encoded, sizeof(encoded));
	FloatToString(time, serialized, sizeof(serialized));
	PrintToServer("[record-precision-test] value=%s encoded=%s float=%s", value, encoded, serialized);
	Check(StrContains(encoded, value) >= 0, "GlobalAPI JSON milliseconds agree");
	body.Cleanup(); delete body;
}

public void OnPluginStart()
{
	Precision(268.601989, "268.601");
	Precision(35.288997, "35.288");
	Precision(10.000999, "10.000");
	Precision(0.008, "0.008");
	Precision(1234.56789, "1234.567");
	BuildPath(Path_SM, gSpool, sizeof(gSpool), "data/record_precision-fixture-%d", GetTime());
	CreateDirectory(gSpool, 448);
	Queue_Init();
	Check(gDue != null, "private file queue");
	RecordJob job;
	char id[] = "01900000-0000-7000-8000-000000000001";
	strcopy(job.id, sizeof(job.id), id);
	strcopy(job.environment, sizeof(job.environment), "http://127.0.0.1");
	strcopy(job.canonical, sizeof(job.canonical), id);
	strcopy(job.state, sizeof(job.state), "done");
	strcopy(job.steam, sizeof(job.steam), "STEAM_1:0:123");
	strcopy(job.payload, sizeof(job.payload), "{\"mode\":\"KZT\",\"stage\":0,\"teleports\":0,\"time\":\"35.288\"}");
	Check(SaveJob(job), "save run");
	GlobalAPIRequestData data = new GlobalAPIRequestData();
	data.RequestType = GlobalAPIRequestType_POST;
	data.Status = 200;
	data.Failure = false;
	data.SetString("steam_id", "STEAM_1:0:123");
	data.SetString("mode", "kz_timer");
	data.SetInt("stage", 0); data.SetInt("teleports", 0);
	data.SetFloat("time", 35.288997);
	strcopy(sResponse, sizeof(sResponse), "{\"record_id\":123456}");
	GlobalAPI_OnRequestFinished(view_as<Handle>(123), data);
	Check(JobRead(id, job), "durable job exists");
	Check(job.upstream == 123456, "record_id captured");
	char state[32]; strcopy(state, sizeof(state), job.state);
	Check(StrEqual(state, "reconcile"), "completed job wakes for identity reconciliation");
	// Relay jobs must never attach an unrelated upstream record with equal stats.
	job.upstream = 0; job.relay = true; strcopy(job.state, sizeof(job.state), "done"); SaveJob(job);
	GlobalAPI_OnRequestFinished(view_as<Handle>(124), data);
	Check(JobRead(id, job), "relay job retained");
	Check(job.upstream == 0, "relay excluded from heuristic upstream matching");
	strcopy(state, sizeof(state), job.state);
	Check(StrEqual(state, "done"), "relay queue state untouched by upstream response");
	data.Cleanup(); delete data;
	PrintToServer("[record-precision-test] PASS assertions=%d", sAssertions);

}
