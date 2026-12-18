bool RegisterReplay(const char[] id, const char[] source)
{
	if (!FileExists(source)) return false;
	RecordJob job;
	if (!JobRead(id, job) || job.replay[0]) return false;
	strcopy(job.replay, sizeof(job.replay), source);
	job.due = 0;
	return SaveJob(job);
}

public Action GOKZ_RP_OnReplaySaved(int client, int replayType, const char[] map, int course, int timeType, float time, const char[] filePath, bool tempReplay)
{
	if (replayType != ReplayType_Run) return Plugin_Continue;
	// Read the immutable file header: the player may already have started another
	// run or disconnected by the time the replay writer finishes its breather.
	File file = OpenFile(filePath, "rb");
	if (file == null) return Plugin_Continue;
	int value, account, mode;
	file.Seek(6, SEEK_SET);
	file.ReadInt8(value); file.Seek(value, SEEK_CUR); // GOKZ version
	file.ReadInt8(value); file.Seek(value + 12, SEEK_CUR); // map + BSP/IP/timestamp
	file.ReadInt8(value); file.Seek(value, SEEK_CUR); // player alias
	bool valid = file.ReadInt32(account) && file.ReadInt8(mode);
	delete file;
	if (!valid || mode < 0 || mode > 3 || account <= 0) return Plugin_Continue;
	char steam[32];
	Format(steam, sizeof(steam), "STEAM_1:%d:%d", account & 1, account / 2);
	int matches;
	char match[37];
	ArrayList jobs = PlayerJobs(steam);
	if (jobs == null) return Plugin_Continue;
	for (int index; index < jobs.Length; index++)
	{
		char id[37], payload[4096], runMap[PLATFORM_MAX_PATH], runMode[16], runTime[32];
		jobs.GetString(index, id, sizeof(id));
		RecordJob job;
		if (!JobRead(id, job) || job.relay || job.replay[0] || StrEqual(job.state, "rejected")) continue;
		strcopy(payload, sizeof(payload), job.payload);
		JSON_Object body = json_decode(payload);
		if (body == null) continue;
		body.GetString("map_name", runMap, sizeof(runMap)); body.GetString("mode", runMode, sizeof(runMode)); body.GetString("time", runTime, sizeof(runTime));
		if (StrEqual(runMap, map) && StrEqual(runMode, gModeNames[mode]) && body.GetInt("stage") == course && FloatAbs(StringToFloat(runTime) - time) < 0.0005)
		{
			matches++; strcopy(match, sizeof(match), id);
		}
		body.Cleanup(); delete body;
	}
	// Keep temporary originals alive for durable upload retries instead of copying them.
	if (matches == 1 && RegisterReplay(match, filePath) && tempReplay) return Plugin_Handled;
	else if (matches > 1) LogError("Replay matches multiple captured finishes; preserved metadata requires operator review");
	return Plugin_Continue;
}

void RecoverReplay(RecordJob job)
{
	JSON_Object body = json_decode(job.payload);
	if (body == null) return;
	char map[PLATFORM_MAX_PATH], path[PLATFORM_MAX_PATH];
	body.GetString("map_name", map, sizeof(map));
	body.Cleanup(); delete body;
	BuildPath(Path_SM, path, sizeof(path), "data/gokz-replays/_runs/%s/%s.replay", map, job.id);
	if (RegisterReplay(job.id, path)) JobRead(job.id, job);
}
