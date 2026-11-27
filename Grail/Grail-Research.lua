--
--	Grail Research
--
--	Optional data collection for people who help to complete the Grail database.
--	Nothing in this file runs unless it has been switched on with
--		/grail research
--	which stores the choice in the saved variables.  When it is off, the only code
--	that executes is the tiny event handler at the bottom of the file.
--
--	What is collected (everything goes into the normal tracking data):
--		LIGHT_QUEST_COMPLETE	a quest Blizzard reports as completed that Grail did not see being turned in
--		WARBAND_QUEST_COMPLETE	quests that became completed while this character was logged out
--		GOSSIP_QUEST_LINK		the gossip option chosen right before such a quest completed
--		BOOK_QUEST_LINK			the readable object opened right before such a quest completed
--		VIGNETTE_QUEST_LINK		a vignette that vanished right before such a quest completed (late=N: it vanished
--								N seconds after the quest was noticed)
--		CUTSCENE_START/STOP		a cutscene (it delays the events that follow an interaction)
--		ACHIEVEMENT_QUEST_LINK	an achievement, a criterion or achievement progress right before or after such a quest
--								(kind=earned, criterion, criterion-account, criteria-complete or progress; criteriaId only
--								for criteria-complete)
--		CRITERIA_EARNED			every criterion the game announces (achievement, text, already earned on the account)
--								with source= (see ACHIEVEMENT_PROGRESS)
--		CRITERIA_COMPLETE		every completed criterion the game reports by its id only, once per id and session; the
--								achievement is named when it is one of the watched achievements
--		ACHIEVEMENT_PROGRESS	a criterion of a watched achievement that became completed without an event of its own,
--								e.g. a second telescope of a peaks achievement; only completed counts, quantities are
--								ignored; watched is every achievement that CRITERIA_EARNED or CRITERIA_COMPLETE named in
--								this session; source= lists what the player just did (loot source, world object in
--								reach, cutscene, creature in the target) for telescopes, killed creatures and treasures;
--								announced=true when CRITERIA_EARNED already named the same criterion (then no second link)
--		OBJECT_QUEST_LINK		the world object the player could interact with right before such a quest (no loot window)
--		RENOWN_SIGHTING			a new best renown level (all major factions) for a stage (seen, killed, looted, done: lowest;
--								denied, absent: highest) of a vignette, source and quest on a watched map; the table is
--								GDE.renownSightings, account wide, one entry per vignette, source and quest
--		RESEARCH_ERROR			an error inside the renown code (it is caught so that the other data keeps coming)
--		VIGNETTE_NO_LINK		a quest was found but no vignette vanished within the link window (with the vignettes
--								still near the player, and how long combat delayed the comparison)
--		VIGNETTE_REP_LINK		a vignette that vanished together with a reputation change (rep=Name+amount, found by
--								comparing the standings on UPDATE_FACTION; the combat text is secret since 12.x)
--		QUESTPIN				quest offers that appear or disappear on the map after accepting or turning in a quest
--								(trigger=reset:daily/... or reset:weekly/... when a quest reset happened in between);
--								renown= is the renown level of every major faction at that moment (account wide), so that a
--								new account shows at which level an offer first appears
--		GOSSIP					what an NPC offers in its gossip: offered and active quests with level, trivial, frequency,
--								repeatable and complete, and the gossip options (once per NPC and content per session)
--		QUEST_GREETING			the same for NPCs that use the older greeting frame
--		QUEST_DETAIL			a quest shown directly (single quest NPC, item, shared quest) that no gossip listed
--
--	UTF-8 file
--

if nil == Grail then return end

local Grail = Grail
local strformat, strmatch, strsub, gmatch = string.format, string.match, string.sub, string.gmatch
local strsplit = strsplit
local tinsert, tconcat = table.insert, table.concat
local pairs, ipairs, next, select, tonumber, tostring, type = pairs, ipairs, next, select, tonumber, tostring, type
local pcall = pcall
local GetTime = GetTime
local hooksecurefunc = hooksecurefunc
local C_Timer = C_Timer

local R = {
	version = 1,
	goneWindow = 30,			-- longer link window for quests that follow a criterion or a cutscene
	cinematicWindow = 180,	  -- seconds after a cutscene started in which its start is the anchor for vignette links
	renownMaps = { [2413] = true },	-- maps (and their sub maps) whose vignettes are recorded with the renown levels
	linkWindow = 10,			-- seconds within which two observations are treated as belonging together
	pollGap = 2,				-- minimum seconds between two comparisons of the completed quests
	pollGapBusy = 10,			-- the same for triggers that fire very often
	diffDelays = { 1, 3, 7, 15 },	-- seconds after a quest action at which the map offers are compared
	maxLoginLines = 300,		-- cap for the lines written when many quests completed while logged out
	maxAtOnce = 50,				-- more newly completed quests than this in one comparison is late quest data, not gameplay
	resetWindow = 60,			-- seconds after a quest reset in which map offer changes are credited to the reset
	}
Grail.research = R

--	Chat output from an event handler taints the chat frame, so it is routed the same
--	way the main file does it and only happens when debug is on.
local function securePrint(...)
	if securecallfunction then
		securecallfunction(print, ...)
	else
		print(...)
	end
end

local function enabled()
	return nil ~= Grail.GDE and Grail.GDE.research
end

local function log(message)
	Grail:_AddTrackingMessage(message)
	if Grail.GDE.debug then
		securePrint(message)
	end
end

--	Runs new code so that an error in it is logged and does not stop the older data collection.
local function safe(func, ...)
	local ok, err = pcall(func, ...)
	if not ok then log("RESEARCH_ERROR: " .. tostring(err)) end
end

local function playerMap()
	return C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player") or nil
end

local function playerPosition()
	local mapId = playerMap()
	if mapId and C_Map and C_Map.GetPlayerMapPosition then
		local position = C_Map.GetPlayerMapPosition(mapId, "player")
		if position then return position.x, position.y end
	end
	return nil, nil
end

local function guidPart(guid, position)
	return (select(position, strsplit("-", guid)))
end

--	----------------------------------------------------------------------------------
--	Completed quests: one comparison shortly after something happened that can complete
--	a quest silently, instead of one on every quest log update.
--	----------------------------------------------------------------------------------

function R.PrimeCompleted()
	R.completed = {}
	if C_QuestLog and C_QuestLog.GetAllCompletedQuestIDs then
		local ids = C_QuestLog.GetAllCompletedQuestIDs()
		if ids then
			for _, questId in ipairs(ids) do
				R.completed[questId] = true
			end
		end
	end
	R.lastPoll = GetTime()
end

function R.RequestCheck(reason, gap)
	if not enabled() or nil == R.completed then return end
	R.pollReason = R.pollReason or reason
	if R.pollPending then return end
	R.pollPending = true
	local wait = 1
	local remaining = (gap or R.pollGap) - (GetTime() - (R.lastPoll or 0))
	if remaining > wait then wait = remaining end
	C_Timer.After(wait, R.RunCheck)
end

function R.RunCheck()
	R.pollPending = false
	if not enabled() or nil == R.completed then return end
	if InCombatLockdown() then
		R.pollAfterCombat = true
		R.deferredAt = R.deferredAt or GetTime()
		return
	end
	--  When combat delayed this comparison, vignettes are matched as of the moment it was
	--  first due, because the vignette of a looted object vanishes right then.
	local deferred = R.deferredAt
	R.deferredAt = nil
	if not (C_QuestLog and C_QuestLog.GetAllCompletedQuestIDs) then return end
	local reason = R.pollReason or "unknown"
	R.pollReason = nil
	if nil == next(R.completed) then
		--	The client had no completed quests to report when research was switched on
		--	(quest data can arrive late).  Take the baseline now instead of reporting
		--	every completed quest as new.
		R.PrimeCompleted()
		R.TryLoginDifference()
		return
	end
	R.lastPoll = GetTime()
	--  Criteria first, so that a quest found in this comparison is linked to them right away.
	safe(R.CheckCriteria)
	local ids = C_QuestLog.GetAllCompletedQuestIDs()
	if not ids then return end
	local found
	for _, questId in ipairs(ids) do
		if not R.completed[questId] then
			R.completed[questId] = true
			found = found or {}
			tinsert(found, questId)
		end
	end
	if found then
		if #found > R.maxAtOnce then
			log(strformat("LIGHT_QUEST_COMPLETE [%s]: %d quests appeared at once, treated as late quest data and not processed", reason, #found))
		else
			R.HandleNewlyCompleted(found, reason, deferred)
		end
	end
end

--	Marks a quest that Grail did not see being turned in.  Grail's _MarkQuestComplete with
--	updateDatabase would also learn the current target as the turn-in NPC, but the quests
--	found here only complete alongside something else (variants of the quest just handed in,
--	tracking and treasure quests), so that NPC is not theirs.  The other steps of
--	updateDatabase are done here: resettable record, world quest list, K codes, notification.
function R.MarkLightQuestComplete(questId)
	Grail:_MarkQuestComplete(questId, false)
	local status = Grail:StatusCode(questId)
	if not Grail:IsResettableQuestCompleted(questId) and bit.band(status, Grail.bitMaskRepeatable + Grail.bitMaskResettable) > 0 then
		local index = math.floor((questId - 1) / 32)
		local offset = questId - (index * 32) - 1
		local rdb = GrailDatabasePlayer["completedResettableQuests"]
		rdb[index] = (rdb[index] or 0) + (2 ^ offset)
	end
	Grail:_RemoveWorldQuest(questId)
	if Grail.GDE.tracking or Grail.GDE.debug then
		Grail:_LearnKCodesForQuest(questId)
	end
	Grail:_PostNotification("Complete", questId)
end

--	A quest Grail does not know as completed is reported and marked.  Unless the quest
--	was just turned in the normal way, it is also matched against what the player did
--	in the last few seconds.
function R.HandleNewlyCompleted(found, reason, deferred)
	local now = GetTime()
	local linkNow = deferred or now
	local window = R.linkWindow
	--  An interaction that starts a cutscene vanishes the vignette at once, but the quest, the
	--  criterion and the achievement only arrive when the cutscene is over.
	local cinema = R.cinematicAt
	if cinema and (now - cinema) <= R.cinematicWindow then
		if cinema < linkNow then linkNow = cinema end
		window = R.goneWindow
	elseif "criteria" == reason then
		window = R.goneWindow
	end
	local coordinates
	for _, questId in ipairs(found) do
		local title = Grail:QuestName(questId) or "UNKNOWN"
		if not Grail:IsQuestCompleted(questId) then
			coordinates = coordinates or tostring(Grail:Coordinates())
			log(strformat("LIGHT_QUEST_COMPLETE [%s]: quest=%d title=%s coords=%s", reason, questId, title, coordinates))
			R.MarkLightQuestComplete(questId)
		end
		local keptFound = {}
		for _, other in ipairs(R.recentFound or {}) do
			if (now - other.time) <= 60 then tinsert(keptFound, other) end
		end
		tinsert(keptFound, { id = questId, time = now, linked = {} })
		R.recentFound = keptFound
		local turnedInAt = R.turnedIn and R.turnedIn[questId]
		if nil == turnedInAt or (now - turnedInAt) > 3 * R.linkWindow then
			R.LinkGossip(questId, title, now)
			R.LinkBook(questId, title, now)
			R.LinkVignettes(questId, linkNow, now, window)
			R.LinkAchievements(questId, now)
			R.LinkObject(questId, linkNow, window)
			safe(R.RecordDone, questId, linkNow, window)
		end
	end
end

function R.TryLoginDifference()
	if R.wantLoginDifference and nil ~= R.completed and nil ~= next(R.completed) then
		R.wantLoginDifference = false
		R.LoginDifference()
	end
end

--	Quests that are completed now but were not at the end of the previous session of
--	this character.  previousCompleted is a copy of Grail's own record taken before
--	Grail refreshes it for the new session.
function R.LoginDifference()
	local previous = R.previousCompleted
	R.previousCompleted = nil
	if type(previous) ~= "table" or nil == next(previous) or nil == R.completed then return end
	local count, written = 0, 0
	for questId in pairs(R.completed) do
		local index = math.floor((questId - 1) / 32)
		local offset = questId - (index * 32) - 1
		local bits = previous[index]
		if nil == bits or bit.band(bits, 2 ^ offset) == 0 then
			count = count + 1
			if written < R.maxLoginLines then
				written = written + 1
				log(strformat("WARBAND_QUEST_COMPLETE [login]: quest=%d title=%s", questId, Grail:QuestName(questId) or "UNKNOWN"))
			end
		end
	end
	if count > written then
		log(strformat("WARBAND_QUEST_COMPLETE [login]: %d more quests not listed", count - written))
	end
end

--	----------------------------------------------------------------------------------
--	Gossip.  Blizzard's gossip window calls C_GossipInfo.SelectOptionByIndex with the
--	orderIndex of the option, both for a click and when it picks the only option by
--	itself.  Other addons may call C_GossipInfo.SelectOption with the option id.
--	----------------------------------------------------------------------------------

function R.OnGossipShow()
	local targetName, npcId, coordinates = Grail:TargetInformation()
	local options = C_GossipInfo and C_GossipInfo.GetOptions and C_GossipInfo.GetOptions() or {}
	R.gossip = { npcName = targetName, npcId = npcId, coords = coordinates, options = options }
	safe(R.LogGossip, targetName, npcId, coordinates, options)
end

--	----------------------------------------------------------------------------------
--	What an NPC offers.  Grail records accepted and turned in quests itself; these lines
--	add the quests that were offered but not taken, their level (trivial quests have no
--	map pin, so the map scan misses them) and the gossip options.  The same content of
--	the same NPC is written once per session.
--	----------------------------------------------------------------------------------

local function questText(quest)
	local flags = {}
	if quest.level and quest.level > 0 then tinsert(flags, tostring(quest.level)) end
	if quest.trivial then tinsert(flags, "trivial") end
	if quest.frequency and quest.frequency > 0 then tinsert(flags, "frequency=" .. tostring(quest.frequency)) end
	if quest.repeatable then tinsert(flags, "repeatable") end
	if quest.complete then tinsert(flags, "complete") end
	local text = strformat("%s %s", tostring(quest.id), tostring(quest.title))
	if #flags > 0 then text = text .. "[" .. tconcat(flags, " ") .. "]" end
	return text
end

--	kind is GOSSIP, QUEST_GREETING or QUEST_DETAIL; offered and active are lists of
--	{ id, title, level, trivial, frequency, repeatable, complete }.
function R.LogOffers(kind, npcName, npcId, coordinates, offered, active, options)
	local offeredParts, activeParts, optionParts, keyParts = {}, {}, {}, {}
	local offeredIds = {}
	for _, quest in ipairs(offered) do
		tinsert(offeredParts, questText(quest))
		tinsert(keyParts, "o" .. tostring(quest.id))
		if quest.id then offeredIds[quest.id] = true end
	end
	for _, quest in ipairs(active) do
		tinsert(activeParts, questText(quest))
		tinsert(keyParts, "a" .. tostring(quest.id) .. (quest.complete and "c" or ""))
	end
	for _, option in ipairs(options or {}) do
		tinsert(optionParts, strformat("%s %s", tostring(option.gossipOptionID), tostring(option.name)))
		tinsert(keyParts, "g" .. tostring(option.gossipOptionID))
	end
	if "QUEST_DETAIL" ~= kind then
		R.lastOffered = { npcId = npcId, ids = offeredIds, time = GetTime() }
	end
	if #keyParts == 0 then return end
	local key = strformat("%s|%s|%s", kind, tostring(npcId), tconcat(keyParts, ","))
	R.offersLogged = R.offersLogged or {}
	if R.offersLogged[key] then return end
	R.offersLogged[key] = true
	local line = strformat("%s: npc=%s(%s) coords=%s level=%s", kind, tostring(npcName), tostring(npcId), tostring(coordinates), tostring(UnitLevel("player")))
	if #offeredParts > 0 then line = line .. " | offered=" .. tconcat(offeredParts, ", ") end
	if #activeParts > 0 then line = line .. " | active=" .. tconcat(activeParts, ", ") end
	if #optionParts > 0 then line = line .. " | options=" .. tconcat(optionParts, ", ") end
	log(line)
end

local function gossipQuests(list, withComplete)
	local quests = {}
	for _, info in ipairs(list or {}) do
		tinsert(quests, { id = info.questID, title = info.title, level = info.questLevel, trivial = info.isTrivial,
			frequency = info.frequency, repeatable = info.repeatable, complete = withComplete and info.isComplete })
	end
	return quests
end

function R.LogGossip(npcName, npcId, coordinates, options)
	if nil == C_GossipInfo then return end
	local offered = gossipQuests(C_GossipInfo.GetAvailableQuests and C_GossipInfo.GetAvailableQuests(), false)
	local active = gossipQuests(C_GossipInfo.GetActiveQuests and C_GossipInfo.GetActiveQuests(), true)
	R.LogOffers("GOSSIP", npcName, npcId, coordinates, offered, active, options)
end

--	NPCs without gossip show their quests in the older greeting frame.
function R.OnQuestGreeting()
	local npcName, npcId, coordinates = Grail:TargetInformation()
	local offered, active = {}, {}
	for index = 1, (GetNumAvailableQuests and GetNumAvailableQuests() or 0) do
		local trivial, frequency, repeatable, _, questId
		if GetAvailableQuestInfo then trivial, frequency, repeatable, _, questId = GetAvailableQuestInfo(index) end
		tinsert(offered, { id = questId, title = GetAvailableTitle and GetAvailableTitle(index), level = GetAvailableLevel and GetAvailableLevel(index),
			trivial = trivial, frequency = frequency, repeatable = repeatable })
	end
	for index = 1, (GetNumActiveQuests and GetNumActiveQuests() or 0) do
		local title, complete
		if GetActiveTitle then title, complete = GetActiveTitle(index) end
		tinsert(active, { id = GetActiveQuestID and GetActiveQuestID(index), title = title, complete = complete })
	end
	R.LogOffers("QUEST_GREETING", npcName, npcId, coordinates, offered, active, nil)
end

--	A quest shown directly (an NPC with a single quest, an item, a shared quest).  It is not
--	written when the gossip or greeting of the same NPC listed it within the last minute.
function R.OnQuestDetail()
	local questId = GetQuestID and GetQuestID()
	if nil == questId or 0 == questId then return end
	local npcName, npcId, coordinates = Grail:TargetInformation()
	local last = R.lastOffered
	if last and last.npcId == npcId and last.ids[questId] and (GetTime() - last.time) <= 60 then return end
	R.LogOffers("QUEST_DETAIL", npcName, npcId, coordinates, { { id = questId, title = GetTitleText and GetTitleText() } }, {}, nil)
end

function R.OnGossipSelected(byIndex, value)
	if not enabled() then return end
	local gossip = R.gossip
	if nil == gossip then return end
	local chosen
	for _, option in ipairs(gossip.options) do
		if (byIndex and option.orderIndex == value) or (not byIndex and option.gossipOptionID == value) then
			chosen = option
			break
		end
	end
	R.lastGossip = {
		npcName = gossip.npcName, npcId = gossip.npcId, coords = gossip.coords,
		optionId = chosen and chosen.gossipOptionID or (not byIndex and value or nil),
		optionName = chosen and chosen.name or nil,
		time = GetTime(),
		}
	R.RequestCheck("gossip option")
end

function R.LinkGossip(questId, title, now)
	local gossip = R.lastGossip
	if nil == gossip or (now - gossip.time) > R.linkWindow or nil == gossip.optionId then return end
	local key = strformat("%d|%s|%s", questId, tostring(gossip.npcId), tostring(gossip.optionId))
	if GrailDatabase.gossipQuestLinks[key] then return end
	GrailDatabase.gossipQuestLinks[key] = true
	log(strformat("GOSSIP_QUEST_LINK: quest=%d title=%s npc=%s(%s) option=%s(id=%s) coords=%s",
		questId, title, tostring(gossip.npcName), tostring(gossip.npcId),
		tostring(gossip.optionName), tostring(gossip.optionId), tostring(gossip.coords)))
end

--	----------------------------------------------------------------------------------
--	Readable objects
--	----------------------------------------------------------------------------------

function R.OnItemTextReady()
	local targetName, npcId, coordinates = Grail:TargetInformation()
	R.lastBook = { name = targetName, npcId = npcId, coords = coordinates, time = GetTime() }
	R.RequestCheck("book")
end

function R.LinkBook(questId, title, now)
	local book = R.lastBook
	if nil == book or (now - book.time) > R.linkWindow then return end
	log(strformat("BOOK_QUEST_LINK: quest=%d title=%s | book=%s(%s) | coords=%s",
		questId, title, tostring(book.name), tostring(book.npcId), tostring(book.coords)))
end

--	----------------------------------------------------------------------------------
--	Vignettes.  Links are stored per vignette id (the sixth part of the GUID), not per
--	spawn, so killing the same rare again adds to a counter instead of a new entry.
--	----------------------------------------------------------------------------------

function R.VignetteSnapshot()
	local snapshot = {}
	if not (C_VignetteInfo and C_VignetteInfo.GetVignettes and C_VignetteInfo.GetVignetteInfo) then return snapshot end
	local mapId = playerMap()
	local guids = C_VignetteInfo.GetVignettes()
	if guids then
		for _, guid in ipairs(guids) do
			local info = C_VignetteInfo.GetVignetteInfo(guid)
			if info then
				local coordinates, px, py
				if mapId and C_VignetteInfo.GetVignettePosition then
					local position = C_VignetteInfo.GetVignettePosition(guid, mapId)
					if position then
						px, py = position.x, position.y
						coordinates = strformat("%d:%.2f,%.2f", mapId, px * 100, py * 100)
					end
				end
				local objectGuid
				if info.objectGUID then
					local ok, text = pcall(tostring, info.objectGUID)
					if ok then objectGuid = text end
				end
				snapshot[guid] = {
					id = info.vignetteID or tonumber(guidPart(guid, 6)),
					spawn = guidPart(guid, 7),
					name = info.name,
					coords = coordinates,
					x = px, y = py, map = mapId,
					object = objectGuid,
					dead = info.isDead and true or nil,
					}
			end
		end
	end
	return snapshot
end

function R.OnVignettesUpdated()
	local current = R.VignetteSnapshot()
	local previous = R.vignettes
	R.vignettes = current
	safe(R.RecordVisible, current)
	if nil == previous then return end		-- the first snapshot only sets the baseline
	local now = GetTime()
	R.goneVignettes = R.goneVignettes or {}
	for guid, entry in pairs(R.goneVignettes) do
		local keep = 3 * R.linkWindow
		if R.cinematicAt and (now - R.cinematicAt) <= R.cinematicWindow then keep = R.cinematicWindow end
		if (now - entry.time) > keep and not R.deferredAt then
			R.goneVignettes[guid] = nil
		end
	end
	local fresh = {}
	for guid, entry in pairs(previous) do
		if nil == current[guid] and nil ~= entry.id then
			entry.time = now
			entry.linked = {}
			R.goneVignettes[guid] = entry
			tinsert(fresh, entry)
		end
	end
	if #fresh > 0 then
		R.LinkReputation(now)
		R.LinkWaiting(now, fresh)
		R.RequestCheck("vignette")
	end
end

function R.VignetteEntry(vignette)
	local db = GrailDatabase.vignetteQuestLinks
	local entry = db[vignette.id]
	if nil == entry then
		entry = { quests = {}, npcs = {}, reps = {} }
		db[vignette.id] = entry
	end
	entry.name = vignette.name or entry.name
	entry.coords = vignette.coords or entry.coords
	return entry
end

local function recentlyGone(now, window)
	local list = {}
	window = window or R.linkWindow
	if R.goneVignettes then
		for _, entry in pairs(R.goneVignettes) do
			if math.abs(now - entry.time) <= window then
				tinsert(list, entry)
			end
		end
	end
	return list
end

--  Vignettes found with the long window (a criterion or a cutscene delays the quest) are
--  only used when they vanished within the normal window or lie close to the player;
--  otherwise a vendor that left the view would be linked to a kill quest.
local function plausible(list, linkNow)
	local kept = {}
	local mapId = playerMap()
	local px, py = playerPosition()
	for _, vignette in ipairs(list) do
		local near = vignette.x and px and mapId == vignette.map
			and math.abs(vignette.x - px) <= 0.03 and math.abs(vignette.y - py) <= 0.03
		if math.abs(linkNow - vignette.time) <= R.linkWindow or near then tinsert(kept, vignette) end
	end
	return kept
end

--	One vanished vignette linked to one quest.  late is how many seconds the vignette
--	vanished after the quest had been noticed (nil when it vanished first).
local function linkVignette(vignette, questId, candidates, now, late)
	local loot = R.lastLoot
	if nil ~= loot and (now - loot.time) > R.linkWindow then loot = nil end
	local entry = R.VignetteEntry(vignette)
	entry.quests[questId] = (entry.quests[questId] or 0) + 1
	local npcId = nil
	if nil ~= loot and nil ~= loot.spawn and loot.spawn == vignette.spawn then
		npcId = loot.npcId
		entry.npcs[npcId] = (entry.npcs[npcId] or 0) + 1
	end
	--	candidates tells how many vignettes vanished at the same time; 1 is an unambiguous link
	local extra = ""
	if late then
		extra = strformat(" | late=%.1f", late)
	elseif vignette.time and (now - vignette.time) > R.linkWindow then
		extra = strformat(" | early=%.1f", now - vignette.time)
	end
	log(strformat("VIGNETTE_QUEST_LINK: vignetteId=%s name=%s | quest=%d | npcId=%s | coords=%s | candidates=%d%s",
		tostring(vignette.id), tostring(vignette.name), questId, tostring(npcId), tostring(vignette.coords), candidates, extra))
end

--  The quest comparison can run before the client removes the vignette of a looted
--  object.  A quest found without a vanished vignette therefore waits for one for a
--  short time (see LinkWaiting).  linkNow is the moment the vignettes are matched to,
--  now the moment of the comparison (they differ when combat delayed it).
function R.LinkVignettes(questId, linkNow, now, window)
	local gone = plausible(recentlyGone(linkNow, window), linkNow)
	if 0 == #gone then
		R.waitingQuests = R.waitingQuests or {}
		local px, py = playerPosition()
		R.waitingQuests[questId] = { time = now, delayed = now - linkNow, x = px, y = py,
			cutscene = R.cinematicAt and (now - R.cinematicAt) or nil }
		C_Timer.After(R.linkWindow + 1, function() R.ReportUnlinked(questId) end)
		return
	end
	for _, vignette in ipairs(gone) do
		linkVignette(vignette, questId, #gone, linkNow)
	end
end

--  fresh are the vignettes that vanished with the update that is being handled.
function R.LinkWaiting(now, fresh)
	local waiting = R.waitingQuests
	if nil == waiting then return end
	local quests = {}
	for questId, entry in pairs(waiting) do
		if (now - entry.time) <= R.linkWindow then
			tinsert(quests, questId)
		end
	end
	table.sort(quests)
	for _, questId in ipairs(quests) do
		local late = now - waiting[questId].time
		waiting[questId] = nil
		for _, vignette in ipairs(fresh) do
			linkVignette(vignette, questId, #fresh, now, late)
		end
	end
end

--  A quest that stayed without a vignette: log what was near the player, so that a
--  vignette that does not vanish can be told from one that vanished too early or late.
function R.ReportUnlinked(questId)
	local waiting = R.waitingQuests
	local entry = waiting and waiting[questId]
	if nil == entry then return end
	waiting[questId] = nil
	if not enabled() then return end
	local near = {}
	if entry.x and entry.y and R.vignettes then
		for _, vignette in pairs(R.vignettes) do
			if vignette.x and vignette.y and math.abs(vignette.x - entry.x) <= 0.015 and math.abs(vignette.y - entry.y) <= 0.015 then
				tinsert(near, strformat("%s %s", tostring(vignette.id), tostring(vignette.name)))
			end
		end
	end
	table.sort(near)
	local now = GetTime()
	local gone = {}
	if R.goneVignettes then
		for _, vignette in pairs(R.goneVignettes) do
			tinsert(gone, strformat("%s@-%.1fs", tostring(vignette.id), now - vignette.time))
		end
	end
	table.sort(gone)
	log(strformat("VIGNETTE_NO_LINK: quest=%d | waited=%d | delayed=%.1f | cutscene=%s | near=%s | gone=%s",
		questId, R.linkWindow, entry.delayed or 0, entry.cutscene and strformat("%.1f", entry.cutscene) or "-",
		(#near > 0) and tconcat(near, "; ") or "-", (#gone > 0) and tconcat(gone, ", ") or "-"))
end

--  ----------------------------------------------------------------------------------
--  Renown levels at which a vignette, its source and its quest were observed.  The data
--  is account wide (GDE), keeps no character or realm name, and does not depend on
--  quest titles or vignette names, so that wrong assumptions can be found out.
--
--  One entry per combination of vignette, source (npc or object id) and quest.  Each
--  stage keeps the best level per major faction:
--	  seen, killed, looted, done   lowest level at which it happened (the loot can
--								   happen at another level than the vignette is seen)
--	  denied, absent			   highest level at which an interaction was refused
--								   or a known vignette was missing close by
--  ----------------------------------------------------------------------------------

--  Renown level of every major faction we can find; unknown or locked counts as 0.
function R.ReadRenown(force)
	local now = GetTime()
	if not force and R.renown and R.renownAt and (now - R.renownAt) < 5 then return R.renown end
	local levels = {}
	if C_MajorFactions then
		local ids = { [2704] = true }	   -- Hara'ti, always included
		local function add(list)
			if type(list) == "table" then
				for _, id in ipairs(list) do ids[id] = true end
			end
		end
		if C_MajorFactions.GetMajorFactionIDs then
			local ok, list = pcall(C_MajorFactions.GetMajorFactionIDs)
			if ok then add(list) end
			for expansion = 9, 12 do
				local ok2, list2 = pcall(C_MajorFactions.GetMajorFactionIDs, expansion)
				if ok2 then add(list2) end
			end
		end
		for id in pairs(ids) do
			local level
			if C_MajorFactions.GetCurrentRenownLevel then
				local ok, value = pcall(C_MajorFactions.GetCurrentRenownLevel, id)
				if ok then level = value end
			end
			if nil == level and C_MajorFactions.GetMajorFactionData then
				local ok, data = pcall(C_MajorFactions.GetMajorFactionData, id)
				if ok and type(data) == "table" then level = data.renownLevel end
			end
			levels[id] = tonumber(level) or 0
		end
	end
	R.renown, R.renownAt = levels, now
	return levels
end

local function renownText(levels)
	local ids = {}
	for id in pairs(levels) do tinsert(ids, id) end
	table.sort(ids)
	local parts = {}
	for _, id in ipairs(ids) do tinsert(parts, strformat("%d:%d", id, levels[id])) end
	return tconcat(parts, ",")
end

--  The watched map (see R.renownMaps) that mapId is or belongs to, nil otherwise.  A cave
--  or a sub zone has its own map id; its parents are followed up to the watched map.
local function onWatchedMap(mapId)
	for _ = 1, 6 do
		if nil == mapId or 0 == mapId then return nil end
		if R.renownMaps[mapId] then return mapId end
		local info = C_Map and C_Map.GetMapInfo and C_Map.GetMapInfo(mapId)
		mapId = info and info.parentMapID
	end
	return nil
end

local minStages = { seen = true, killed = true, looted = true, done = true }
local maxStages = { denied = true, absent = true }
local stageNames = { "seen", "killed", "looted", "done", "denied", "absent" }

local function sightings()
	local gde = Grail.GDE
	if nil == gde then return nil end
	gde.renownSightings = gde.renownSightings or {}
	return gde.renownSightings
end

local function parseGuid(guid)
	if type(guid) ~= "string" then return nil, nil, nil end
	local prefix = strmatch(guid, "^(%a+)-")
	local kind
	if "Creature" == prefix then kind = "npc"
	elseif "GameObject" == prefix then kind = "object" end
	return kind, tonumber(guidPart(guid, 6)), guidPart(guid, 7)
end

--  The client build is part of the key: this client can report a public test realm as
--  "_retail_" (IsTestBuild() is false there), so the build is what keeps the data of a test
--  realm and of the live realm apart.
local function currentBuild()
	return tostring((select(2, GetBuildInfo())))
end

local function keyOf(vignetteId, sourceId, questId, build)
	return strformat("%s|%s|%s|%s", tostring(build or currentBuild()), tostring(vignetteId or "?"),
		tostring(sourceId or "?"), tostring(questId or "?"))
end

local function newEntry(vignetteId, kind, sourceId, questId)
	local entry = { vignette = vignetteId, kind = kind, sourceId = sourceId, quest = questId,
		n = {}, build = currentBuild() }
	for _, stage in ipairs(stageNames) do
		entry[stage] = {}
		entry.n[stage] = 0
	end
	return entry
end

--  Runtime indexes: spawn id (part 7 of the object GUID) and source id to the entries.
local function indexEntry(entry, spawn)
	R.spawnIndex = R.spawnIndex or {}
	R.sourceIndex = R.sourceIndex or {}
	if spawn then R.spawnIndex[spawn] = entry end
	if entry.sourceId then
		local set = R.sourceIndex[entry.sourceId]
		if nil == set then
			set = {}
			R.sourceIndex[entry.sourceId] = set
		end
		set[entry] = true
	end
end

--  entry is absorbed by target: best level per faction and stage, counters added.
local function mergeEntries(target, entry)
	target.n = target.n or {}
	for _, stage in ipairs(stageNames) do
		target[stage] = target[stage] or {}
		for factionId, level in pairs(entry[stage] or {}) do
			local old = target[stage][factionId]
			if nil == old or (maxStages[stage] and level > old) or (minStages[stage] and level < old) then
				target[stage][factionId] = level
			end
		end
		target.n[stage] = (target.n[stage] or 0) + ((entry.n and entry.n[stage]) or 0)
	end
	target.coords = target.coords or entry.coords
	target.name = target.name or entry.name
	target.kind = target.kind or entry.kind
	target.doneByAccount = target.doneByAccount or entry.doneByAccount
	if R.spawnIndex then
		for spawn, other in pairs(R.spawnIndex) do
			if other == entry then R.spawnIndex[spawn] = target end
		end
	end
	local set = entry.sourceId and R.sourceIndex and R.sourceIndex[entry.sourceId]
	if set then
		set[entry] = nil
		set[target] = true
	end
end

--  Fills in a vignette id or a quest that was not known when the entry was made.  A
--  known value is never replaced.  The entry may be merged into an existing one.
local function retarget(entry, vignetteId, questId)
	local all = sightings()
	local oldKey = keyOf(entry.vignette, entry.sourceId, entry.quest, entry.build)
	local newVignette = entry.vignette or vignetteId
	local newQuest = entry.quest or questId
	local newKey = keyOf(newVignette, entry.sourceId, newQuest, entry.build)
	if newKey == oldKey then return entry end
	entry.vignette, entry.quest = newVignette, newQuest
	all[oldKey] = nil
	local target = all[newKey]
	if target and target ~= entry then
		mergeEntries(target, entry)
		return target
	end
	all[newKey] = entry
	return entry
end

function R.BuildSightingIndex()
	R.spawnIndex, R.sourceIndex = {}, {}
	local all = sightings()
	if nil == all then return end
	local old = {}
	for key, entry in pairs(all) do
		if type(entry) == "table" and entry.build and nil == strmatch(key, "^" .. tostring(entry.build) .. "|.+|.+|") then
			tinsert(old, key)
		end
	end
	for _, key in ipairs(old) do
		local entry = all[key]
		all[key] = nil
		local newKey = keyOf(entry.vignette, entry.sourceId, entry.quest, entry.build)
		if all[newKey] then
			mergeEntries(all[newKey], entry)
		else
			all[newKey] = entry
		end
	end
	for _, entry in pairs(all) do indexEntry(entry, nil) end
end

--  The entry for a vignette and the GUID of its object (or of a loot source).  The spawn
--  id of the GUID ties a vignette seen earlier to the loot and to the quest.
local function getEntry(vignetteId, guid, questId)
	local all = sightings()
	if nil == all then return nil end
	local kind, sourceId, spawn = parseGuid(guid)
	local known = spawn and R.spawnIndex and R.spawnIndex[spawn]
	if known then return retarget(known, vignetteId, questId) end
	local key = keyOf(vignetteId, sourceId, questId)
	local entry = all[key]
	if nil == entry then
		entry = newEntry(vignetteId, kind, sourceId, questId)
		all[key] = entry
	end
	entry.kind = entry.kind or kind
	indexEntry(entry, spawn)
	return entry
end

--  One observation of a stage at the current renown levels.
local function note(entry, stage, extra)
	local levels = R.ReadRenown()
	entry[stage] = entry[stage] or {}
	entry.n = entry.n or {}
	entry.n[stage] = (entry.n[stage] or 0) + 1
	local known = entry[stage]
	local improved = false
	for factionId, level in pairs(levels) do
		local old = known[factionId]
		if nil == old or (maxStages[stage] and level > old) or (minStages[stage] and level < old) then
			known[factionId] = level
			improved = true
		end
	end
	if improved then
		log(strformat("RENOWN_SIGHTING: vignette=%s source=%s:%s quest=%s | stage=%s | renown=%s | coords=%s | n=%d%s",
			tostring(entry.vignette or "?"), tostring(entry.kind or "?"), tostring(entry.sourceId or "?"),
			tostring(entry.quest or "?"), stage, renownText(levels), tostring(entry.coords), entry.n[stage], extra or ""))
	end
end

local function rootPosition(root)
	if C_Map and C_Map.GetPlayerMapPosition then
		local position = C_Map.GetPlayerMapPosition(root, "player")
		if position then return position.x, position.y end
	end
	return nil, nil
end

--  Called with every vignette snapshot: vignettes of a watched map that appear are
--  recorded once per GUID and session as "seen" ("killed" as well when the vignette
--  shows a dead creature).
function R.RecordVisible(current)
	local root = onWatchedMap(playerMap())
	if not root then return end
	R.sightingSeen = R.sightingSeen or {}
	local count = 0
	for _ in pairs(R.sightingSeen) do count = count + 1 end
	if count > 2000 then R.sightingSeen = {} end
	for guid, vignette in pairs(current) do
		if nil ~= vignette.id and not R.sightingSeen[guid] then
			R.sightingSeen[guid] = true
			--  Coordinates on the watched map itself, not on the sub map the player stands in.
			local coords = vignette.coords
			if C_VignetteInfo and C_VignetteInfo.GetVignettePosition then
				local position = C_VignetteInfo.GetVignettePosition(guid, root)
				if position then
					coords = strformat("%d:%.2f,%.2f", root, position.x * 100, position.y * 100)
				end
			end
			local entry = getEntry(vignette.id, vignette.object, nil)
			if entry then
				entry.name = vignette.name or entry.name
				entry.coords = coords or entry.coords
				if vignette.dead then note(entry, "killed") end
				note(entry, "seen")
			end
		end
	end
end

--  Marks the quest of an entry as done at the current levels.
local function finishDone(entry, questId, root)
	if nil == entry.coords then
		local px, py = rootPosition(root)
		if px then entry.coords = strformat("%d:%.2f,%.2f", root, px * 100, py * 100) end
	end
	entry.charDone = C_QuestLog.IsQuestFlaggedCompleted(questId) and true or false
	if C_QuestLog.IsQuestFlaggedCompletedOnAccount then
		entry.accountDone = C_QuestLog.IsQuestFlaggedCompletedOnAccount(questId) and true or false
	end
	note(entry, "done")
end

--  A loot window.  A source that is already known from a vignette gets "looted" (and
--  "killed" for a creature).  A kill quest is flagged when the creature dies, before the
--  loot window opens: a quest that found no source waits 30 s for the loot (pendingDone).
--  Other sources are not recorded, so that ordinary monsters do not fill the table.
function R.RecordLoot()
	local loot = R.lastLoot
	if nil == loot or nil == loot.guid then return end
	local root = onWatchedMap(playerMap())
	if not root then return end
	local kind, sourceId, spawn = parseGuid(loot.guid)
	local pending = R.pendingDone
	if pending and (GetTime() - pending.time) > 30 then
		R.pendingDone = nil
		pending = nil
	end
	local entry = spawn and R.spawnIndex and R.spawnIndex[spawn]
	if nil == entry and sourceId and R.sourceIndex and R.sourceIndex[sourceId] then
		entry = next(R.sourceIndex[sourceId])
	end
	if nil == entry and pending then
		entry = getEntry(nil, loot.guid, nil)
	end
	if nil == entry then return end
	if nil == entry.coords then
		local px, py = rootPosition(root)
		if px then entry.coords = strformat("%d:%.2f,%.2f", root, px * 100, py * 100) end
	end
	if "npc" == entry.kind or "npc" == kind then note(entry, "killed") end
	note(entry, "looted")
	if pending and nil == entry.quest then
		R.pendingDone = nil
		entry = retarget(entry, nil, pending.questId)
		finishDone(entry, pending.questId, root)
	end
end

--  A quest found on a watched map: tied to the loot source of the last seconds (the
--  source is created here if no vignette was seen, which is the case when the loot is
--  possible at a lower level than the vignette) or to the one vignette that vanished.
function R.RecordDone(questId, linkNow, window)
	local root = onWatchedMap(playerMap())
	if not root then return end
	local gone = plausible(recentlyGone(linkNow, window), linkNow)
	local entry
	local loot = R.lastLoot
	if loot and loot.guid and math.abs(linkNow - loot.time) <= window then
		entry = getEntry(nil, loot.guid, questId)
		if entry and nil == entry.vignette and 1 == #gone then
			entry = retarget(entry, gone[1].id, questId)
		end
		if entry and 0 == ((entry.n and entry.n.looted) or 0) then
			if "npc" == entry.kind then note(entry, "killed") end
			note(entry, "looted")
		end
	elseif 1 == #gone then
		entry = getEntry(gone[1].id, gone[1].object, questId)
	end
	if nil == entry then
		R.pendingDone = { questId = questId, time = GetTime() }
		return
	end
	finishDone(entry, questId, root)
end

--  Quests that are completed on the account but not for this character: no level is
--  known for them, they only get the marker.
function R.MarkAccountDone()
	local all = sightings()
	if nil == all or nil == C_QuestLog.IsQuestFlaggedCompletedOnAccount then return end
	for _, entry in pairs(all) do
		if entry.quest and C_QuestLog.IsQuestFlaggedCompletedOnAccount(entry.quest) then
			entry.doneByAccount = true
		end
	end
end

--  An interaction that was refused shortly after the player could interact with a
--  known source: the level is below the one that is needed ("denied" keeps the highest).
function R.OnError(message)
	local target = R.softTarget
	if nil == target or (GetTime() - target.time) > 5 then return end
	if not onWatchedMap(playerMap()) then return end
	local set = R.sourceIndex and R.sourceIndex[target.id]
	if nil == set then return end
	for entry in pairs(set) do
		entry.deniedText = entry.deniedText or {}
		local texts = 0
		for _ in pairs(entry.deniedText) do texts = texts + 1 end
		if entry.deniedText[message] or texts < 5 then
			entry.deniedText[message] = (entry.deniedText[message] or 0) + 1
		end
		note(entry, "denied", " | text=" .. tostring(message))
	end
end

--  Every few seconds on a watched map: close to a known vignette whose quest nobody has
--  done, but the vignette is not there: "absent" keeps the highest level at which that
--  happened.  Together with "seen" this brackets the level at which it appears.
function R.CheckAbsent()
	if not enabled() then return end
	local root = onWatchedMap(playerMap())
	if not root or nil == R.vignettes then return end
	local all = sightings()
	if nil == all then return end
	local px, py = rootPosition(root)
	if nil == px then return end
	R.absentAt = R.absentAt or {}
	local now = GetTime()
	for key, entry in pairs(all) do
		if entry.quest and entry.vignette and entry.coords and (now - (R.absentAt[key] or -999)) > 60 then
			local map, x, y = strmatch(entry.coords, "^(%d+):([%d%.]+),([%d%.]+)")
			if tonumber(map) == root and math.abs(tonumber(x) / 100 - px) <= 0.012 and math.abs(tonumber(y) / 100 - py) <= 0.012 then
				local charDone = C_QuestLog.IsQuestFlaggedCompleted(entry.quest)
				local accountDone = C_QuestLog.IsQuestFlaggedCompletedOnAccount and C_QuestLog.IsQuestFlaggedCompletedOnAccount(entry.quest)
				if not charDone and not accountDone then
					local present = false
					for _, vignette in pairs(R.vignettes) do
						if vignette.id == entry.vignette then
							present = true
							break
						end
					end
					if not present then
						R.absentAt[key] = now
						note(entry, "absent")
					end
				end
			end
		end
	end
end

--  ----------------------------------------------------------------------------------
--  Cutscenes, achievements and world objects without a loot window
--  ----------------------------------------------------------------------------------

function R.OnCutscene(kind, id)
	R.cinematicAt = GetTime()
	R.cinematicStopped = nil
	log(strformat("CUTSCENE_START: %s | id=%s | coords=%s", kind, tostring(id), tostring(Grail:Coordinates())))
end

function R.OnCutsceneStop(kind)
	local started = R.cinematicAt
	if nil == started or R.cinematicStopped then return end
	R.cinematicStopped = GetTime()
	log(strformat("CUTSCENE_STOP: %s | seconds=%.1f", kind, R.cinematicStopped - started))
	R.RequestCheck("cutscene ended")
end

local function achievementName(achievementId)
	local ok, name = pcall(function() return (Grail:GetBasicAchievementInfo(achievementId)) end)
	return ok and name or nil
end

local function logAchievementLink(questId, entry, quest, late)
	entry.linked[questId] = true
	quest.linked[entry] = true
	log(strformat("ACHIEVEMENT_QUEST_LINK: quest=%d | achievement=%s (%s) | criterion=%s criteriaId=%s | kind=%s | %s=%.1f",
		questId, tostring(entry.id), tostring(entry.name), tostring(entry.text), tostring(entry.criteriaId), tostring(entry.kind),
		late and "late" or "age", math.abs(late or (quest.time - entry.time))))
end

--  Achievement progress without a hard coded list.  ACHIEVEMENT_EARNED and CRITERIA_EARNED name
--  the achievement, CRITERIA_COMPLETE only the criterion, and CRITERIA_UPDATE nothing at all;
--  a criterion can also change without any of the first three.  So every achievement that a
--  criterion event named in this session is watched: its criteria are compared on every check of
--  the completed quests, which catches e.g. a second telescope of the same peaks achievement.
local function criteriaSnapshot(achievementId)
	local state = {}
	if not (GetAchievementNumCriteria and GetAchievementCriteriaInfo) then return state end
	for index = 1, GetAchievementNumCriteria(achievementId) or 0 do
		local text, criteriaType, completed, _, _, _, _, assetId, _, criteriaId = GetAchievementCriteriaInfo(achievementId, index)
		state[index] = { text = text, type = criteriaType, completed = completed and true or false, asset = assetId, id = criteriaId }
	end
	return state
end

function R.WatchAchievement(achievementId)
	if nil == achievementId or nil == R.watchedAchievements or R.watchedAchievements[achievementId] then return end
	R.watchedAchievements[achievementId] = true
	R.criteriaState[achievementId] = criteriaSnapshot(achievementId)
end

--  An achievement or criterion earned, or achievement progress: linked to quests that were
--  found shortly before.  Progress is only seen at the next comparison, hence its longer window.
function R.OnAchievement(achievementId, text, kind, window, criteriaId)
	local now = GetTime()
	R.recentAchievements = R.recentAchievements or {}
	local kept = {}
	for _, other in ipairs(R.recentAchievements) do
		if (now - other.time) <= R.goneWindow * 4 then tinsert(kept, other) end
	end
	kind = kind or (nil ~= text and "criterion" or "earned")
	local entry = { id = achievementId, text = text, criteriaId = criteriaId, time = now, linked = {}, kind = kind,
		name = nil ~= achievementId and achievementName(achievementId) or nil }
	tinsert(kept, entry)
	R.recentAchievements = kept
	for _, quest in ipairs(R.recentFound or {}) do
		if (now - quest.time) <= (window or R.linkWindow) and not quest.linked[entry] then
			logAchievementLink(quest.id, entry, quest, now - quest.time)
		end
	end
	--  An earned achievement cannot progress any more.
	if "earned" ~= kind and "progress" ~= kind then safe(R.WatchAchievement, achievementId) end
end

--  What the player just did, for criteria of telescopes, killed creatures and looted treasures:
--  the loot source, the world object in reach, a cutscene and the creature in the target, each
--  with its age in seconds.
local function criteriaSource()
	local now = GetTime()
	local parts = {}
	local loot = R.lastLoot
	if loot and (now - loot.time) <= R.goneWindow then
		tinsert(parts, strformat("loot:%s:%s@%.0f", tostring((parseGuid(loot.guid))), tostring(loot.npcId), now - loot.time))
	end
	local object = R.softObject
	if object and (now - object.time) <= R.goneWindow then
		tinsert(parts, strformat("object:%s:%s@%.0f", tostring(object.id), tostring(object.name), now - object.time))
	end
	if R.cinematicAt and (now - R.cinematicAt) <= R.cinematicWindow then
		tinsert(parts, strformat("cutscene@%.0f", now - R.cinematicAt))
	end
	local kind, id = parseGuid(UnitGUID and UnitGUID("target"))
	if "npc" == kind then
		tinsert(parts, strformat("target:%s:%s%s", tostring(id), tostring(UnitName("target")),
			(UnitIsDead and UnitIsDead("target")) and ":dead" or ""))
	end
	return #parts > 0 and tconcat(parts, " / ") or "-"
end

function R.OnCriteriaEarned(achievementId, description, earnedOnAccount)
	log(strformat("CRITERIA_EARNED: achievement=%s (%s) | criterion=%s | earnedOnAccount=%s | source=%s | coords=%s",
		tostring(achievementId), tostring(achievementName(achievementId)), tostring(description),
		tostring(earnedOnAccount), criteriaSource(), tostring(Grail:Coordinates())))
	R.OnAchievement(achievementId, description, earnedOnAccount and "criterion-account" or "criterion")
end

--  Only the criterion is named; its achievement is looked for among the watched ones.
function R.OnCriteriaComplete(criteriaId)
	criteriaId = tonumber(criteriaId)
	if nil == criteriaId then return end
	local achievementId, text
	if GetAchievementCriteriaInfoByID then
		for watched in pairs(R.watchedAchievements or {}) do
			local ok, found = pcall(GetAchievementCriteriaInfoByID, watched, criteriaId)
			if ok and nil ~= found then
				achievementId, text = watched, found
				break
			end
		end
	end
	R.criteriaSeen = R.criteriaSeen or {}
	if not R.criteriaSeen[criteriaId] then
		R.criteriaSeen[criteriaId] = true
		log(strformat("CRITERIA_COMPLETE: criteriaId=%d | achievement=%s (%s) | criterion=%s | source=%s | coords=%s",
			criteriaId, tostring(achievementId), tostring(nil ~= achievementId and achievementName(achievementId) or nil),
			tostring(text), criteriaSource(), tostring(Grail:Coordinates())))
	end
	R.OnAchievement(achievementId, text, "criteria-complete", nil, criteriaId)
end

--  True when CRITERIA_EARNED already named this criterion a moment ago.
local function announced(achievementId, text)
	local now = GetTime()
	for _, entry in ipairs(R.recentAchievements or {}) do
		if entry.id == achievementId and entry.text == text and (now - entry.time) <= R.goneWindow * 4
			and ("criterion" == entry.kind or "criterion-account" == entry.kind) then
			return true
		end
	end
	return false
end

function R.CheckCriteria()
	if nil == R.watchedAchievements or nil == R.criteriaState then return end
	local coordinates, source
	for achievementId in pairs(R.watchedAchievements) do
		local before = R.criteriaState[achievementId]
		local current = criteriaSnapshot(achievementId)
		R.criteriaState[achievementId] = current
		for index, criterion in pairs(current) do
			local old = before and before[index]
			--  Only a criterion that became completed counts; without an earlier state (achievement
			--  data that arrived late) there is nothing to compare.
			if old and criterion.completed and not old.completed then
				coordinates = coordinates or tostring(Grail:Coordinates())
				source = source or criteriaSource()
				local wasAnnounced = announced(achievementId, criterion.text)
				log(strformat("ACHIEVEMENT_PROGRESS: achievement=%d (%s) | criterion=%d id=%s (%s) type=%s asset=%s | announced=%s | source=%s | coords=%s",
					achievementId, tostring(achievementName(achievementId)), index, tostring(criterion.id), tostring(criterion.text),
					tostring(criterion.type), tostring(criterion.asset), tostring(wasAnnounced), source, coordinates))
				--  The announced criterion is linked already; this line only adds its id, type and asset.
				if not wasAnnounced then
					R.OnAchievement(achievementId, criterion.text, "progress", R.goneWindow)
				end
			end
		end
	end
end

--  A quest found: linked to achievements or criteria earned in the last seconds.
function R.LinkAchievements(questId, now)
	local quest
	for _, found in ipairs(R.recentFound or {}) do
		if found.id == questId and found.time == now then quest = found end
	end
	if nil == quest or nil == R.recentAchievements then return end
	for _, entry in ipairs(R.recentAchievements) do
		if (now - entry.time) <= R.goneWindow and not quest.linked[entry] then
			logAchievementLink(questId, entry, quest)
		end
	end
end

--  The world object the player could interact with (soft target), for objects that give
--  no loot window, e.g. a telescope.  Only the last object is kept, so read the age.
function R.OnSoftInteract(guid)
	pcall(function()
		local kind, id = parseGuid(guid)
		if kind then R.softTarget = { id = id, kind = kind, time = GetTime() } end
		if type(guid) == "string" and strsub(guid, 1, 10) == "GameObject" then
			R.softObject = { id = tonumber(guidPart(guid, 6)), name = UnitName("softinteract"), time = GetTime(), coords = tostring(Grail:Coordinates()) }
		end
	end)
end

function R.LinkObject(questId, linkNow, window)
	local object = R.softObject
	if nil == object or math.abs(linkNow - object.time) > window then return end
	local loot = R.lastLoot
	if nil ~= loot and math.abs(linkNow - loot.time) <= window then return end   -- the loot window names the object
	log(strformat("OBJECT_QUEST_LINK: quest=%d | object=%s name=%s | coords=%s | age=%.1f",
		questId, tostring(object.id), tostring(object.name), tostring(object.coords), linkNow - object.time))
end

--  Reputation without the combat text, whose faction and amount are secret values since 12.x:
--  the standings are compared shortly after UPDATE_FACTION.  Major factions count with their
--  renown progress (a new renown level comes as its own event), the other factions with their
--  standing in the reputation list (factions under a collapsed header are not seen).
local function reputationSnapshot()
	local state = {}
	local function put(id, name, level, value)
		if nil == id or nil == value then return end
		if issecretvalue and (issecretvalue(name) or issecretvalue(level) or issecretvalue(value)) then return end
		state[id] = { name = name, level = level or 0, value = value }
	end
	local major = {}
	if C_MajorFactions and C_MajorFactions.GetMajorFactionIDs and C_MajorFactions.GetMajorFactionData then
		for _, id in ipairs(C_MajorFactions.GetMajorFactionIDs() or {}) do
			major[id] = true
			local data = C_MajorFactions.GetMajorFactionData(id)
			if data then put(id, data.name, data.renownLevel, data.renownReputationEarned) end
		end
	end
	if C_Reputation and C_Reputation.GetNumFactions and C_Reputation.GetFactionDataByIndex then
		for index = 1, C_Reputation.GetNumFactions() or 0 do
			local data = C_Reputation.GetFactionDataByIndex(index)
			if data and data.factionID and 0 ~= data.factionID and not major[data.factionID] then
				put(data.factionID, data.name, 0, data.currentStanding)
			end
		end
	end
	return state
end

function R.CheckReputation()
	R.reputationPending = false
	if not enabled() then return end
	local current = reputationSnapshot()
	local before = R.reputationState
	R.reputationState = current
	if nil == before then return end
	for id, now in pairs(current) do
		local old = before[id]
		if old and now.level == old.level and now.value ~= old.value then
			R.OnReputation(strformat("%s%+d", tostring(now.name), now.value - old.value))
		end
	end
end

--  UPDATE_FACTION comes in bursts; one comparison for each burst.
function R.RequestReputationCheck()
	if R.reputationPending then return end
	R.reputationPending = true
	C_Timer.After(0.3, function() safe(R.CheckReputation) end)
end

function R.OnReputation(tag)
	local now = GetTime()
	R.recentReputation = R.recentReputation or {}
	tinsert(R.recentReputation, { tag = tag, time = now })
	R.LinkReputation(now)
end

function R.LinkReputation(now)
	local reputations = R.recentReputation
	if nil == reputations then return end
	local kept = {}
	for _, reputation in ipairs(reputations) do
		if (now - reputation.time) <= R.linkWindow then
			tinsert(kept, reputation)
		end
	end
	R.recentReputation = kept
	if 0 == #kept then return end
	local gone = recentlyGone(now)
	for _, vignette in ipairs(gone) do
		for _, reputation in ipairs(kept) do
			if not vignette.linked[reputation.tag] then
				vignette.linked[reputation.tag] = true
				local entry = R.VignetteEntry(vignette)
				entry.reps[reputation.tag] = (entry.reps[reputation.tag] or 0) + 1
				log(strformat("VIGNETTE_REP_LINK: vignetteId=%s name=%s | rep=%s | coords=%s | candidates=%d",
					tostring(vignette.id), tostring(vignette.name), reputation.tag, tostring(vignette.coords), #gone))
			end
		end
	end
end

function R.OnLootOpened()
	--	The GUID of a corpse can be a protected value; anything that goes wrong here just
	--	means the loot source is not known for this link.
	R.lastLoot = nil
	pcall(function()
		local guid = GetLootSourceInfo(1)
		if guid then
			R.lastLoot = { npcId = tonumber(guidPart(guid, 6)), spawn = guidPart(guid, 7), time = GetTime(), guid = guid }
		end
	end)
	safe(R.RecordLoot)
end

--	Brings the links recorded by earlier versions (one entry per spawn and source text)
--	into the per-vignette structure.  The old table is left as it is.
function R.MigrateOldVignetteLinks()
	local old = GrailDatabase.vignetteLinks
	if type(old) ~= "table" or GrailDatabase.researchVignettesMigrated then return end
	for key, name in pairs(old) do
		local guid, source = strmatch(key, "^([^|]+)|(.*)$")
		if guid and strsub(guid, 1, 9) == "Vignette-" then
			local id = tonumber(guidPart(guid, 6))
			if id then
				local entry = R.VignetteEntry({ id = id, name = (type(name) == "string") and name or nil })
				local quests = strmatch(source, "quests=([%d,]+)")
				if quests then
					for questId in gmatch(quests, "%d+") do
						questId = tonumber(questId)
						entry.quests[questId] = (entry.quests[questId] or 0) + 1
					end
				end
				local npcId = tonumber(strmatch(source, "npcId=(%d+)"))
				if npcId then
					entry.npcs[npcId] = (entry.npcs[npcId] or 0) + 1
				end
				local reputation = strmatch(source, "rep=([^|]+)")
				if reputation then
					reputation = strmatch(reputation, "^%s*(.-)%s*$")
					entry.reps[reputation] = (entry.reps[reputation] or 0) + 1
				end
				local coordinates = strmatch(source, "coords=([^|]+)")
				if coordinates and nil == entry.coords then
					entry.coords = strmatch(coordinates, "^%s*(.-)%s*$")
				end
			end
		end
	end
	GrailDatabase.researchVignettesMigrated = true
end

--	----------------------------------------------------------------------------------
--	Quest offers on the map.  Blizzard builds its quest offer and quest hub pins from
--	the functions used here, so the map does not have to be open and no pin frame is
--	touched.  The pins themselves are only read as a fallback, when the functions are
--	missing or return nothing while the map is showing the map in question.
--	----------------------------------------------------------------------------------

local function addOffer(offers, questId, kind, x, y, name)
	questId = tonumber(questId)
	if nil == questId or questId <= 0 or nil ~= offers[questId] then return end
	offers[questId] = { kind = kind, x = x, y = y, name = name }
end

function R.OffersFromPins(mapId)
	local offers = {}
	if not (WorldMapFrame and WorldMapFrame:IsShown() and WorldMapFrame:GetMapID() == mapId) then return offers end
	local pools = WorldMapFrame.pinPools
	if type(pools) ~= "table" then return offers end
	--	Only pools that already exist are read; nothing is created and the canvas is not walked.
	pcall(function()
		local offerPool = pools["QuestOfferPinTemplate"]
		if offerPool and offerPool.EnumerateActive then
			for pin in offerPool:EnumerateActive() do
				addOffer(offers, pin.questID, pin.isCampaign and "campaign_offer" or "offer", pin.normalizedX, pin.normalizedY, pin.questName)
			end
		end
		local hubPool = pools["QuestHubPinTemplate"]
		if hubPool and hubPool.EnumerateActive then
			for pin in hubPool:EnumerateActive() do
				local provider = pin.dataProvider
				if provider and type(provider.questOffers) == "table" then
					for questId, info in pairs(provider.questOffers) do
						addOffer(offers, questId, info.isCampaign and "campaign_offer" or "offer", info.x, info.y, info.questName)
					end
				end
			end
		end
	end)
	return offers
end

--	Returns the offers of a map keyed by quest id, and where they came from ("api" or "pins").
--	The API part is Grail:_MapQuestOffers, which the map scan in the main file uses as well.
function R.MapOffers(mapId)
	local offers, source = {}, "api"
	if nil == mapId then return offers, source end
	if Grail._MapQuestOffers then
		offers = Grail:_MapQuestOffers(mapId)
	end
	if nil ~= next(offers) then
		return offers, source
	end
	local fromPins = R.OffersFromPins(mapId)
	if nil ~= next(fromPins) then
		offers, source = fromPins, "pins"
	end
	--	Offers read from the pins still need their quest hub.
	if source == "pins" and C_AreaPoiInfo and C_AreaPoiInfo.GetQuestHubsForMap and C_QuestHub and C_QuestHub.IsQuestCurrentlyRelatedToHub then
		local hubs = C_AreaPoiInfo.GetQuestHubsForMap(mapId)
		if hubs and #hubs > 0 then
			for questId, offer in pairs(offers) do
				for _, hubId in ipairs(hubs) do
					if C_QuestHub.IsQuestCurrentlyRelatedToHub(questId, hubId) then
						offer.hub = hubId
						break
					end
				end
			end
		end
	end
	return offers, source
end

--	The offers of the map the player is on and of its parent, so an offer that is only
--	drawn on the zone map is noticed while standing in a city or a cave.
function R.OffersAroundPlayer()
	local mapId = playerMap()
	local offers, sources = {}, {}
	if nil == mapId then return offers, mapId, "" end
	local maps = { mapId }
	local info = C_Map.GetMapInfo and C_Map.GetMapInfo(mapId)
	if info and info.parentMapID and info.parentMapID > 0 then
		tinsert(maps, info.parentMapID)
	end
	for _, id in ipairs(maps) do
		local found, source = R.MapOffers(id)
		sources[source] = true
		for questId, offer in pairs(found) do
			if nil == offers[questId] then
				offer.mapId = id
				offers[questId] = offer
			end
		end
	end
	local names = {}
	for source in pairs(sources) do tinsert(names, source) end
	return offers, mapId, tconcat(names, "+")
end

--	Taken when a quest is offered or about to be turned in, so there is a state from
--	before the action to compare against.
function R.CaptureBaseline(label)
	if not enabled() then return end
	local mapId = playerMap()
	local baseline = R.baseline
	if baseline and baseline.mapId == mapId and (GetTime() - baseline.time) <= 30 then return end
	R.baseline = { mapId = mapId, offers = R.OffersAroundPlayer(), time = GetTime(), label = label }
end

function R.OnQuestAction(action, questId)
	if not enabled() or nil == questId then return end
	local baseline = R.baseline
	R.baseline = nil
	if nil == baseline or baseline.mapId ~= playerMap() then return end
	local actionTrigger = strformat("%s:%d", action, questId)
	local reported = {}
	for _, delay in ipairs(R.diffDelays) do
		C_Timer.After(delay, function()
			if not enabled() then return end
			local current, mapId, source = R.OffersAroundPlayer()
			if mapId ~= baseline.mapId then return end
			--	A quest reset between the baseline and now changes offers by itself (new
			--	dailies, rotated world quests), so those changes are credited to the reset.
			--	The baseline is at most 30 s older than the action, hence the window.
			local trigger = actionTrigger
			local resetKind = Grail._NearQuestReset and Grail:_NearQuestReset(R.resetWindow) or nil
			if resetKind then
				trigger = strformat("reset:%s/%s", resetKind, actionTrigger)
			end
			R.ReportOfferChanges(baseline.offers, current, questId, trigger, delay, source, reported)
		end)
	end
end

local function coordinatesOf(offer)
	if nil ~= offer.x and nil ~= offer.y then
		return strformat("%s:%.2f,%.2f", tostring(offer.mapId), offer.x * 100, offer.y * 100)
	end
	return tostring(offer.mapId)
end

--	Writes one line per offer that appeared or disappeared.  The quest that was just
--	accepted or turned in is left out, and each change is written once per action and
--	once for all time (the same pair is not interesting a second time).
function R.ReportOfferChanges(before, after, actionQuestId, trigger, delay, source, reported)
	local seen = GrailDatabase.researchSeen
	local function report(event, questId, offer)
		if questId == actionQuestId then return end
		local key = strformat("%s|%d", event, questId)
		if reported[key] then return end
		reported[key] = true
		local seenKey = strformat("O|%d|%s|%s", questId, event, trigger)
		if seen[seenKey] then return end
		seen[seenKey] = true
		local renown = "?"
		local okRenown, text = pcall(function() return renownText(R.ReadRenown(true)) end)
		if okRenown and text then renown = text end
		log(strformat("QUESTPIN: %s questId=%d type=%s | trigger=%s delay=%d | coords=%s | hub=%s | source=%s | renown=%s",
			event, questId, tostring(offer.kind), trigger, delay, coordinatesOf(offer), tostring(offer.hub), source, renown))
	end
	for questId, offer in pairs(after) do
		if nil == before[questId] then report("appeared", questId, offer) end
	end
	for questId, offer in pairs(before) do
		if nil == after[questId] then report("disappeared", questId, offer) end
	end
end

--	----------------------------------------------------------------------------------
--	Switching on and off
--	----------------------------------------------------------------------------------

local frame = CreateFrame("Frame")
R.frame = frame

local researchEvents = {
	"PLAYER_REGEN_ENABLED",
	"GOSSIP_SHOW", "GOSSIP_CLOSED",
	"ITEM_TEXT_READY",
	"LOOT_OPENED", "LOOT_CLOSED",
	"QUEST_DETAIL", "QUEST_PROGRESS", "QUEST_COMPLETE", "QUEST_ACCEPTED", "QUEST_TURNED_IN",
	"QUEST_GREETING",
	"CRITERIA_UPDATE",
	"VIGNETTES_UPDATED",
	"MAJOR_FACTION_RENOWN_LEVEL_CHANGED",
	"UPDATE_FACTION",
	"CINEMATIC_START", "CINEMATIC_STOP", "PLAY_MOVIE", "STOP_MOVIE",
	"ACHIEVEMENT_EARNED", "CRITERIA_EARNED", "CRITERIA_COMPLETE",
	"PLAYER_SOFT_INTERACT_CHANGED", "UI_ERROR_MESSAGE",
	}

local function eventExists(event)
	if C_EventUtils and C_EventUtils.IsEventValid then
		return C_EventUtils.IsEventValid(event)
	end
	return true
end

function R.InstallHooks()
	if R.hooksInstalled then return end
	R.hooksInstalled = true
	if C_GossipInfo then
		if C_GossipInfo.SelectOptionByIndex then
			hooksecurefunc(C_GossipInfo, "SelectOptionByIndex", function(orderIndex) R.OnGossipSelected(true, orderIndex) end)
		end
		if C_GossipInfo.SelectOption then
			hooksecurefunc(C_GossipInfo, "SelectOption", function(optionId) R.OnGossipSelected(false, optionId) end)
		end
	end
	--	The map scan in the main file records offers and their type flags itself.
end

function R.Enable(atLogin)
	GrailDatabase.gossipQuestLinks = GrailDatabase.gossipQuestLinks or {}
	GrailDatabase.vignetteQuestLinks = GrailDatabase.vignetteQuestLinks or {}
	GrailDatabase.researchSeen = GrailDatabase.researchSeen or {}
	R.MigrateOldVignetteLinks()
	R.InstallHooks()
	for _, event in ipairs(researchEvents) do
		if eventExists(event) then
			pcall(frame.RegisterEvent, frame, event)
		end
	end
	R.PrimeCompleted()
	R.reputationState = nil
	safe(R.CheckReputation)
	R.watchedAchievements = {}
	R.criteriaState = {}
	R.criteriaSeen = nil
	R.vignettes = nil
	R.renown = nil
	R.sightingSeen = nil
	safe(R.BuildSightingIndex)
	safe(R.MarkAccountDone)
	if R.absentTicker then R.absentTicker:Cancel() end
	if C_Timer and C_Timer.NewTicker then R.absentTicker = C_Timer.NewTicker(10, function() safe(R.CheckAbsent) end) end
	if atLogin then
		R.wantLoginDifference = true
		R.TryLoginDifference()
	else
		R.previousCompleted = nil
	end
end

function R.Disable()
	for _, event in ipairs(researchEvents) do
		pcall(frame.UnregisterEvent, frame, event)
	end
	R.completed = nil
	R.baseline = nil
	R.gossip = nil
	R.lastGossip = nil
	R.lastBook = nil
	R.lastLoot = nil
	R.vignettes = nil
	R.goneVignettes = nil
	R.waitingQuests = nil
	R.renown = nil
	R.sightingSeen = nil
	R.spawnIndex = nil
	R.sourceIndex = nil
	R.pendingDone = nil
	R.softTarget = nil
	if R.absentTicker then
		R.absentTicker:Cancel()
		R.absentTicker = nil
	end
	R.cinematicAt = nil
	R.cinematicStopped = nil
	R.recentAchievements = nil
	R.watchedAchievements = nil
	R.criteriaState = nil
	R.criteriaSeen = nil
	R.recentFound = nil
	R.softObject = nil
	R.recentReputation = nil
	R.reputationState = nil
	R.reputationPending = false
	R.turnedIn = nil
	R.offersLogged = nil
	R.lastOffered = nil
	R.wantLoginDifference = false
end

local handlers = {
	PLAYER_REGEN_ENABLED = function()
		if R.pollAfterCombat then
			R.pollAfterCombat = false
			R.RequestCheck("combat ended")
		end
	end,
	GOSSIP_SHOW = function() R.OnGossipShow() end,
	GOSSIP_CLOSED = function() R.RequestCheck("gossip closed") end,
	ITEM_TEXT_READY = function() R.OnItemTextReady() end,
	LOOT_OPENED = function() R.OnLootOpened() end,
	LOOT_CLOSED = function() R.RequestCheck("loot") end,
	QUEST_DETAIL = function()
		R.CaptureBaseline("QUEST_DETAIL")
		safe(R.OnQuestDetail)
	end,
	QUEST_GREETING = function() safe(R.OnQuestGreeting) end,
	QUEST_PROGRESS = function() R.CaptureBaseline("QUEST_PROGRESS") end,
	QUEST_COMPLETE = function() R.CaptureBaseline("QUEST_COMPLETE") end,
	--	Older clients pass (questIndex, questId), newer ones only (questId).
	QUEST_ACCEPTED = function(first, second) R.OnQuestAction("accept", tonumber(second or first)) end,
	QUEST_TURNED_IN = function(questId)
		questId = tonumber(questId)
		if nil ~= questId then
			local now = GetTime()
			R.turnedIn = R.turnedIn or {}
			for id, when in pairs(R.turnedIn) do
				if (now - when) > 60 then R.turnedIn[id] = nil end
			end
			R.turnedIn[questId] = now
		end
		R.OnQuestAction("turnin", questId)
		R.RequestCheck("quest turned in")
	end,
	CRITERIA_UPDATE = function() R.RequestCheck("criteria", R.pollGapBusy) end,
	VIGNETTES_UPDATED = function() R.OnVignettesUpdated() end,
	MAJOR_FACTION_RENOWN_LEVEL_CHANGED = function(factionId, newLevel)
		R.renown = nil
		R.OnReputation(strformat("renown:%s+%s", tostring(factionId), tostring(newLevel)))
	end,
	CINEMATIC_START = function() R.OnCutscene("CINEMATIC_START") end,
	PLAY_MOVIE = function(movieId) R.OnCutscene("PLAY_MOVIE", movieId) end,
	CINEMATIC_STOP = function() R.OnCutsceneStop("CINEMATIC_STOP") end,
	STOP_MOVIE = function() R.OnCutsceneStop("STOP_MOVIE") end,
	ACHIEVEMENT_EARNED = function(achievementId) R.OnAchievement(achievementId, nil) end,
	--	The third value says whether the achievement was already earned on the account.
	CRITERIA_EARNED = function(achievementId, description, earnedOnAccount)
		safe(R.OnCriteriaEarned, achievementId, description, earnedOnAccount)
	end,
	CRITERIA_COMPLETE = function(criteriaId) safe(R.OnCriteriaComplete, criteriaId) end,
	PLAYER_SOFT_INTERACT_CHANGED = function(_, newTarget) R.OnSoftInteract(newTarget) end,
	UI_ERROR_MESSAGE = function(first, second) safe(R.OnError, type(second) == "string" and second or tostring(first)) end,
	UPDATE_FACTION = function() R.RequestReputationCheck() end,
	}

frame:SetScript("OnEvent", function(_, event, ...)
	if "ADDON_LOADED" == event then
		if "Grail" ~= ... then return end
		frame:UnregisterEvent("ADDON_LOADED")
		--	Grail's record of completed quests as the previous session left it; Grail
		--	itself refreshes it later during startup.
		if type(GrailDatabasePlayer) == "table" and type(GrailDatabasePlayer["completedQuests"]) == "table" then
			local copy = {}
			for index, bits in pairs(GrailDatabasePlayer["completedQuests"]) do
				copy[index] = bits
			end
			R.previousCompleted = copy
		end
		--	Earlier research versions ran WoW: Forever under the "_classic_" name.  The data
		--	is moved to the name Grail uses now, unless something is already stored there.
		if Grail.existsForever and type(GrailDatabase) == "table"
			and nil ~= GrailDatabase["_classic_"] and nil == GrailDatabase["_forever_"]
			and not (IsBetaBuild and IsBetaBuild()) and not (IsTestBuild and IsTestBuild()) then
			GrailDatabase["_forever_"] = GrailDatabase["_classic_"]
			GrailDatabase["_classic_"] = nil
		end
	elseif "PLAYER_ENTERING_WORLD" == event then
		frame:UnregisterEvent("PLAYER_ENTERING_WORLD")
		if enabled() then
			R.Enable(true)
		else
			R.previousCompleted = nil
		end
	elseif enabled() then
		local handler = handlers[event]
		if handler then handler(...) end
	end
end)
frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")

Grail:RegisterSlashOption("research", "|cFF00FF00research|r => toggles the optional data collection for database contributors on and off, printing new value", function()
	if nil == Grail.GDE then return end
	Grail.GDE.research = not Grail.GDE.research
	if Grail.GDE.research then
		R.Enable(false)
	else
		R.Disable()
	end
	securePrint(strformat("Grail research data collection now %s", Grail.GDE.research and "ON" or "OFF"))
end)
