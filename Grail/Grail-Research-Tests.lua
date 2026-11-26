--
--	Grail Research Tests
--
--	In-game queries for database contributors, loaded after Grail-Research.lua.  They need
--	no setup: every command prints to the chat frame (with the quest and map names next to
--	the numbers) and writes the same line to the tracking log (TEST: ...), which ends up in the
--	saved variables, so the results can be read from the file without copying chat lines.
--	What NPCs offer (gossip, greeting, quest details) is written by the research module
--	itself while /grail research is on.
--
--		/grail test flags				level, all quest lists below, resets and renown
--		/grail test q <questId|list> ...	flags of the listed quests or lists (C = this character
--										completed, A = account completed, L = in the quest log)
--		/grail test info <questId>		flags, quest log entry fields and objectives of one quest
--		/grail test offers [mapId]		the quest offers of a map (default: the player's map and its
--										parent), with type and quest hub; offers are only hints, the
--										gossip of the NPC is the proof
--		/grail test target				name, GUID type, id (also of dead targets), map, position
--
--	UTF-8 file
--

if nil == Grail or nil == Grail.RegisterSlashOption then return end

local Grail = Grail
local strformat, strgsub, strlower, strmatch = string.format, string.gsub, string.lower, string.match
local tconcat, tinsert, tsort = table.concat, table.insert, table.sort
local pairs, ipairs, select, tonumber, tostring, type = pairs, ipairs, select, tonumber, tostring, type
local pcall = pcall
local UnitGUID, UnitName, UnitLevel = UnitGUID, UnitName, UnitLevel
local strsplit = strsplit

--	Quest lists for /grail test flags and /grail test q <name>, in the order flags prints them.
local listOrder = { "kampagne", "brek", "prey", "weitere", "k4" }
local lists = {
	kampagne = { 86650, 86652, 86665, 90772, 86666, 86708, 86867, 91958, 91062, 86898, 91787, 91967, 91854 },
	brek = { 94867, 94868, 94869, 94870, 94882, 94883 },
	prey = { 96004, 96466, 96474, 96503, 96532, 96525, 92926, 95114 },
	weitere = { 93051, 93667, 90481, 89565, 92450, 93093, 93094, 93178, 91406, 93257 },
	k4 = {},
	}
for questId = 93528, 93543 do tinsert(lists.k4, questId) end

--	Chat output from an event handler taints the chat frame, so the message is sent through
--	securecallfunction when it exists (the same reason as securePrint in Grail-Research.lua).
local function out(...)
	local parts = {}
	for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
	local text = tconcat(parts, " ")
	local frame = DEFAULT_CHAT_FRAME
	if frame then
		if securecallfunction then
			securecallfunction(frame.AddMessage, frame, "|cff66ccffGrailTest|r " .. text)
		else
			frame:AddMessage("|cff66ccffGrailTest|r " .. text)
		end
	end
	if Grail.GDE and Grail._AddTrackingMessage then
		pcall(Grail._AddTrackingMessage, Grail, "TEST: " .. strgsub(strgsub(text, "|c%x%x%x%x%x%x%x%x", ""), "|r", ""))
	end
end

local function safe(func, ...)
	local ok, err = pcall(func, ...)
	if not ok then out("FEHLER:", err) end
end

local function questName(questId)
	local name = C_QuestLog and C_QuestLog.GetTitleForQuestID and C_QuestLog.GetTitleForQuestID(questId)
	if nil == name and C_QuestLog and C_QuestLog.RequestLoadQuestByID then C_QuestLog.RequestLoadQuestByID(questId) end
	return name or (Grail.quest and Grail.quest.name and Grail.quest.name[questId]) or nil
end

local function mapName(mapId)
	local info = mapId and C_Map and C_Map.GetMapInfo and C_Map.GetMapInfo(mapId)
	return info and info.name or "?"
end

local function flagsText(list)
	local parts = {}
	for _, questId in ipairs(list) do
		local character = C_QuestLog.IsQuestFlaggedCompleted(questId) and "C" or "-"
		local account = C_QuestLog.IsQuestFlaggedCompletedOnAccount and C_QuestLog.IsQuestFlaggedCompletedOnAccount(questId) and "A" or "-"
		local inLog = C_QuestLog.IsOnQuest(questId) and "L" or "-"
		local name = questName(questId)
		parts[#parts + 1] = questId .. (name and (" \"" .. name .. "\"") or "") .. ":" .. character .. account .. inLog
	end
	return tconcat(parts, " ")
end

local commands = {}

function commands.flags()
	out("Stufe", UnitLevel("player"), "C=Charakter A=Konto L=im Log")
	for _, name in ipairs(listOrder) do out(name, flagsText(lists[name])) end
	out("Reset in Stunden: Woche", strformat("%.1f", C_DateAndTime.GetSecondsUntilWeeklyReset() / 3600),
		"Tag", strformat("%.1f", C_DateAndTime.GetSecondsUntilDailyReset() / 3600))
	if C_MajorFactions and C_MajorFactions.GetCurrentRenownLevel then
		out("Ruf Amani/Hara'ti/Silbermond", C_MajorFactions.GetCurrentRenownLevel(2696),
			C_MajorFactions.GetCurrentRenownLevel(2704), C_MajorFactions.GetCurrentRenownLevel(2710))
	end
end

function commands.q(arg)
	local list = {}
	for word in (arg or ""):gmatch("%S+") do
		local questId = tonumber(word)
		if questId then
			tinsert(list, questId)
		elseif lists[strlower(word)] then
			for _, id in ipairs(lists[strlower(word)]) do tinsert(list, id) end
		else
			out("Unbekannte Liste", word, "- bekannt:", tconcat(listOrder, " "))
		end
	end
	if #list == 0 then out("Aufruf: /grail test q 94867 91406 ... oder /grail test q " .. tconcat(listOrder, "|")) return end
	out("Stufe", UnitLevel("player"), flagsText(list))
	--	quest titles are requested from the server, so a second line follows with the names that arrived
	C_Timer.After(2, function() safe(function() out("Mit Namen (nachgeladen):", flagsText(list)) end) end)
end

function commands.info(arg)
	local questId = tonumber(arg)
	if not questId then out("Aufruf: /grail test info 96004") return end
	out("Stufe", UnitLevel("player"), flagsText({ questId }))
	local index = C_QuestLog.GetLogIndexForQuestID(questId)
	if not index then out("Quest", questId, "nicht im Questlog") return end
	local fields = {}
	for key, value in pairs(C_QuestLog.GetInfo(index) or {}) do
		if type(value) ~= "table" and value ~= false and value ~= 0 and value ~= "" then
			fields[#fields + 1] = key .. "=" .. tostring(value)
		end
	end
	tsort(fields)
	out("Logeintrag", questId, "Index", index, tconcat(fields, " "))
	out("Questtyp", tostring(C_QuestLog.GetQuestType and C_QuestLog.GetQuestType(questId)),
		"Stufe der Quest", tostring(C_QuestLog.GetQuestDifficultyLevel and C_QuestLog.GetQuestDifficultyLevel(questId)),
		"Mindeststufe", tostring(C_QuestLog.GetQuestMinLevel and C_QuestLog.GetQuestMinLevel(questId)))
	for i, objective in ipairs(C_QuestLog.GetQuestObjectives(questId) or {}) do
		out("  Ziel", i, objective.text or "?", objective.finished and "fertig" or "")
	end
end

--	The offers come from Grail.research.MapOffers (quest lines, force visible quests, tasks and
--	quest hubs, the map pins as a fallback), the same source the QUESTPIN lines use.
function commands.offers(arg)
	local R = Grail.research
	if nil == R or nil == R.MapOffers then out("Research-Modul fehlt") return end
	local maps = {}
	local mapId = tonumber(arg)
	if mapId then
		maps[1] = mapId
	else
		local playerMap = C_Map.GetBestMapForUnit("player")
		if playerMap then
			maps[1] = playerMap
			local info = C_Map.GetMapInfo(playerMap)
			if info and info.parentMapID and info.parentMapID > 0 then maps[2] = info.parentMapID end
		end
	end
	if #maps == 0 then out("Keine Karte") return end
	if C_QuestLine and C_QuestLine.RequestQuestLinesForMap then
		for _, id in ipairs(maps) do C_QuestLine.RequestQuestLinesForMap(id) end
	end
	out("Angebote werden angefordert, Ausgabe in 3 Sekunden ...")
	C_Timer.After(3, function()
		safe(function()
			for _, id in ipairs(maps) do
				local offers, source = R.MapOffers(id)
				local ids = {}
				for questId in pairs(offers) do tinsert(ids, questId) end
				tsort(ids)
				out("Karte", id, mapName(id), "Stufe", UnitLevel("player"), "Angebote", #ids, "Quelle", source)
				for _, questId in ipairs(ids) do
					local offer = offers[questId]
					out("  " .. questId, offer.name or questName(questId) or "?", offer.kind or "?",
						strformat("%.1f,%.1f", (offer.x or 0) * 100, (offer.y or 0) * 100), offer.hub and ("hub=" .. offer.hub) or "")
				end
			end
		end)
	end)
end

function commands.target()
	local guid = UnitGUID("target")
	local parts = guid and { strsplit("-", guid) } or {}
	local mapId = C_Map.GetBestMapForUnit("player")
	local position = mapId and C_Map.GetPlayerMapPosition(mapId, "player")
	out("Ziel", UnitName("target") or "?", "Typ", parts[1] or "?", "NPC-ID", parts[6] or "?", "Karte", mapId or "?", mapName(mapId),
		position and strformat("%.2f,%.2f", position.x * 100, position.y * 100) or "?", "Stufe", UnitLevel("player"),
		"Grail", Grail.Coordinates and Grail:Coordinates() or "?")
end

function commands.log()
	out("Der Gossip-Logger ist jetzt Teil des Research-Moduls: /grail research einschalten, die Zeilen GOSSIP, QUEST_GREETING und QUEST_DETAIL stehen im Tracking-Log.")
end

Grail:RegisterSlashOption("test", "|cFF00FF00test|r => in-game queries for database contributors: test flags | q <questIds or lists> | info <questId> | offers [mapId] | target", function(msg)
	local command, rest = strmatch(msg or "", "^test%s*(%S*)%s*(.-)$")
	local handler = commands[strlower(command or "")]
	if handler then
		safe(handler, rest)
	else
		out("Befehle: /grail test flags | q <QuestIDs oder " .. tconcat(listOrder, "|") .. "> | info <QuestID> | offers [KartenID] | target")
	end
end)
