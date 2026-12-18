// Test-only uploader with private storage and a fixed loopback transport.
#include <sourcemod>
#include <SteamWorks>
#include <gokz/core>
#include <gokz/top>
#undef REQUIRE_PLUGIN
#include <gokz/replays>
#undef RP_DIRECTORY_JUMPS
#define RP_DIRECTORY_JUMPS "data/gokz-top-replays-tests"
#define GOKZTop_GetHTTPConfig TestConfig
#if !defined JUMP_TEST_HTTP
 #define SteamWorks_SendHTTPRequest SimulateSend
 #define SteamWorks_GetHTTPResponseBodySize SimulateSize
 #define SteamWorks_GetHTTPResponseBodyData SimulateData
#endif
#define GOKZ_RP_OnJumpReplaySaved TestSaved
#define GOKZ_DB_OnJumpstatPB TestPB
#define GOKZ_JS_OnLanding TestLanding
#define OnPluginStart UploaderStart
#define OnPluginEnd UploaderEnd
#define OnAllPluginsLoaded UploaderLoaded
#include "../addons/sourcemod/scripting/gokz-top-replays.sp"
#undef OnPluginStart
#undef OnPluginEnd
#undef OnAllPluginsLoaded

void TestConfig(char[] url, int size, char[] key, int length)
{
	strcopy(url, size, "http://127.0.0.1:18094");
	strcopy(key, length, "fixture");
}

#if !defined JUMP_TEST_HTTP
int requests;
bool posting;
bool SimulateSend(Handle request)
{
	RequestFrame(CompleteRequest, request);
	return true;
}

public void CompleteRequest(Handle request)
{
	requests++;
	bool upload = posting;
	int status = requests == 1 ? 503 : upload ? 201 : 200;
	posting = status == 200;
	if (upload)
	{
		File input = OpenFile(gActivePath, "rb");
		int last;
		Check(input != null && FileSize(gActivePath) == 425 && input.Seek(-1, SEEK_END)
			&& input.ReadInt8(last) && last != 123, "original bytes ready for POST");
		delete input;
	}
	OnJobComplete(request, false, true, view_as<EHTTPStatusCode>(status), upload);
}

bool SimulateSize(Handle request, int &size)
{
	size = 17;
	return request != null;
}

bool SimulateData(Handle request, char[] body, int size)
{
	strcopy(body, size + 1, "{\"eligible\":true}");
	return request != null;
}
#endif

int gAssertions;
void Check(bool condition, const char[] label)
{
	gAssertions++;
	if (!condition) SetFailState("jump-replays-test: %s", label);
}


char original[PLATFORM_MAX_PATH], legacy[PLATFORM_MAX_PATH];
int deadline;
Handle worker;
char snapshotPath[PLATFORM_MAX_PATH];
#define TEST_ID "018f0000-0000-7000-8000-000000000001"

public void OnPluginStart()
{
	BuildPath(Path_SM, gSpool, sizeof(gSpool), "%s", RP_DIRECTORY_JUMPS);
	BuildPath(Path_SM, original, sizeof(original), "%s/%s.replay", RP_DIRECTORY_JUMPS, TEST_ID);
	FormatJumpReplayPath(legacy, sizeof(legacy), 12345, 0, 260, 0, 0);
	Check(FileExists(legacy) && FileExists(original), "run fixture generator first");
	QueueInit();
	Check(RefreshEnvironment(), "fixture config");
	CheckClaims();
	Check(!QueueSavedJump("../invalid", original) && !QueueSavedJump(TEST_ID, legacy), "reject unexpected source paths");
	Check(!CaptureLegacyPB(legacy, 12345, 0, 0, 281.803, 260, GetTime()), "reject stale replay");
	char steam[32];
	AccountToSteam64(12345, steam, sizeof(steam)); Check(StrEqual(steam, "76561197960278073"), "small account");
	AccountToSteam64(1102660270, steam, sizeof(steam)); Check(StrEqual(steam, "76561199062925998"), "large account");
	AccountToSteam64(2147483647, steam, sizeof(steam)); Check(StrEqual(steam, "76561200107749375"), "maximum signed account");
	JumpReplayUploadHeader header;
	char path[PLATFORM_MAX_PATH];
	Check(ReadJumpReplayUploadHeader(original, header), "UUID header");
	Check(header.account == 12345 && header.modeIndex == 2 && header.block == 260, "identity and block");
	Check(!CaptureLegacyPB(legacy, 12345, 0, 0, 280.0, 260, 0), "reject wrong distance");
	BuildPath(Path_SM, path, sizeof(path), "%s/unsupported.replay", RP_DIRECTORY_JUMPS);
	Check(!ReadJumpReplayUploadHeader(path, header), "reject non-normal style");
	strcopy(gActiveEnvironment, sizeof(gActiveEnvironment), "https://example.test/api/v1");
	char url[512]; JobURL("/v1/jumpstats/replay", url, sizeof(url));
	Check(StrEqual(url, "https://example.test/api/v1/jumpstats/replay"), "version suffix");
	JSON_Object body = json_decode("{\"eligible\":\n true}");
	Check(body != null && body.GetKeyType("eligible") == Type_Bool && body.GetBool("eligible"), "JSON whitespace");
	body.Cleanup(); delete body;
	body = json_decode("{\"eligible\":\"true\"}");
	Check(body != null && body.GetKeyType("eligible") != Type_Bool, "reject non-boolean eligibility");
	body.Cleanup(); delete body;
	char rounded[32];
	Check(FormatJumpDistance(278.53125, rounded, sizeof(rounded)) && StrEqual(rounded, "278.5313"), "backend half-up distance rounding");
	OnServerEnterHibernation();
	Check(gHibernating && !gBusy, "hibernation suspends polling");
	OnServerExitHibernation();
	Check(!gHibernating, "wake permits takeover");
	UpdateWorkerSleep(true, 0);
	Check(gHibernating, "empty server sleeps before configs");
	UpdateWorkerSleep(false, 0);
	Check(!gHibernating, "late config wakes empty server without a callback");
	UpdateWorkerSleep(true, 0);
	UpdateWorkerSleep(true, 1);
	Check(!gHibernating, "joining player wakes worker without a callback");
	Jump landing;
	landing.type = JumpType_LongJump;
	landing.duration = 99;
	landing.strafes = 1;
	landing.strafes_ticks[1] = 99;
	landing.strafes_gainTicks[1] = 97;
	landing.strafes_width[1] = -21.5;
	static char result[REPORT_SIZE];
	Check(BuildReport(result, sizeof(result), 1026470038, landing, 1, 0, 285.126, 97.98, 276.5, 380.59, 1797110544), "build report without recording");
	Check(StrContains(result, "76561198986735766") != -1 && StrContains(result, "285.1260") != -1, "preserve Steam ID and distance");
	Check(StrContains(result, "\"sync_percent\":98") != -1 && StrContains(result, "\"width\":21.5000") != -1, "normalize sync and width");
	body = json_decode(result);
	Check(body != null && body.GetKeyType("strafe_stats") == Type_Object, "report JSON contains breakdown");
	body.Cleanup(); delete body;
	landing.strafes = 2;
	Check(BuildReport(result, sizeof(result), 12345, landing, 2, 260, 281.803, 80.0, 270.0, 350.0, 1797110544)
		&& StrContains(result, "strafe_stats") == -1 && StrContains(result, "\"block\":260") != -1, "omit partial breakdown");

	Check(FormatJumpDistance(0.03125, rounded, sizeof(rounded)) && StrEqual(rounded, "0.0313"), "small tie");
	Check(FormatJumpDistance(281.803, rounded, sizeof(rounded)) && StrEqual(rounded, "281.8030"), "jump rounding");
	TestSaved(0, TEST_ID, original);
	TestSaved(0, TEST_ID, original);
	ScheduleLegacyPB(12345, 0, 0, 281.803, 260);
	// The first probe sees stale data. Publish this PB before the second.
	CreateTimer(3.0, PublishLegacy);
	worker = CreateTimer(0.25, TimerWorker, _, TIMER_REPEAT);
	deadline = GetTime() + 40;
	CreateTimer(0.25, VerifyUploads, _, TIMER_REPEAT);
}

public Action PublishLegacy(Handle timer)
{
	File file = OpenFile(legacy, "r+b");
	Check(file != null && file.Seek(33, SEEK_SET) && file.WriteInt32(GetTime()), "publish stock PB");
	delete file;
	return Plugin_Stop;
}

// Exercise a report without a replay, two contenders, interrupted upload,
// retry state changes and a stale completion against the real filesystem.
void CheckClaims()
{
	char id[UUID_STRING_LENGTH], pending[96], path[PLATFORM_MAX_PATH], old[PLATFORM_MAX_PATH];
	UUID_GenerateV7(id, sizeof(id));
	Check(PublishJob(id, Queue_Report, "{\"distance\":281.8030}"), "publish PB report");
	FormatEx(pending, sizeof(pending), "%s.0.0.pending", id);
	strcopy(gEnvironment, sizeof(gEnvironment), "https://other.invalid");
	Check(!TryClaim(pending), "isolate API environments");
	RefreshEnvironment();
	Check(LockJob(id, path, sizeof(path)), "first worker acquires directory lock");
	Check(!TryClaim(pending), "second worker blocked while source still exists");
	Check(RemoveDir(path), "release directory lock");
	Check(TryClaim(pending) && gReporting && StrEqual(gReportBody, "{\"distance\":281.8030}"), "read report after publish");
	Check(!TryClaim(pending), "second instance cannot claim missing source");
	strcopy(old, sizeof(old), gClaim);
	JobPath(path, sizeof(path), id, 1, 1, "claimed");
	Check(RenameFile(path, gClaim), "expire claim");
	FormatEx(pending, sizeof(pending), "%s.1.1.claimed", id);
	Check(TryClaim(pending) && gAttempts == 2, "recover expired claim");
	Check(!DeleteFile(old) && FileExists(gClaim), "stale worker cannot retire new claim");
	FinishJob(401);
	FormatEx(pending, sizeof(pending), "%s.2.0.auth", id);
	Check(!TryClaim(pending), "authentication pause");
	gRetryPaused = true;
	Check(TryClaim(pending) && gAttempts == 1, "resume paused job");
	gRetryPaused = false;
	FinishJob(403);
	JobPath(path, sizeof(path), id, 1, 0, "auth");
	JobPath(old, sizeof(old), id, 7, 0, "pending");
	Check(RenameFile(old, path), "seed last retry");
	FormatEx(pending, sizeof(pending), "%s.7.0.pending", id);
	Check(TryClaim(pending) && gAttempts == 8, "last retry");
	FinishJob(429);
	FormatEx(pending, sizeof(pending), "%s.8.0.exhausted", id);
	Check(!TryClaim(pending), "exhaustion pause");
	gRetryPaused = true;
	Check(TryClaim(pending), "manual retry after exhaustion");
	gRetryPaused = false;
	FinishJob(409);
	Check(!FileExists(gClaim) && gRejected == 1, "terminal conflict removed");
}

public Action VerifyUploads(Handle timer)
{
	if (!snapshotPath[0] && gOwnsCopy && gActivePath[0])
	{
		strcopy(snapshotPath, sizeof(snapshotPath), gActivePath);
		File file = OpenFile(legacy, "r+b");
		Check(file != null && file.Seek(-1, SEEK_END) && file.WriteInt8(123), "simulate later PB overwrite");
		delete file;
	}
	if (gCompleted != 2 || gBusy || !snapshotPath[0])
	{
		if (GetTime() >= deadline) SetFailState("jump-replays-test: upload timeout");
		return Plugin_Continue;
	}
	delete worker;
	Check(FileExists(original) && FileExists(legacy), "original files preserved");
	Check(!FileExists(snapshotPath), "completed snapshot removed");
#if !defined JUMP_TEST_HTTP
	Check(requests == 5, "two eligibility checks, one retry, two uploads");
#endif
	DirectoryListing listing = OpenDirectory(gQueueDir);
	char name[128];
	FileType type;
	while (listing.GetNext(name, sizeof(name), type))
	{
		Check(type != FileType_File, "no completed or duplicate job files");
	}
	delete listing;
	LogMessage("[jump-replays-test] PASS assertions=%d", gAssertions);
	return Plugin_Stop;
}

public void OnPluginEnd()
{
	UploaderEnd();
}
