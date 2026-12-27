// Shared queue envelope. Kinds 1-3 are compatible with existing jump files.
// Only the endpoint is persisted. Each worker supplies its own API key.
#define TOP_QUEUE_RUN 4

bool WriteJobHeader(File file, int kind, const char[] environment)
{
	int length = strlen(environment);
	return length > 0 && length < 512 && file.WriteInt8(kind)
		&& file.WriteInt16(length) && file.WriteString(environment, false);
}

bool ReadJobHeader(File file, int &kind, char[] environment, int capacity)
{
	int length;
	if (!file.ReadInt8(kind) || !file.ReadInt16(length) || length <= 0 || length >= capacity
		|| file.ReadString(environment, capacity, length) != length) return false;
	environment[length] = 0;
	return strlen(environment) == length;
}

// The stock recorder reuses filenames. Publish only a complete private copy.
bool SnapshotLegacy(const char[] source, const char[] destination, int maxBytes = 16 * 1024 * 1024)
{
	int size = FileSize(source);
	if (size <= 0 || size > maxBytes || FileExists(destination)) return false;
	char part[PLATFORM_MAX_PATH];
	if (strlen(destination) + 5 >= sizeof(part)) return false;
	FormatEx(part, sizeof(part), "%s.part", destination);
	File input = OpenFile(source, "rb");
	if (input == null) return false;
	File output = OpenFile(part, "wb");
	if (output == null)
	{
		delete input;
		return false;
	}
	static int buffer[4096];
	int remaining = size;
	while (remaining > 0)
	{
		// Copy full cells first and preserve any trailing bytes.
		int width = remaining >= 4 ? 4 : 1;
		int count = remaining / width;
		if (count > sizeof(buffer)) count = sizeof(buffer);
		if (input.Read(buffer, count, width) != count || !output.Write(buffer, count, width)) break;
		remaining -= count * width;
	}
	bool ok = !remaining && output.Flush() && FileSize(source) == size;
	delete output;
	delete input;
	if (ok && FileSize(part) == size && RenameFile(destination, part)) return true;
	DeleteFile(part);
	return false;
}
