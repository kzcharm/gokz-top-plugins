void FetchCurrentMapInfo()
{
	if (gB_CurrentMapInfoInFlight)
	{
		ReviewLog("event=fetch_map_info_skipped reason=in_flight map=%s", gC_CurrentMapName);
		return;
	}

	char encodedMapName[PLATFORM_MAX_PATH * 3];
	URLEncode(gC_CurrentMapName, encodedMapName, sizeof(encodedMapName));

	char query[512];
	Format(query, sizeof(query), "name=%s&limit=1", encodedMapName);

	char url[1024];
	if (!BuildAPIURL(url, sizeof(url), "/v1/maps", query))
	{
		ReviewLog("event=fetch_map_info_aborted reason=missing_base_url map=%s", gC_CurrentMapName);
		return;
	}

	LogAuthMode();
	ReviewLog("event=fetch_map_info map=%s url=%s", gC_CurrentMapName, url);

	Handle request = CreateAPIRequest(k_EHTTPMethodGET, url);
	if (request == INVALID_HANDLE || !DispatchRequest(request, 0, ReviewRequestType_MapInfo))
	{
		if (request != INVALID_HANDLE)
		{
			delete request;
		}
		return;
	}

	gB_CurrentMapInfoInFlight = true;
}

public Action GOKZTop_OnModeSummary(int client, int mode, const char[] wrLine, const char[] pbLine)
{
	if (gB_JoinSummaryPrinted[client]) return Plugin_Continue;
	if (!gB_CurrentMapInfoFetched)
	{
		if (!gB_CurrentMapInfoInFlight) FetchCurrentMapInfo();
		if (gB_CurrentMapInfoInFlight)
		{
			DataPack pack;
			CreateDataTimer(0.25, Timer_PrintJoinSummary, pack, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
			pack.WriteCell(GetClientUserId(client));
			pack.WriteCell(mode);
			pack.WriteFloat(GetEngineTime() + GetRequestTimeoutMS() / 1000.0 + 1.0);
			pack.WriteString(wrLine);
			pack.WriteString(pbLine);
			return Plugin_Handled;
		}
	}
	PrintJoinSummary(client, wrLine, pbLine);
	return Plugin_Handled;
}

public Action Timer_PrintJoinSummary(Handle timer, DataPack pack)
{
	pack.Reset();
	int client = GetClientOfUserId(pack.ReadCell());
	int mode = pack.ReadCell();
	if (!IsValidClientForReview(client) || gB_JoinSummaryPrinted[client] || GOKZ_GetCoreOption(client, Option_Mode) != mode)
	{
		return Plugin_Stop;
	}
	float deadline = pack.ReadFloat();
	if (gB_CurrentMapInfoInFlight && !gB_CurrentMapInfoFetched && GetEngineTime() < deadline) return Plugin_Continue;

	char wrLine[512], pbLine[512];
	pack.ReadString(wrLine, sizeof(wrLine));
	pack.ReadString(pbLine, sizeof(pbLine));
	PrintJoinSummary(client, wrLine, pbLine);
	return Plugin_Stop;
}

void PrintJoinSummary(int client, const char[] wrLine, const char[] pbLine)
{
	gB_JoinSummaryPrinted[client] = true;
	if (wrLine[0]) GOKZ_PrintToChat(client, false, "%s", wrLine);
	if (pbLine[0]) GOKZ_PrintToChat(client, false, "%s", pbLine);
	PrintCurrentMapSummary(client);
}

void HandleCurrentMapInfoSuccess(const char[] body)
{
	gB_CurrentMapInfoInFlight = false;
	gB_CurrentMapInfoFetched = true;
	gI_CurrentMapID = 0;
	gF_CurrentMapOverallAvg = -1.0;
	gF_CurrentMapGameplayAvg = -1.0;
	gF_CurrentMapVisualsAvg = -1.0;
	gI_CurrentMapReviewsCount = 0;
	gI_CurrentMapGameplayCount = 0;
	gI_CurrentMapVisualsCount = 0;
	gI_CurrentMapCommentsCount = 0;

	if (!LooksLikeJson(body))
	{
		ResumePendingSubmissionsAfterMapInfo();
		return;
	}

	char mapRow[4096];
	if (!ExtractFirstObjectFromRootArray(body, mapRow, sizeof(mapRow)))
	{
		ResumePendingSubmissionsAfterMapInfo();
		return;
	}

	gI_CurrentMapID = JsonGetOptionalInt(mapRow, "id");

	char reviewSummary[512];
	if (ExtractJsonObject(mapRow, "review_summary", reviewSummary, sizeof(reviewSummary)))
	{
		gF_CurrentMapOverallAvg = JsonGetOptionalFloat(reviewSummary, "overall_avg");
		gF_CurrentMapGameplayAvg = JsonGetOptionalFloat(reviewSummary, "gameplay_avg");
		gF_CurrentMapVisualsAvg = JsonGetOptionalFloat(reviewSummary, "visuals_avg");
		gI_CurrentMapReviewsCount = JsonGetOptionalInt(reviewSummary, "reviews_count");
		gI_CurrentMapGameplayCount = JsonGetOptionalInt(reviewSummary, "gameplay_count");
		gI_CurrentMapVisualsCount = JsonGetOptionalInt(reviewSummary, "visuals_count");
		gI_CurrentMapCommentsCount = JsonGetOptionalInt(reviewSummary, "comments_count");
	}

	ReviewLog(
		"event=map_info_success map=%s map_id=%d overall_avg=%.2f gameplay_avg=%.2f gameplay_count=%d visuals_avg=%.2f visuals_count=%d reviews=%d comments=%d",
		gC_CurrentMapName,
		gI_CurrentMapID,
		gF_CurrentMapOverallAvg,
		gF_CurrentMapGameplayAvg,
		gI_CurrentMapGameplayCount,
		gF_CurrentMapVisualsAvg,
		gI_CurrentMapVisualsCount,
		gI_CurrentMapReviewsCount,
		gI_CurrentMapCommentsCount
	);
	ResumePendingSubmissionsAfterMapInfo();
}

void PrintCurrentMapSummary(int client)
{
	if (!IsValidClientForReview(client) || gI_CurrentMapID <= 0)
	{
		return;
	}

	if (gI_CurrentMapReviewsCount <= 0 || gF_CurrentMapOverallAvg < 0.0)
	{
		return;
	}

	char stars[32];
	BuildStarsFloat(gF_CurrentMapOverallAvg, stars, sizeof(stars));
	char ratingText[16];
	FormatEx(ratingText, sizeof(ratingText), "%.2f", gF_CurrentMapOverallAvg);
	ReviewPrintToChat(client, "%t", "Reviews Summary - Overall", ratingText, stars, gI_CurrentMapReviewsCount);
}

public Action Timer_PromptRateIfNeeded(Handle timer, any userId)
{
	int client = GetClientOfUserId(userId);
	if (!IsValidClientForReview(client) || HasAnyCachedReview(client))
	{
		return Plugin_Stop;
	}

	gB_RatePromptPending[client] = true;
	gF_RatePromptRequestedAt[client] = GetGameTime();
	FetchMyReview(client, true);
	return Plugin_Stop;
}
