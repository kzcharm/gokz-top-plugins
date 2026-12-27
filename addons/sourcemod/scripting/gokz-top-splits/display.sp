// CS:GO applies one colour to a whole HUD message. The two clocks can
// disagree, so they need separate synchronizers and independent colours.
static Handle sSectionHud, sTotalHud;

void Split_InitHud()
{
	sSectionHud = CreateHudSynchronizer();
	sTotalHud = CreateHudSynchronizer();
}

void Split_ClearHud(int client)
{
	if (!IsClientInGame(client) || IsFakeClient(client)) return;
	if (sSectionHud != null) ClearSyncHud(client, sSectionHud);
	if (sTotalHud != null) ClearSyncHud(client, sTotalHud);
}

static void Split_FormatClock(int ms, char[] text, int size)
{
	// Round the full magnitude before splitting off minutes (59.995 -> 1:00.00).
	int hundredths = ms / 10 + (ms % 10 >= 5 ? 1 : 0);
	int seconds = hundredths / 100;
	if (seconds >= 60)
		FormatEx(text, size, "%d:%02d.%02d", seconds / 60, seconds % 60, hundredths % 100);
	else
		FormatEx(text, size, "%d.%02d", seconds, hundredths % 100);
}

// The sign drives both formats. Keep a tie at the displayed precision neutral.
int Split_DeltaSign(int delta)
{
	if (delta == SPLIT_MISSING || (delta > -5 && delta < 5)) return 0;
	return delta < 0 ? -1 : 1;
}

void Split_FormatInterval(int ms, int delta, SplitValues values, bool chat, char[] text, int size)
{
	// Use ASCII placeholders on the CS:GO HUD.
	if (ms == SPLIT_MISSING)
	{
		strcopy(text, size, chat ? "—" : "--");
		return;
	}

	text[0] = '\0';
	char clock[20];
	if (values != Values_Deltas)
	{
		Split_FormatClock(ms, clock, sizeof(clock));
		FormatEx(text, size, chat ? "{default}%s{grey}" : "%s", clock);
		if (values == Values_Times) return;
		StrCat(text, size, " ");
	}

	if (delta == SPLIT_MISSING)
	{
		StrCat(text, size, chat ? "(—)" : "(--)");
		return;
	}
	int sign = Split_DeltaSign(delta);
	Split_FormatClock(sign == 0 ? 0 : (sign < 0 ? -delta : delta), clock, sizeof(clock));
	char change[48];
	if (chat)
		FormatEx(change, sizeof(change), "(%s%s%s{grey})",
			sign < 0 ? "{green}" : (sign > 0 ? "{red}" : "{grey}"), sign < 0 ? "-" : "+", clock);
	else
		FormatEx(change, sizeof(change), "(%s%s)", sign < 0 ? "-" : "+", clock);
	StrCat(text, size, change);
}

static void Split_HudRow(int client, Handle sync, float y, int delta, const char[] message)
{
	int sign = Split_DeltaSign(delta);
	if (sign < 0) SetHudTextParams(-1.0, y, 2.5, 110, 245, 155, 255, 0, 0.0, 0.0, 0.2);
	else if (sign > 0) SetHudTextParams(-1.0, y, 2.5, 255, 120, 110, 255, 0, 0.0, 0.0, 0.2);
	else SetHudTextParams(-1.0, y, 2.5, 245, 230, 198, 255, 0, 0.0, 0.0, 0.2);
	ShowSyncHudText(client, sync, "%s", message);
}

void Split_Display(int client, int section, int count, int duration,
	int durationDelta, int arrival, int arrivalDelta)
{
	SplitOutput output = view_as<SplitOutput>(Options_Value(client, Pref_Print));
	if (output == Output_Off) return;
	SplitValues values = view_as<SplitValues>(Options_Value(client, Pref_Values));
	SplitScope scope = view_as<SplitScope>(Options_Value(client, Pref_Scope));
	if (output == Output_Chat || output == Output_Both)
		Split_DisplayChannel(client, true, values, scope, section, count, duration, durationDelta, arrival, arrivalDelta);
	if (output == Output_Hud || output == Output_Both)
		Split_DisplayChannel(client, false, values, scope, section, count, duration, durationDelta, arrival, arrivalDelta);
}

static void Split_DisplayChannel(int client, bool chat, SplitValues values, SplitScope scope,
	int section, int count, int duration, int durationDelta, int arrival, int arrivalDelta)
{
	char value[80], split[144], total[144];
	if (scope != Scope_Total)
	{
		Split_FormatInterval(duration, durationDelta, values, chat, value, sizeof(value));
		FormatEx(split, sizeof(split), "%T", chat ? "Split chat section" : "Split HUD section", client,
			section, count, value);
		if (!chat) Split_HudRow(client, sSectionHud, 0.215, durationDelta, split);
	}
	if (scope != Scope_Section)
	{
		Split_FormatInterval(arrival, arrivalDelta, values, chat, value, sizeof(value));
		FormatEx(total, sizeof(total), "%T", chat ? "Split chat total" : "Split HUD total", client, value);
		if (!chat) Split_HudRow(client, sTotalHud, scope == Scope_Both ? 0.255 : 0.215, arrivalDelta, total);
	}
	if (!chat) return;
	if (scope == Scope_Both) GOKZ_PrintToChat(client, true, "%s · %s", split, total);
	else GOKZ_PrintToChat(client, true, "%s", scope == Scope_Section ? split : total);
}
