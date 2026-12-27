static void Split_FormatClock(int ms, char[] text, int size)
{
	// Round the full magnitude before splitting off minutes (59.995 -> 1:00.00).
	int hundredths = ms / 10 + (ms % 10 >= 5 ? 1 : 0);
	int seconds = hundredths / 100;
	if (seconds >= 60)
	{
		FormatEx(text, size, "%d:%02d.%02d", seconds / 60, seconds % 60, hundredths % 100);
	}
	else
	{
		FormatEx(text, size, "%d.%02d", seconds, hundredths % 100);
	}
}

static void Split_FormatInterval(int ms, int delta, char[] text, int size)
{
	if (ms == SPLIT_MISSING)
	{
		strcopy(text, size, "—");
		return;
	}

	char clock[20], change[20];
	Split_FormatClock(ms, clock, sizeof(clock));
	if (delta == SPLIT_MISSING)
	{
		FormatEx(text, size, "{default}%s{grey} (—)", clock);
		return;
	}

	// Avoid displaying -0.00 or coloring a rounded tie.
	if (delta > -5 && delta < 5) delta = 0;
	Split_FormatClock(delta < 0 ? -delta : delta, change, sizeof(change));
	FormatEx(text, size, "{default}%s{grey} (%s%s%s{grey})", clock,
		delta < 0 ? "{green}" : (delta > 0 ? "{red}" : "{grey}"),
		delta < 0 ? "-" : "+", change);
}

void Split_Display(int client, int section, int count, int duration,
	int durationDelta, int arrival, int arrivalDelta)
{
	char interval[80], total[80], message[256];
	Split_FormatInterval(duration, durationDelta, interval, sizeof(interval));
	Split_FormatInterval(arrival, arrivalDelta, total, sizeof(total));

	// Resolve this plugin's phrase for the runner before handing it to GOKZ core.
	FormatEx(message, sizeof(message), "%T", "Split Progress", client,
		section, count, interval, total);
	GOKZ_PrintToChat(client, true, "%s", message);
}
