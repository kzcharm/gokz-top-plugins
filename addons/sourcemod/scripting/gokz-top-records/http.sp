void HTTP_Next()
{
	char environment[512], key[256], server[37];
	GOKZTop_GetHTTPConfig(environment, sizeof(environment), key, sizeof(key));
	if (!key[0] || !GOKZTop_GetServerSteamID(server, sizeof(server))) return;
	char legacy[37];
	gCV_Server.GetString(legacy, sizeof(legacy));
	if (!IsRecordUUID(legacy)) legacy[0] = '\0';
	if (!StrEqual(key, gAuthKey))
	{
		gAuthGeneration -= 2;
		strcopy(gAuthKey, sizeof(gAuthKey), key);
	}
	RecordJob job;
	if (!NextJob(environment, server, legacy, job)) return;
	char id[37], payload[4096], state[32], canonical[37], replay[PLATFORM_MAX_PATH];
	strcopy(id, sizeof(id), job.id);
	strcopy(payload, sizeof(payload), job.payload);
	strcopy(state, sizeof(state), job.state);
	strcopy(canonical, sizeof(canonical), job.canonical);
	strcopy(replay, sizeof(replay), job.replay);
	int upstream = job.upstream, attempts = job.attempts;
	bool eligible = job.eligible, replayDone = job.replayDone;
	if (StrEqual(state, "record") || StrEqual(state, "filters"))
	{
		RecordFilterDecision decision = Eligibility_Payload(environment, payload);
		if (decision == RecordFilters_Unsupported) { Eligibility_Discard(id); return; }
		if (decision == RecordFilters_Unknown)
		{
			if (StrEqual(state, "filters")) gDue.SetValue(id, GetTime() + 15);
			else Queue_State(id, "filters", GetTime() + 15, "Waiting for map record filters");
			return;
		}
		if (StrEqual(state, "filters")) Queue_State(id, "record", 0);
		strcopy(state, sizeof(state), "record");
	}
	char path[256];
	EHTTPMethod method = k_EHTTPMethodPOST;
	strcopy(path, sizeof(path), "/v1/records");
	if (!StrEqual(state, "record"))
	{
		if (upstream > 0 && !StrEqual(state, "replay"))
		{
			strcopy(state, sizeof(state), "reconcile");
			Format(path, sizeof(path), "/v1/records/%s/globalapi", canonical);
			Format(payload, sizeof(payload), "{\"globalapi_id\":%d}", upstream);
		}
		else if (eligible && !replayDone && replay[0] && FileExists(replay))
		{
			if (NeedsRunSnapshot(job))
			{
				if (!SaveRunSnapshot(job, replay)) DeferMissingReplay(id);
				return;
			}
			strcopy(state, sizeof(state), "replay");
			Format(path, sizeof(path), "/v1/records/%s/replay", canonical);
		}
		else
		{
			if (upstream > 0) Queue_State(id, "accepted", GetTime() + 30);
			else if (eligible && !replayDone) DeferMissingReplay(id);
			else Queue_State(id, "done", 0);
			return;
		}
		method = k_EHTTPMethodPUT;
	}
	char url[768];
	if (!GOKZTop_BuildAPIURL(environment, path, url, sizeof(url))) return;
	Handle request = SteamWorks_CreateHTTPRequest(method, url);
	if (request == null) return;
	DataPack pack = new DataPack();
	pack.WriteString(id); pack.WriteString(state); pack.WriteCell(attempts);
	SteamWorks_SetHTTPRequestContextValue(request, pack);
	SteamWorks_SetHTTPCallbacks(request, OnRecordHTTPComplete);
	SteamWorks_SetHTTPRequestHeaderValue(request, "X-Server-Group-Key", key);
	SteamWorks_SetHTTPRequestHeaderValue(request, "Idempotency-Key", id);
	// Large replays need transfer time independent of metadata requests.
	if (StrEqual(state, "replay")) SteamWorks_SetHTTPRequestNetworkActivityTimeout(request, 120);
	SteamWorks_SetHTTPRequestAbsoluteTimeoutMS(request, (StrEqual(state, "replay") ? gCV_ReplayTimeout.IntValue : 60) * 1000);
	bool bodyOK;
	if (StrEqual(state, "replay")) bodyOK = SteamWorks_SetHTTPRequestRawPostBodyFromFile(request, "application/octet-stream", replay);
	else bodyOK = SteamWorks_SetHTTPRequestRawPostBody(request, "application/json", payload, strlen(payload));
	gBusy = true;
	if (!bodyOK || !SteamWorks_SendHTTPRequest(request))
	{
		OnRecordHTTPComplete(request, true, false, view_as<EHTTPStatusCode>(0), pack);
	}
}

public void OnRecordHTTPComplete(Handle request, bool failure, bool successful, EHTTPStatusCode statusCode, DataPack pack)
{
	pack.Reset();
	char id[37], state[32];
	pack.ReadString(id, sizeof(id)); pack.ReadString(state, sizeof(state));
	int attempts = pack.ReadCell(), status = view_as<int>(statusCode);
	delete pack;
	gBusy = false;
	RecordJob job;
	if (!JobRead(id, job)) { delete request; return; }
	Format(gLastStatus, sizeof(gLastStatus), "HTTP %d (%s)", status, state);
	if (status >= 400 && status < 500)
	{
		char detail[1024];
		if (HTTP_ReadBody(request, detail, sizeof(detail))) Format(gLastStatus, sizeof(gLastStatus), "HTTP %d: %s", status, detail);
	}
	if (!failure && successful && status >= 200 && status < 300)
	{
		char response[16384];
		HTTP_ReadBody(request, response, sizeof(response));
		JSON_Object body = json_decode(response);
		gDue.SetValue(id, GetTime() + 30);
		if (body != null)
		{
			if (StrEqual(state, "record"))
			{
				char canonical[37];
				body.GetString("record_uuid", canonical, sizeof(canonical));
				if (IsRecordUUID(canonical))
				{
					strcopy(job.canonical, sizeof(job.canonical), canonical);
					strcopy(job.state, sizeof(job.state), "accepted");
					job.attempts = job.due = 0;
					job.eligible = body.GetBool("replay_eligible");
					if (SaveJob(job)) Call_OnRecordAccepted(id, canonical);
				}
			}
			else if (StrEqual(state, "reconcile"))
			{
				char result[32]; body.GetString("state", result, sizeof(result));
				if (StrEqual(result, "verified"))
				{
					job.upstream = job.attempts = job.due = 0;
					job.eligible = body.GetBool("replay_eligible");
					strcopy(job.state, sizeof(job.state), "replay");
					SaveJob(job);
				}
				else Queue_State(id, "replay", GetTime() + 30, "Upstream reconciliation pending; inspect backend claim");
			}
			else if (body.GetBool("available"))
			{
				job.replayDone = true;
				job.attempts = 0;
				job.due = GetTime() + (job.upstream ? 60 : 300);
				strcopy(job.state, sizeof(job.state), job.upstream ? "accepted" : "done");
				SaveJob(job);
			}
			body.Cleanup(); delete body;
		}
	}
	else if (status == 422 && StrEqual(state, "record"))
	{
		char response[4096];
		if (HTTP_ReadBody(request, response, sizeof(response)) && Eligibility_IsFilterRejection(response)) Eligibility_RejectQueued(id);
		else Queue_State(id, "rejected", 0, gLastStatus);
	}
	else if (status == 401 || (status == 403 && StrEqual(state, "record"))) Queue_State(id, "auth", 0, gLastStatus);
	else if (failure || !successful || status == 404 || status == 408 || status == 429 || status >= 500 || status == 0)
	{
		int delay = RoundToCeil(5.0 * Pow(2.0, float(attempts > 8 ? 8 : attempts)));
		if (delay > 900) delay = 900;
		delay += GetRandomInt(0, delay / 5);
		if (delay > 900) delay = 900;
		char retry[64];
		if (SteamWorks_GetHTTPResponseHeaderValue(request, "Retry-After", retry, sizeof(retry)))
		{
			int requested = StringToInt(retry);
			if (requested > delay) delay = requested;
		}
		job.attempts++;
		job.due = GetTime() + delay;
		strcopy(job.state, sizeof(job.state), state);
		SaveJob(job);
	}
	else Queue_State(id, "rejected", 0, gLastStatus);
	delete request;
}

bool HTTP_ReadBody(Handle request, char[] body, int capacity)
{
	body[0] = '\0';
	int length;
	if (!SteamWorks_GetHTTPResponseBodySize(request, length) || length <= 0 || length >= capacity) return false;
	bool success = SteamWorks_GetHTTPResponseBodyData(request, body, length);
	body[length] = '\0';
	return success;
}
