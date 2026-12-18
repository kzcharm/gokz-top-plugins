// A regular and a block PB can refer to the same landing. The two save
// notifications have different UUIDs and can arrive in either order.
enum struct PendingLanding
{
	char key[80];
	char environment[512];
	int block;
	int first;
	int savedAt;
	int due;
	bool blockReplay;
	bool ownsCopy;
	char id[UUID_STRING_LENGTH];
	DataPack regular;
	DataPack blocked;
}

int MatchLanding(int account, int mode, int type, float distance, int block, PendingLanding landing)
{
	char units[32];
	FormatJumpDistance(distance, units, sizeof(units));
	FormatEx(landing.key, sizeof(landing.key), "%d/%d/%d/%s", account, mode, type, units);
	if (gPendingLandings == null) gPendingLandings = new ArrayList(sizeof(PendingLanding));
	PendingLanding other;
	for (int i = gPendingLandings.Length - 1; i >= 0; i--)
	{
		gPendingLandings.GetArray(i, other);
		if (!StrEqual(landing.key, other.key) || !StrEqual(gEnvironment, other.environment)
			|| (other.block && block && other.block != block)) continue;
		landing = other;
		if (block) landing.block = block;
		return i;
	}
	strcopy(landing.environment, sizeof(landing.environment), gEnvironment);
	landing.block = block;
	landing.first = GetTime();
	// Allow all three stock PB probes before falling back to report-only.
	landing.due = landing.first + 9;
	return gPendingLandings.PushArray(landing);
}

void HoldReport(int account, int mode, int type, float distance, int block, const char[] body)
{
	PendingLanding landing;
	int i = MatchLanding(account, mode, type, distance, block, landing);
	if ((block ? landing.blocked : landing.regular) != null) return;
	DataPack pack = new DataPack();
	pack.WriteString(body);
	if (block) landing.blocked = pack;
	else landing.regular = pack;
	gPendingLandings.SetArray(i, landing);
}

void DiscardPrivateCopy(const char[] id)
{
	char path[PLATFORM_MAX_PATH];
	FormatEx(path, sizeof(path), "%s/%s.replay", gSpool, id);
	if (FileExists(path)) DeleteFile(path);
}

bool HoldReplay(const JumpReplayUploadHeader header, const char[] id, bool copy)
{
	if (!ReplayDistanceAllowed(header.distance)) return false;
	PendingLanding landing;
	int i = MatchLanding(header.account, header.modeIndex, header.typeIndex, header.distance, header.block, landing);
	if (landing.id[0])
	{
		if (StrEqual(id, landing.id)) return true;
		if (landing.blockReplay || !header.block) return false;
		if (landing.ownsCopy) DiscardPrivateCopy(landing.id);
	}
	strcopy(landing.id, sizeof(landing.id), id);
	landing.savedAt = header.timestamp;
	landing.ownsCopy = copy;
	landing.blockReplay = header.block > 0;
	// Give the sibling save time to arrive. Never edit an original replay.
	landing.due = GetTime() + 3;
	if (landing.due > landing.first + 9) landing.due = landing.first + 9;
	gPendingLandings.SetArray(i, landing);
	return true;
}

bool FlushReport(DataPack pack, int timestamp, const char[] environment)
{
	if (pack == null) return true;
	static char body[REPORT_SIZE];
	pack.Reset();
	pack.ReadString(body, sizeof(body));
	// Replace just the integer, preserving four-decimal distance and strafe data.
	int pos = StrContains(body, "\"jumped_at_unix\":");
	if (pos == -1) return false;
	pos += strlen("\"jumped_at_unix\":");
	int end = pos;
	while (IsCharNumeric(body[end])) end++;
	char value[16];
	IntToString(timestamp, value, sizeof(value));
	if (end - pos != strlen(value)) return false;
	for (int i = 0; pos + i < end; i++) body[pos + i] = value[i];
	char id[UUID_STRING_LENGTH];
	UUID_GenerateV7(id, sizeof(id));
	return PublishForEnvironment(id, Queue_Report, body, environment);
}

void FlushLandings(bool force = false)
{
	if (gPendingLandings == null) return;
	PendingLanding landing;
	for (int i = gPendingLandings.Length - 1; i >= 0; i--)
	{
		gPendingLandings.GetArray(i, landing);
		if (!force && landing.due > GetTime()) continue;
		int stamp = landing.id[0] ? landing.savedAt : landing.first;
		if (FlushReport(landing.regular, stamp, landing.environment)) delete landing.regular;
		if (FlushReport(landing.blocked, stamp, landing.environment)) delete landing.blocked;
		if (landing.regular != null || landing.blocked != null ||
			(landing.id[0] && !PublishForEnvironment(landing.id, landing.ownsCopy ? Queue_Copy : Queue_Original, "", landing.environment)))
		{
			landing.due = GetTime() + 5;
			gPendingLandings.SetArray(i, landing);
			continue;
		}
		gPendingLandings.Erase(i);
	}
}
