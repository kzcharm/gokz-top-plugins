// Isolate the included plugin from real game, database and HTTP events.
// This probe only decodes inline fixtures and serializes an in-memory run.
#include <sourcemod>
#define AskPluginLoad2 SplitUnusedAsk
#define OnPluginStart SplitUnusedStart
#define OnAllPluginsLoaded SplitUnusedLoaded
#define OnMapStart SplitUnusedMap
#define OnMapEnd SplitUnusedMapEnd
#define OnPluginEnd SplitUnusedEnd
#define OnClientPutInServer SplitUnusedJoin
#define OnClientDisconnect SplitUnusedLeave
#define OnLibraryAdded SplitUnusedAdded
#define OnLibraryRemoved SplitUnusedRemoved
#define OnEntityCreated SplitUnusedEntity
#define GOKZ_DB_OnClientSetup SplitUnusedSetup
#define GOKZ_DB_OnDatabaseConnect SplitUnusedDatabase
#define GOKZ_DB_OnMapSetup SplitUnusedCourse
#define GOKZ_DB_OnTimeInserted SplitUnusedRecord
#define GOKZ_OnOptionChanged SplitUnusedOption
#define GOKZ_OnOptionsMenuCreated SplitUnusedMenuCreated
#define GOKZ_OnOptionsMenuReady SplitUnusedMenuReady
#define GOKZ_OnOptionsLoaded SplitUnusedOptions
#define GOKZ_OnTimerStart_Post SplitUnusedTimerStart
#define GOKZ_OnTimerEnd_Post SplitUnusedTimerEnd
#define GOKZ_OnCountedTeleport_Post SplitUnusedTeleport
#define GOKZ_OnUndoTeleport_Post SplitUnusedUndo
#define GOKZ_OnTeleportToCheckpoint_Post SplitUnusedCheckpoint
#define GOKZ_OnTimerStopped SplitUnusedStop
#define GOKZ_OnRunInvalidated SplitUnusedCancel
#define GOKZTop_OnEndpointChanged SplitUnusedEndpoint
#define GOKZTop_OnRecordAccepted SplitUnusedAcceptance
#define Movement_OnPlayerMovePre SplitUnusedPre
#define Movement_OnPlayerMovePost SplitUnusedPost
#define Movement_OnStartTouchGround SplitUnusedGround
#include "../addons/sourcemod/scripting/gokz-top-splits.sp"
#undef OnPluginStart
#undef AskPluginLoad2

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int errMax)
{
	MarkNativeAsOptional("GOKZTop_GetHTTPConfig");
	MarkNativeAsOptional("GOKZ_DB_GetRunGUID");
	MarkNativeAsOptional("GOKZ_Relay_IsResumed");
	MarkNativeAsOptional("GOKZ_Relay_IsRestoring");
	MarkNativeAsOptional("GOKZ_SP_IsActive");
	MarkNativeAsOptional("GOKZ_Fun_Race_IsRacer");
	MarkNativeAsOptional("fnemotes_IsClientEmoting");
	return APLRes_Success;
}

static int sChecks;
static void Check(bool ok, const char[] label)
{
	if (!ok) SetFailState("split-sync-test: %s", label);
	sChecks++;
}

public void OnPluginStart()
{
	char value[80];
	Split_FormatInterval(11590, -2300, Values_Both, false, value, sizeof(value));
	Check(StrEqual(value, "11.59 (-2.30)"), "split and PB delta");
	Split_FormatInterval(95350, -10840, Values_Times, false, value, sizeof(value));
	Check(StrEqual(value, "1:35.35"), "total without delta");
	Split_FormatInterval(95350, -10840, Values_Deltas, false, value, sizeof(value));
	Check(StrEqual(value, "(-10.84)"), "total delta without clock");
	Split_FormatInterval(11590, 60500, Values_Deltas, true, value, sizeof(value));
	Check(StrEqual(value, "({red}+1:00.50{grey})"), "positive chat delta");
	Split_FormatInterval(11590, -2300, Values_Both, true, value, sizeof(value));
	Check(StrEqual(value, "{default}11.59{grey} ({green}-2.30{grey})"), "combined chat");
	Split_FormatInterval(59995, SPLIT_MISSING, Values_Times, true, value, sizeof(value));
	Check(StrEqual(value, "{default}1:00.00{grey}"), "rounded time without PB");
	Split_FormatInterval(11590, SPLIT_MISSING, Values_Deltas, false, value, sizeof(value));
	Check(StrEqual(value, "(--)"), "missing delta never reveals hidden time");
	Split_FormatInterval(SPLIT_MISSING, SPLIT_MISSING, Values_Both, false, value, sizeof(value));
	Check(StrEqual(value, "--"), "skipped interval");
	Split_FormatInterval(11590, -4, Values_Both, false, value, sizeof(value));
	Check(StrEqual(value, "11.59 (+0.00)") && !Split_DeltaSign(-4), "neutral rounded tie");
	Check(Split_DeltaSign(-5) == -1 && Split_DeltaSign(5) == 1 && !Split_DeltaSign(SPLIT_MISSING), "HUD colour boundaries");

	strcopy(gSiteMap, sizeof(gSiteMap), "test_course");
	strcopy(gBspHash, sizeof(gBspHash), "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa");
	gSiteBytes = 2500;
	char body[2048];
	FormatEx(body, sizeof(body), "{\"data\":[{\"id\":\"01900000-0000-7000-8000-000000000001\",\
		\"map\":\"test_course\",\"course\":0,\"bsp_sha256\":\"%s\",\"bsp_size\":2500,\"mode\":-1,\
		\"revision\":2,\"timing_version\":1,\"is_enabled\":true,\"definition\":{\"schema_version\":1,\
		\"is_unordered\":false,\"markers\":[{\"key\":\"cp1\",\"version\":1,\"kind\":\"landing\",\
		\"poly\":[[0,0,1],[0,20,1],[20,20,1]]},{\"key\":\"cp3\",\"version\":1,\"kind\":\"gate\",\
		\"axis\":1,\"sign\":1,\"poly\":[[0,20,0],[20,20,0],[20,20,60],[0,20,60]]}]}}]}", gBspHash);
	JSON_Object root = json_decode(body);
	Check(!Site_Decode(root, "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"), "BSP mismatch");
	Check(Site_Decode(root, ""), "size-only bootstrap");
	JSON_Object row = root.GetObject("data").GetObjectIndexed(0);
	row.SetInt("bsp_size", 3000);
	Check(!Site_Decode(root, ""), "wrong local size");
	row.SetInt("bsp_size", 2500);
	row.SetBool("is_enabled", false);
	Check(Site_Decode(root, gBspHash) && !gPublished[0].enabled, "disabled revision");
	row.SetBool("is_enabled", true);
	Check(Site_Decode(root, gBspHash), "matching shared layout");
	Split_LayoutReady(-1, gPublished[0].id, gPublished[0].timing, true, gPublished[0].definition);
	gCourseID = 10;
	Check(Layout_For(2) == 0 && gCount[0] == 2, "materialized markers");
	Split_LayoutReady(1, gPublished[0].id, 1, false, "");
	Check(Layout_For(1) == -1, "disabled override masks shared layout");

	gRun[1].slot = 0;
	gRun[1].arrival[0] = 12500;
	gRun[1].arrival[1] = SPLIT_MISSING;
	char times[PAYLOAD_SIZE];
	Records_Encode(1, times, sizeof(times));
	Check(StrEqual(times, "{\"schema_version\":1,\"arrival_ms\":{\"cp1\":12500,\"cp3\":null}}"), "sparse upload");

	Reference ref;
	JSON_Object pb = json_decode("{\"record_uuid\":null,\"time_ms\":null}");
	Check(PB_ReadSite(2, 0, pb, ref) && ref.at[2] == SPLIT_MISSING, "no site PB");
	pb.SetString("record_uuid", "01900000-0000-7000-8000-000000000002");
	pb.SetString("mode", "KZT");
	pb.SetInt("time_ms", 43000);
	Check(PB_ReadSite(2, 0, pb, ref) && ref.at[2] == 43000 && ref.at[0] == SPLIT_MISSING, "finish only");
	pb.SetString("course_split_id", gPublished[0].id);
	pb.SetObject("split_times", json_decode(times));
	// Use a separate layout object so both trees retain one owner.
	JSON_Object layout = json_decode("{}");
	layout.SetString("map", gSiteMap);
	layout.SetString("id", gPublished[0].id);
	layout.SetString("bsp_sha256", gBspHash);
	layout.SetInt("course", 0);
	layout.SetInt("mode", -1);
	layout.SetInt("revision", 2);
	layout.SetInt("timing_version", 1);
	layout.SetBool("is_enabled", true);
	layout.SetObject("definition", json_decode(gPublished[0].definition));
	pb.SetObject("layout", layout);
	Check(PB_ReadSite(3, 0, pb, ref) && ref.at[0] == 12500 && ref.at[1] == SPLIT_MISSING, "shared KZT and NKZ PB");
	Check(!PB_ReadSite(0, 0, pb, ref), "unrelated mode");
	layout.SetInt("timing_version", 2);
	Check(PB_ReadSite(2, 0, pb, ref) && ref.at[0] == SPLIT_MISSING && ref.at[2] == 43000, "incompatible timing");
	layout.SetInt("timing_version", 1);
	layout.GetObject("definition").GetObject("markers").GetObjectIndexed(0).SetInt("version", 2);
	Check(PB_ReadSite(2, 0, pb, ref) && ref.at[0] == SPLIT_MISSING, "moved boundary");
	layout.GetObject("definition").GetObject("markers").GetObjectIndexed(0).SetInt("version", 1);
	JSON_Object arrivals = pb.GetObject("split_times").GetObject("arrival_ms");
	arrivals.SetInt("cp3", 11000);
	Check(PB_ReadSite(2, 0, pb, ref) && ref.at[0] == SPLIT_MISSING && ref.at[2] == 43000, "backwards clock");
	arrivals.SetInt("cp1", 0);
	Check(PB_ReadSite(2, 0, pb, ref) && ref.at[0] == 0 && ref.at[1] == 11000, "zero arrival");
	arrivals.SetInt("cp3", 43001);
	Check(PB_ReadSite(2, 0, pb, ref) && ref.at[0] == SPLIT_MISSING && ref.at[2] == 43000, "past finish");
	pb.Cleanup();
	delete pb;

	// Both ordered short courses and free-route maps may have no timed
	// intermediate markers. Preserve the empty array through the DB codec.
	JSON_Object finish = json_decode("{\"schema_version\":1,\"is_unordered\":false,\"markers\":[]}");
	Check(Layout_Parse(-1, finish), "ordered finish only");
	finish.SetBool("is_unordered", true);
	json_encode(finish, body, sizeof(body));
	Split_LayoutReady(-1, gPublished[0].id, 1, true, body);
	Check(Layout_For(2) == 0 && gCount[0] == 0, "unordered finish only");
	Records_Encode(1, times, sizeof(times));
	Check(StrEqual(times, "{\"schema_version\":1,\"arrival_ms\":{}}"), "empty arrival object");
	finish.Cleanup();
	delete finish;
	root.Cleanup();
	delete root;
	PrintToServer("[split-sync-test] PASS assertions=%d", sChecks);
}
