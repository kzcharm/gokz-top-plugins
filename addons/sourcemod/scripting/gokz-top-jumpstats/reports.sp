// Keep only recent normal-style landings. An asynchronous PB callback must
// match a landing from this connection before it can create a ranked report.
#define REPORT_HISTORY 8
#define REPORT_SIZE 12288

enum struct Landing
{
	int userID;
	int mode;
	int time;
	Jump jump;
	int reported;
}

Landing gLandings[MAXPLAYERS + 1][REPORT_HISTORY];
int gNextLanding[MAXPLAYERS + 1];
char gReportBody[REPORT_SIZE];
bool gReporting;

void RememberLanding(Jump jump, int mode)
{
	int client = jump.jumper;
	int index = gNextLanding[client];
	gLandings[client][index].userID = GetClientUserId(client);
	gLandings[client][index].mode = mode;
	gLandings[client][index].time = GetTime();
	gLandings[client][index].jump = jump;
	gLandings[client][index].reported = 0;
	gNextLanding[client] = (index + 1) % REPORT_HISTORY;
}

bool BuildReport(char[] body, int length, int account, Jump jump, int mode, int block, float distance, float sync, float pre, float maximum, int timestamp)
{
	char steam[32], modeName[8], typeName[8], units[32], blockValue[12];
	if (account <= 0 || !GetModeName(mode, modeName, sizeof(modeName)) || !GetJumpTypeName(jump.type, typeName, sizeof(typeName))
		|| !FormatJumpDistance(distance, units, sizeof(units)) || jump.strafes < 1 || jump.duration < 1) return false;
	AccountToSteam64(account, steam, sizeof(steam));
	if (block > 0) IntToString(block, blockValue, sizeof(blockValue));
	else strcopy(blockValue, sizeof(blockValue), "null");
	int pos = FormatEx(body, length,
		"{\"player_steamid64\":\"%s\",\"mode\":\"%s\",\"type\":\"%s\",\"distance\":%s,\"block\":%s,\"strafes\":%d,\"sync_percent\":%d,\"pre_speed\":%.2f,\"max_speed\":%.2f,\"jumped_at_unix\":%d",
		steam, modeName, typeName, units, blockValue, jump.strafes, RoundToNearest(sync), pre, maximum, timestamp);
	if (pos >= length - 2) return false;
	int headline = pos;
	pos += FormatEx(body[pos], length-pos,
		",\"w_count\":%d,\"overlap_count\":%d,\"dead_air_count\":%d,\"width\":%.4f,\"height\":%.4f,\"offset\":%.4f,\"crouched_ticks\":%d,\"deviation\":%.4f,\"strafe_stats\":[",
		jump.releaseW > 0 ? jump.releaseW : 0, jump.overlap, jump.deadair, FloatAbs(jump.width) / jump.strafes, jump.height, jump.offset, jump.crouchTicks, jump.deviation);
	for (int i = 1; i <= jump.strafes; i++)
	{
		if (i >= JS_MAX_TRACKED_STRAFES || jump.strafes_ticks[i] <= 0)
		{
			strcopy(body[headline], length-headline, "}");
			return true;
		}
		if (pos >= length - 256) return false;
		pos += FormatEx(body[pos], length-pos,
			"%s{\"index\":%d,\"sync_percent\":%d,\"gain\":%.4f,\"loss\":%.4f,\"airtime_percent\":%d,\"width\":%.4f,\"overlap_count\":%d,\"dead_air_count\":%d}",
			i == 1 ? "" : ",", i, RoundToNearest(100.0 * jump.strafes_gainTicks[i] / jump.strafes_ticks[i]),
			jump.strafes_gain[i], FloatAbs(jump.strafes_loss[i]), RoundToNearest(100.0 * jump.strafes_ticks[i] / jump.duration),
			FloatAbs(jump.strafes_width[i]), jump.strafes_overlap[i], jump.strafes_deadair[i]);
	}
	if (pos >= length - 3) return false;
	strcopy(body[pos], length-pos, "]}");
	return true;
}

public void GOKZ_DB_OnJumpstatPB(int client, int jumpType, int mode, float distance, int block, int strafes, float sync, float pre, float maximum, int airtime)
{
	if (!gJumpEnabled.BoolValue) return;
	if (!IsValidUploadClient(client)) return;
	if (ReplayDistanceAllowed(distance) && !LibraryExists("gokz-replays-jump-saved") && LibraryExists("gokz-replays")
		&& mode >= 0 && mode < MODE_COUNT && IsRetainableJumpType(jumpType) && RefreshEnvironment())
	{
		ScheduleLegacyPB(GetSteamAccountID(client), jumpType, mode, distance, block);
	}
	for (int k = 1; k <= REPORT_HISTORY; k++)
	{
		int i = (gNextLanding[client] + REPORT_HISTORY - k) % REPORT_HISTORY;
		if (gLandings[client][i].userID != GetClientUserId(client) || gLandings[client][i].mode != mode
			|| GetTime() - gLandings[client][i].time > 60) continue;
		Jump jump;
		jump = gLandings[client][i].jump;
		if (jump.type != jumpType || jump.strafes != strafes || (block > 0 && jump.block != block)
			|| FloatAbs(jump.distance - distance) > 0.0001 || FloatAbs(jump.preSpeed - pre) > 0.006
			|| FloatAbs(jump.maxSpeed - maximum) > 0.006 || FloatAbs(jump.sync - sync) > 0.006
			|| RoundToNearest(jump.duration * GetTickInterval() * 10000.0) != airtime) continue;
		int category = block > 0 ? 2 : 1;
		if (gLandings[client][i].reported & category) return;
		static char body[REPORT_SIZE];
		if (!BuildReport(body, sizeof(body), GetSteamAccountID(client), jump, mode, block, distance, sync, pre, maximum, GetTime())) return;
		if (!RefreshEnvironment()) return;
		if (ReplayDistanceAllowed(distance) && LibraryExists("gokz-replays"))
		{
			HoldReport(GetSteamAccountID(client), mode, jumpType, distance, block, body);
			gLandings[client][i].reported |= category;
			return;
		}
		char id[UUID_STRING_LENGTH];
		UUID_GenerateV7(id, sizeof(id));
		if (PublishJob(id, Queue_Report, body)) gLandings[client][i].reported |= category;
		return;
	}
}
