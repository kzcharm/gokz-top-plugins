#define LJROOM_DEFAULT_DISTANCE 260
#define LJROOM_MAX_RESPONSE_LENGTH 65536
#define LJROOM_USER_AGENT "gokz-top-ljroom/" ... GOKZ_VERSION

enum SpotField
{
	Spot_Distance = 0,
	Spot_RoomRank,
	Spot_OriginX,
	Spot_OriginY,
	Spot_OriginZ,
	Spot_Pitch,
	Spot_Yaw,
	Spot_FieldCount
};

ArrayList gA_Spots;
Cookie gC_DefaultDistance;
bool gB_DataReady;
bool gB_DataLoading;
int gI_LoadGeneration;
char gC_CurrentMap[PLATFORM_MAX_PATH];
char gC_ResponseBuffer[LJROOM_MAX_RESPONSE_LENGTH];

#include "gokz-top-ljroom/parse.sp"
#include "gokz-top-ljroom/http.sp"
#include "gokz-top-ljroom/commands.sp"

void Rooms_Init()
{
	LoadTranslations("gokz-common.phrases");
	LoadTranslations("gokz-top-ljroom.phrases");

	gA_Spots = new ArrayList(view_as<int>(Spot_FieldCount));
	gC_DefaultDistance = new Cookie(
		"gokz_ljroom_default_distance",
		"Preferred LJ block distance used by !lj",
		CookieAccess_Private
	);
	RegisterRoomCommands();
}

public void OnAllPluginsLoaded()
{
	gCV_APIBaseURL = FindConVar("gokz_top_api_base_url");
	gCV_RequestTimeout = FindConVar("gokz_top_request_timeout");
	if (gCV_APIBaseURL == null || gCV_RequestTimeout == null)
	{
		SetFailState("gokz-top-core shared HTTP ConVars are unavailable");
	}
}

public void OnPluginEnd()
{
	delete gA_Spots;
	delete gC_DefaultDistance;
}

public void OnConfigsExecuted()
{
	FindSharedConVars();
	if (gRoomsEnabled.BoolValue) BeginMapLoad();
	if (gReviewsEnabled.BoolValue) FetchCurrentMapInfo();
}
