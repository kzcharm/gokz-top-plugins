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
