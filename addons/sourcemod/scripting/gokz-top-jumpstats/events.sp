bool IsJumpID(const char[] id)
{
	if (strlen(id) != 36) return false;
	for (int i = 0; i < 36; i++)
	{
		if (i == 8 || i == 13 || i == 18 || i == 23)
		{
			if (id[i] != '-') return false;
		}
		else if (!IsCharNumeric(id[i]) && !(id[i] >= 'a' && id[i] <= 'f') && !(id[i] >= 'A' && id[i] <= 'F')) return false;
	}
	return true;
}

bool QueueSavedJump(const char[] jumpID, const char[] filePath)
{
	if (!IsJumpID(jumpID)) return false;
	char expected[PLATFORM_MAX_PATH];
	BuildPath(Path_SM, expected, sizeof(expected), "%s/%s.replay", RP_DIRECTORY_JUMPS, jumpID);
	if (!StrEqual(filePath, expected)) return false;
	JumpReplayUploadHeader header;
	if (!ReadJumpReplayUploadHeader(filePath, header) || !ReplayDistanceAllowed(header.distance)) return false;
	char signature[48];
	FormatEx(signature, sizeof(signature), "uuid:%s", jumpID);
	return EnqueueJump(signature, jumpID, false, header);
}

// Stock GOKZ writes a mutable filename two seconds after the PB notification.
// Capture the account now so a disconnect or reused client slot cannot redirect it.
void ScheduleLegacyPB(int account, int type, int mode, float distance, int block)
{
	DataPack pack;
	CreateDataTimer(RP_PLAYBACK_BREATHER_TIME + 0.2, TimerLegacyPB, pack, TIMER_REPEAT);
	pack.WriteCell(account);
	pack.WriteCell(type);
	pack.WriteCell(mode);
	pack.WriteFloat(distance);
	pack.WriteCell(block);
	pack.WriteCell(GetTime());
	pack.WriteString(gEnvironment);
	pack.WriteCell(0);
}

public Action TimerLegacyPB(Handle timer, DataPack pack)
{
	pack.Reset();
	int account = pack.ReadCell(), type = pack.ReadCell(), mode = pack.ReadCell();
	float distance = pack.ReadFloat();
	int block = pack.ReadCell(), started = pack.ReadCell();
	char environment[512];
	pack.ReadString(environment, sizeof(environment));
	DataPackPos offset = pack.Position;
	int attempt = pack.ReadCell();
	if (!RefreshEnvironment() || !StrEqual(environment, gEnvironment)) return Plugin_Stop;
	char path[PLATFORM_MAX_PATH];
	FormatJumpReplayPath(path, sizeof(path), account, type, block, mode, 0);
	if (CaptureLegacyPB(path, account, type, mode, distance, block, started) || attempt >= 2) return Plugin_Stop;
	pack.Position = offset;
	pack.WriteCell(attempt + 1);
	return Plugin_Continue;
}

bool CaptureLegacyPB(const char[] path, int account, int type, int mode, float distance, int block, int started)
{
	JumpReplayUploadHeader header;
	if (!ReplayDistanceAllowed(distance) || !ReadJumpReplayUploadHeader(path, header) || header.account != account || header.typeIndex != type
		|| header.modeIndex != mode || header.block != block || header.distance != distance
		|| header.timestamp < started) return false;

	char id[UUID_STRING_LENGTH], copy[PLATFORM_MAX_PATH];
	UUID_GenerateV7(id, sizeof(id));
	FormatEx(copy, sizeof(copy), "%s/%s.replay", gSpool, id);
	if (!SnapshotLegacy(path, copy)) return false;
	JumpReplayUploadHeader saved;
	if (!ReadJumpReplayUploadHeader(copy, saved) || saved.timestamp != header.timestamp || saved.account != account
		|| saved.typeIndex != type || saved.modeIndex != mode || saved.block != block || saved.distance != distance)
	{
		DeleteFile(copy);
		return false;
	}
	char signature[128];
	FormatEx(signature, sizeof(signature), "pb:%d:%d:%d:%d:%08x:%d", account, type, mode, block, view_as<int>(distance), header.timestamp);
	if (EnqueueJump(signature, id, true, saved)) return true;
	DeleteFile(copy);
	return false;
}

bool SnapshotLegacy(const char[] source, const char[] destination)
{
	int size = FileSize(source);
	if (size <= 0 || size > 16 * 1024 * 1024 || FileExists(destination)) return false;
	File input = OpenFile(source, "rb");
	if (input == null) return false;
	File output = OpenFile(destination, "wb");
	if (output == null)
	{
		delete input;
		return false;
	}
	static int buffer[4096];
	int remaining = size;
	while (remaining > 0)
	{
		int count = remaining < sizeof(buffer) ? remaining : sizeof(buffer);
		if (input.Read(buffer, count, 1) != count || !output.Write(buffer, count, 1)) break;
		remaining -= count;
	}
	bool ok = !remaining && output.Flush() && FileSize(source) == size;
	delete output;
	delete input;
	if (ok && FileSize(destination) == size) return true;
	DeleteFile(destination);
	return false;
}
