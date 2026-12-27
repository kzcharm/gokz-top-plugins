// Cookie value 0 is silent. Value 1 retains the original on/off cue.
static const char sSamples[][] =
{
	"*/gokz-top/splits/marker_v1.wav",
	"*/gokz-top/splits/wood_tap_v1.wav",
	"*/gokz-top/splits/glass_tick_v1.wav"
};
static bool sSoundReady[sizeof(sSamples)];

void Sound_Map()
{
	int table = FindStringTable("soundprecache");
	for (int i = 0; i < sizeof(sSamples); i++)
	{
		sSoundReady[i] = false;
		char file[PLATFORM_MAX_PATH];
		FormatEx(file, sizeof(file), "sound/%s", sSamples[i][2]);
		if (table == INVALID_STRING_TABLE || !FileExists(file, true))
		{
			LogError("Split sound unavailable, check %s and soundprecache", file);
			continue;
		}
		AddFileToDownloadsTable(file);
		PrecacheSound(sSamples[i], true);
		// A late load can leave the network string table locked.
		if (FindStringIndex(table, sSamples[i]) == INVALID_STRING_INDEX)
		{
			bool locked = LockStringTables(false);
			AddToStringTable(table, sSamples[i]);
			LockStringTables(locked);
		}
		sSoundReady[i] = FindStringIndex(table, sSamples[i]) != INVALID_STRING_INDEX;
		if (sSoundReady[i]) LogMessage("Split sound ready: %s", sSamples[i]);
		else LogError("Failed to precache %s", sSamples[i]);
	}
}

// A menu preview and a real marker use the same path, gain and recipient.
void Sound_Play(int client)
{
	int index = Options_Value(client, Pref_Sound) - 1;
	if (index >= 0 && index < sizeof(sSamples) && sSoundReady[index])
		GOKZ_EmitSoundToClient(client, sSamples[index], 0.65, "Split Marker");
}
