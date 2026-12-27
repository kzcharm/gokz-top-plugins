// Every stroke belongs to one viewer and expires on its own.
static void Outline_Beam(int client, int beam, const int color[4], const float a[3], const float b[3])
{
	TE_SetupBeamPoints(a, b, beam, 0, 0, 0, 0.65, 2.3, 2.3, 0, 0.0, color, 0);
	TE_SendToClient(client);
}

// The bounds center can fall in a notch. Find the widest interior span
// through the center, keeping the original label position when inside.
void Outline_PatchAnchor(const SplitMarker mark, float center[3])
{
	float cuts[MAX_POINTS];
	int count = 0;
	for (int i = 0; i < mark.count; i++)
	{
		int a = i * 3, b = (i + 1) % mark.count * 3;
		float y1 = mark.xyz[a + 1], y2 = mark.xyz[b + 1];
		if ((y1 > center[1]) == (y2 > center[1])) continue;
		float t = (center[1] - y1) / (y2 - y1);
		cuts[count++] = mark.xyz[a] + (mark.xyz[b] - mark.xyz[a]) * t;
	}
	if (count < 2) return;
	SortFloats(cuts, count, Sort_Ascending);
	float best = 0.0, anchor = center[0];
	for (int i = 0; i + 1 < count; i += 2)
	{
		if (cuts[i] < center[0] && center[0] < cuts[i + 1]) return;
		float width = cuts[i + 1] - cuts[i];
		if (width <= best) continue;
		best = width;
		anchor = cuts[i] + width * 0.5;
	}
	center[0] = anchor;
}

static void Outline_Arrow(int client, int beam, const int color[4], const SplitMarker mark, const float center[3])
{
	int axis = mark.axis, side = 1 - axis;
	float tail[3], tip[3];
	tail = center;
	tail[2] -= 8.0;
	tip = tail;
	tail[axis] -= mark.sign * 22.0;
	tip[axis] += mark.sign * 22.0;
	Outline_Beam(client, beam, color, tail, tip);
	tail[axis] = center[axis] + mark.sign * 8.0;
	tail[side] -= 10.0;
	Outline_Beam(client, beam, color, tail, tip);
	tail[side] += 20.0;
	Outline_Beam(client, beam, color, tail, tip);
}

// Seven-segment labels face the viewer, including from steep overhead angles.
static void Outline_Number(int client, int beam, const int color[4], int number, const float center[3])
{
	static const int digits[] = {63, 6, 91, 79, 102, 109, 125, 7, 127, 111};
	static const int lines[][4] =
	{
		{-1, 2, 1, 2}, {1, 2, 1, 1}, {1, 1, 1, 0}, {-1, 0, 1, 0},
		{-1, 1, -1, 0}, {-1, 2, -1, 1}, {-1, 1, 1, 1}
	};
	float eye[3], delta[3], angles[3], right[3], up[3];
	GetClientEyePosition(client, eye);
	MakeVectorFromPoints(eye, center, delta);
	GetVectorAngles(delta, angles);
	GetAngleVectors(angles, NULL_VECTOR, right, up);
	char value[4];
	int length = IntToString(number, value, sizeof(value));
	for (int pos = 0; pos < length; pos++)
	{
		int digit = value[pos] - '0';
		float offset = (pos - (length - 1) * 0.5) * 15.0;
		float width = digit == 1 ? 0.0 : 5.0;
		for (int i = 0; i < sizeof(lines); i++)
		{
			if (!(digits[digit] & (1 << i))) continue;
			float a[3], b[3];
			for (int j = 0; j < 3; j++)
			{
				a[j] = center[j] + right[j] * (offset + width * lines[i][0]) + up[j] * 8.0 * (lines[i][1] - 1);
				b[j] = center[j] + right[j] * (offset + width * lines[i][2]) + up[j] * 8.0 * (lines[i][3] - 1);
			}
			Outline_Beam(client, beam, color, a, b);
		}
	}
}

void Outline_Draw(int client, int slot, int index, int beam, bool numbers)
{
	static const int colors[][4] =
	{
		{255, 176, 21, 255}, // Forward gate
		{35, 231, 255, 255}, // Landing surface
		{255, 50, 180, 255}  // Course teleporter
	};
	SplitMarker mark;
	mark = gMarks[slot][index];
	int kind = view_as<int>(mark.kind);
	float center[3];
	center = mark.center;

	// Connect the actual 3D vertices, including the closing edge. Lift
	// horizontal patches slightly to keep them visible above the floor.
	float a[3], b[3];
	for (int i = 0; i < mark.count; i++)
	{
		int next = (i + 1) % mark.count;
		for (int j = 0; j < 3; j++)
		{
			a[j] = mark.xyz[3 * i + j];
			b[j] = mark.xyz[3 * next + j];
		}
		if (mark.flat)
		{
			a[2] += 2.0;
			b[2] += 2.0;
		}
		Outline_Beam(client, beam, colors[kind], a, b);
	}
	if (mark.kind == Split_Gate)
	{
		Outline_Arrow(client, beam, colors[kind], mark, center);
		center[2] += 10.0;
	}
	else if (mark.flat)
	{
		if (numbers)
		{
			a = center;
			b = center;
			a[2] += 3.0;
			b[2] += 24.0;
			Outline_Beam(client, beam, colors[kind], a, b);
		}
		center[2] += 38.0;
	}
	if (numbers) Outline_Number(client, beam, colors[kind], index + 1, center);
}
