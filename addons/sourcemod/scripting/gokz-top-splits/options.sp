// GOKZ owns the private cookies and the !o menu. These identifiers must
// stay stable across translations, layout revisions and plugin reloads.
enum SplitPreference
{
	Pref_View,
	Pref_Print,
	Pref_Sound,
	Pref_Values,
	Pref_Scope,
	Pref_Count
}

enum SplitOutput
{
	Output_Chat,
	Output_Hud,
	Output_Off,
	Output_Both // Append to keep the saved value 2 mapped to Off.
}

enum SplitView
{
	View_Off,
	View_Outlines,
	View_Numbered
}

enum SplitValues
{
	Values_Both,
	Values_Times,
	Values_Deltas
}

enum SplitScope
{
	Scope_Both,
	Scope_Section,
	Scope_Total
}

static const char sNames[][] =
{
	"GOKZ.TOP Splits - Outlines",
	"GOKZ.TOP Splits - Print",
	"GOKZ.TOP Splits - Sound",
	"GOKZ.TOP Splits - Values",
	"GOKZ.TOP Splits - Scope"
};
static const char sDescriptions[][] =
{
	"Show split outlines with or without numbers",
	"Show split times in chat, on the HUD, in both or nowhere",
	"Choose a sound for timed split markers",
	"Show times, PB deltas or both",
	"Show the split, the cumulative total or both"
};
// TopMenu alphabetizes unconfigured rows by rendered text. The translated
// labels preserve this order without replacing the server's sorting config.
static const char sLabels[][] = {"Split view", "Split print", "Split sound", "Split values", "Split scope"};
static const char sViewLabels[][] = {"Split off", "Split outlines", "Split numbered"};
static const char sOutputLabels[][] = {"Split chat", "Split HUD", "Split off", "Split chat and HUD"};
static const char sCueLabels[][] = {"Split off", "Timing Pip", "Wood Tap", "Glass Tick"};
static const char sValueLabels[][] = {"Split times and deltas", "Split times only", "Split deltas only"};
static const char sScopeLabels[][] = {"Split and total", "Split only", "Total only"};
static const int sMaximum[] =
{
	sizeof(sViewLabels) - 1, sizeof(sOutputLabels) - 1, sizeof(sCueLabels) - 1,
	sizeof(sValueLabels) - 1, sizeof(sScopeLabels) - 1
};
static TopMenu sMenu;
static TopMenuObject sCategory;
static TopMenuObject sItems[Pref_Count];
static bool sReady;

int Options_Value(int client, SplitPreference pref)
{
	if (!sReady) return 0;
	int value = GOKZ_GetOption(client, sNames[pref]);
	return value >= 0 && value <= sMaximum[pref] ? value : 0;
}

public void GOKZ_OnOptionsMenuCreated(TopMenu menu)
{
	if (sMenu == menu) return;
	sMenu = menu;
	sReady = false;
	sCategory = menu.AddCategory("GOKZ.TOP Splits", Options_Category);
}

public void GOKZ_OnOptionsMenuReady(TopMenu menu)
{
	if (sMenu != menu) GOKZ_OnOptionsMenuCreated(menu);
	if (sReady || sCategory == INVALID_TOPMENUOBJECT) return;
	for (SplitPreference pref; pref < Pref_Count; pref++)
	{
		if (!GOKZ_RegisterOption(sNames[pref], sDescriptions[pref], OptionType_Int, 0, 0, sMaximum[pref]))
		{
			LogError("Could not register %s", sNames[pref]);
			return;
		}
		sItems[pref] = menu.AddItem(sNames[pref], Options_Item, sCategory);
	}
	sReady = true;
	for (int client = 1; client <= MaxClients; client++)
		if (IsClientInGame(client) && AreClientCookiesCached(client)) GOKZ_OnOptionsLoaded(client);
}

public Action Command_Splits(int client, int args)
{
	if (client > 0 && IsClientInGame(client) && !IsFakeClient(client)
		&& sReady && sMenu != null && sCategory != INVALID_TOPMENUOBJECT)
		sMenu.DisplayCategory(sCategory, client);
	return Plugin_Handled;
}

public void Options_Category(TopMenu menu, TopMenuAction action, TopMenuObject item, int client, char[] text, int length)
{
	if (action == TopMenuAction_DisplayTitle || action == TopMenuAction_DisplayOption)
		FormatEx(text, length, "%T", "Split settings", client);
}

public void Options_Item(TopMenu menu, TopMenuAction action, TopMenuObject item, int client, char[] text, int length)
{
	if (!sReady || menu != sMenu) return;
	for (SplitPreference pref; pref < Pref_Count; pref++)
	{
		if (sItems[pref] != item) continue;
		if (action == TopMenuAction_DisplayOption)
		{
			int value = Options_Value(client, pref);
			char label[64];
			switch (pref)
			{
				case Pref_View: FormatEx(label, sizeof(label), "%T", sViewLabels[value], client);
				case Pref_Print: FormatEx(label, sizeof(label), "%T", sOutputLabels[value], client);
				case Pref_Values: FormatEx(label, sizeof(label), "%T", sValueLabels[value], client);
				case Pref_Scope: FormatEx(label, sizeof(label), "%T", sScopeLabels[value], client);
				case Pref_Sound:
				{
					if (value) strcopy(label, sizeof(label), sCueLabels[value]);
					else FormatEx(label, sizeof(label), "%T", sCueLabels[0], client);
				}
			}
			FormatEx(text, length, "%T - %s", sLabels[pref], client, label);
		}
		else if (action == TopMenuAction_DrawOption)
		{
			if (!AreClientCookiesCached(client)) text[0] = ITEMDRAW_DISABLED;
		}
		else if (action == TopMenuAction_SelectOption && IsClientInGame(client) && AreClientCookiesCached(client))
		{
			if (GOKZ_CycleOption(client, sNames[pref]))
			{
				// Only manual selections should audition a sound. Cookie loads
				// and plugin reloads stay silent.
				if (pref == Pref_Sound) Sound_Play(client);
				if (pref == Pref_Print || pref == Pref_Values || pref == Pref_Scope) Split_ClearHud(client);
			}
			menu.Display(client, TopMenuPosition_LastCategory);
		}
		return;
	}
}

public void GOKZ_OnOptionsLoaded(int client)
{
	if (!sReady || IsFakeClient(client)) return;
	// v0.4 saved two switches. Outlines already uses values 0 and 1.
	// Retire an enabled numbers flag once, including numbers-only setups.
	Cookie numbers = FindClientCookie("GOKZ.TOP Splits - Numbers");
	if (numbers != null)
	{
		char previous[12];
		numbers.Get(client, previous, sizeof(previous));
		if (StringToInt(previous) == 1 && GOKZ_SetOption(client, sNames[Pref_View], view_as<int>(View_Numbered)))
			numbers.Set(client, "0");
		delete numbers;
	}
	if (IsClientInGame(client)) Review_Refresh(client);
}

bool Options_VisualChanged(const char[] name)
{
	return StrEqual(name, sNames[Pref_View]);
}
