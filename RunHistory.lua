-- Ironmon Tracker extension: keeps a line about every run in "Run History.csv" and about every battle in "Battle History.csv"
-- (in the tracker folder), and shows the stats in the tracker: gear icon -> Run stats.
-- A run's line is written when New Run has made the next game.
-- Home: https://github.com/devon-monzo/RunStats-IronmonExtension. This file's name is the extension's key: keep it.
local function RunHistory()
	local self = {}
	self.version = "2.2"
	self.name = "Run History"
	self.author = "devon-monzo"
	self.github = "devon-monzo/RunStats-IronmonExtension"
	self.url = "https://github.com/" .. self.github
	self.description = "Saves how every run and battle went, and shows your stats: how far you get, what beats you and where your time goes."

	local COLUMNS = { "Date", "Profile", "Run", "Result", "Pokemon", "Level", "Badges", "EliteFour", "Trainers", "Location", "Stage", "BeatenBy", "Dungeons",
		"HP", "Atk", "Def", "SpA", "SpD", "Spe", "Moves", "Team", "Minutes",
		-- Since 2.0. New columns always go at the end: older lines simply don't have them.
		"Started", "Seconds", "Cause", "CauseHow", "Turns", "FoeHP", "FoeLeft", "HealsLeft", "Starter", "Ball", "Forms", "Types", "BST", "Ability", "Item",
		"Splits", "Places", "BattleSeconds", "MovesUsed", "KOs", "CloseCalls", "Steps", "Healed", "WildBattles", "TrainerBattles", "Caught", "Shopped",
		"RunId" } -- since 2.1
	local BATTLE_COLUMNS = { "Date", "Profile", "Run", "Second", "Place", "Foe", "FoeTeam", "Result", "Turns", "Seconds", "Pokemon", "Level",
		"HPBefore", "HPAfter", "HPMax", "KOs", "Cause", "CauseHow", "RunId",
		"Clock", "Undone" } -- since 2.2
	local run = {}          -- what is known about the current run, by column name
	local tracking = false  -- false if the loaded game isn't the active profile's
	local runId = ""        -- which game this is: the attempts counter can be set back, so its numbers can come twice
	local over = false      -- the run was lost or won: keep it as it was at that moment
	local foe = nil         -- who the current or last battle was against
	local stage = nil       -- "Elite Four 1" to "Elite Four 4" or "Champion" if that is who it was
	local savedKey = nil
	local lastProgress = nil -- the previous reading of the progress, to compare with the next one
	local updates = 0
	local extraTime = 0      -- play time the tracker itself has forgotten
	local lastClock = nil    -- the game's own clock at the previous reading
	local checkpoints = {}   -- the progress after every battle and change, oldest first: { clock, column = value }
	local PROGRESS = { "Badges", "EliteFour", "Splits", "KOs", "MovesUsed", "CloseCalls", "Forms", "Dungeons" }
	local lastTime = nil     -- the play time at the previous update
	local fight = nil        -- the current battle, for Battle History.csv
	local message = nil      -- the last message in the battle that says why a Pokemon loses HP
	local faint = nil        -- the last of your Pokemon to faint in this battle, and why
	local lastScript, lastHP = nil, {}
	local lostFrames = nil   -- counts the frames since the battle was lost
	local writeLostFight
	local replaceFile

	local function profileName()
		return FileManager.extractFileNameFromPath(Options.FILES["Settings File"] or "") or ""
	end
	-- Survives closing BizHawk between losing and pressing New Run
	local function currentRunFile() return FileManager.prependDir(profileName() .. " Current Run.txt") end
	local function pokemonName(id) return PokemonData.Pokemon[id] and PokemonData.Pokemon[id].name or "Unknown" end

	-- Every randomized game has its own hash. The letter in front keeps Excel from reading it as a number.
	local function findRunId()
		local hash = (GameSettings.getRomHash() or ""):gsub("^%w+:", "")
		return hash ~= "" and "R" .. hash:sub(1, 12):upper() or ""
	end

	local function loadCurrentRun()
		local found = {}
		local file = io.open(currentRunFile(), "r")
		if file then
			for line in file:lines() do
				local key, value = line:match("^(%w+)=([^\r]*)")
				if key then found[key] = value end
			end
			file:close()
		end
		-- Before 2.1 there was only the number to go by
		local same = found.RunId == runId
		if (found.RunId or "") == "" then same = found.Run == tostring(Main.currentSeed) end
		return same and found or {}
	end

	local function saveCurrentRun()
		local file = io.open(currentRunFile(), "w")
		if not file then return end
		for _, c in ipairs(COLUMNS) do file:write(c, "=", tostring(run[c] or ""), "\n") end
		file:write("SaveId=", tostring(run.SaveId or ""), "\n", "Clock=", tostring(run.Clock or ""), "\n")
		file:close()
	end

	-- Some columns hold a list of numbers, as "Route 101=60; Route 103=30"
	local function readList(text)
		local list = {}
		for name, n in (text or ""):gmatch("([^;=]+)=(%d+)") do list[#list + 1] = { name = name:match("^%s*(.*)$"), n = tonumber(n) } end
		return list
	end
	local function addTo(column, name, n)
		name = tostring(name):gsub("[;=]", " ")
		local list, parts, found = readList(run[column]), {}, false
		for _, item in ipairs(list) do
			if item.name == name then item.n, found = item.n + n, true end
		end
		if not found then list[#list + 1] = { name = name, n = n } end
		for i, item in ipairs(list) do parts[i] = string.format("%s=%d", item.name, item.n) end
		run[column] = table.concat(parts, "; ")
	end
	local function playtime() return (Tracker.Data.playtime or 0) + extraTime end
	-- The play time in the save itself, in seconds. It goes back when you do: an unsaved game, a save state, "Retry the battle"
	local function gameClock()
		local save = Utils.getSaveBlock2Addr()
		return Memory.readword(save + 0xE) * 3600 + Memory.readbyte(save + 0x10) * 60 + Memory.readbyte(save + 0x11)
	end
	-- When something was reached for the first time, in seconds of play time
	local function reached(name)
		for _, item in ipairs(readList(run.Splits)) do
			if item.name == name then return end
		end
		addTo("Splits", name, playtime())
	end

	-- On BizHawk the tracker turns some names (not all) into Latin-1, for example the e in Pokemon. Make it all UTF-8.
	local function toUtf8(text)
		if utf8.len(text) then return text end
		return (text:gsub("[\128-\255]", function(c) return utf8.char(c:byte()) end))
	end

	-- Writes a new file first, so that nothing is lost if this goes wrong halfway. True if it worked.
	function replaceFile(path, text)
		local new, old = path .. ".new", path .. ".old"
		local file = io.open(new, "w")
		if not file then return false end
		local written = file:write(text)
		if not file:close() or not written then os.remove(new) return false end
		os.remove(old)
		if not os.rename(path, old) then os.remove(new) return false end
		if not os.rename(new, path) then os.rename(old, path) return false end
		os.remove(old)
		return true
	end

	-- A file from an older version has fewer columns: give it the new header line. The lines themselves stay as they are.
	local function updateHeader(path, columns)
		local file = io.open(path, "r")
		if not file then return end
		local header, wanted = file:read("l") or "", table.concat(columns, ",")
		header = header:gsub("^\239\187\191", ""):gsub("\r$", "")
		if header == wanted or wanted:sub(1, #header + 1) ~= header .. "," then file:close() return end
		local lines = file:read("a")
		file:close()
		replaceFile(path, "\239\187\191" .. wanted .. "\n" .. lines)
	end

	---------------------------------------- Going back ----------------------------------------
	-- When the game goes back to an earlier point, so does the run's progress. The time spent stays: it was spent.
	local function checkpointFile() return FileManager.prependDir(profileName() .. " Checkpoints.txt") end

	local function checkpointLine(point)
		local values = { point.clock }
		for i, c in ipairs(PROGRESS) do values[i + 1] = tostring(point[c] or "") end
		return table.concat(values, "\t") .. "\n"
	end

	local function writeCheckpoints()
		local file = io.open(checkpointFile(), "w")
		if not file then return end
		file:write(runId, "\n")
		for _, point in ipairs(checkpoints) do file:write(checkpointLine(point)) end
		file:close()
	end

	local function loadCheckpoints()
		local file = io.open(checkpointFile(), "r")
		if not file then return end
		if (file:read("l") or ""):gsub("\r$", "") == runId then
			for line in file:lines() do
				local values = {}
				for value in (line:gsub("\r$", "") .. "\t"):gmatch("([^\t]*)\t") do values[#values + 1] = value end
				local point = { clock = tonumber(values[1]) }
				for i, c in ipairs(PROGRESS) do point[c] = values[i + 1] end
				if point.clock and #values == #PROGRESS + 1 then checkpoints[#checkpoints + 1] = point end
			end
		end
		file:close()
	end

	local function addCheckpoint(clock, always)
		local point, last = { clock = clock }, checkpoints[#checkpoints]
		local changed = not last or (always and last.clock < clock)
		for _, c in ipairs(PROGRESS) do
			point[c] = tostring(run[c] or "")
			changed = changed or point[c] ~= last[c]
		end
		if not changed then return end
		checkpoints[#checkpoints + 1] = point
		if #checkpoints == 1 then writeCheckpoints() return end
		local file = io.open(checkpointFile(), "a")
		if file then file:write(checkpointLine(point)) file:close() end
	end

	-- The battles after this moment didn't happen any more. Their lines end with "RunId","Clock","Undone".
	local function undoBattles(clock)
		local path = FileManager.prependDir("Battle History.csv")
		local file = io.open(path, "r")
		if not file then return end
		local text = file:read("a")
		file:close()
		local found = false
		text = text:gsub('"' .. runId .. '","(%d+)",""(\r?\n)', function(at, lineEnd)
			if tonumber(at) <= clock then return end
			found = true
			return string.format('"%s","%s","Yes"%s', runId, at, lineEnd)
		end)
		if found and not replaceFile(path, text) then print("> Run History: couldn't mark the undone battles. Is Battle History.csv open in another program?") end
	end

	-- To the last checkpoint that isn't later than this moment; -1 is a new game, from before you had a Pokemon
	local function goBack(clock)
		writeLostFight()
		while checkpoints[#checkpoints] and checkpoints[#checkpoints].clock > clock do table.remove(checkpoints) end
		writeCheckpoints()
		undoBattles(clock)
		local point = checkpoints[#checkpoints] or { Splits = clock >= 0 and (run.Splits or ""):match("Pokemon=%d+") or nil }
		for _, c in ipairs(PROGRESS) do run[c] = point[c] end
		run.Trainers, updates = nil, 0 -- count them again right away
		if clock < 0 then
			run.Starter, run.Forms = run.Pokemon, run.Pokemon
			reached("Pokemon")
		end
	end

	local function addLine(fileName, columns, row)
		local path = FileManager.prependDir(fileName)
		local isNew = not FileManager.fileExists(path)
		if not isNew then updateHeader(path, columns) end
		local file = io.open(path, "a")
		if not file then
			print(string.format("> Run History: couldn't save this. Is %s open in another program?", fileName))
			return false
		end
		if isNew then file:write("\239\187\191", table.concat(columns, ","), "\n") end
		local values = {}
		for i, c in ipairs(columns) do values[i] = '"' .. toUtf8(tostring(row[c] or "")):gsub('"', '""') .. '"' end
		file:write(table.concat(values, ","), "\n")
		file:close()
		return true
	end

	local function addToHistory()
		writeLostFight()
		run.Date = os.date("%Y-%m-%d %H:%M")
		run.Profile = profileName()
		run.Run, run.RunId = Main.currentSeed, runId
		if not run.Result or run.Result == "" then run.Result = "Quit" end
		if addLine("Run History.csv", COLUMNS, run) then
			os.remove(currentRunFile())
			os.remove(checkpointFile())
		end
	end

	-- The Elite Four in order, then the champion, as lists of trainer ids
	local function league()
		local names = { "Sidney", "Phoebe", "Glacia", "Drake", GameSettings.game == 2 and "Wallace" or "Steven" }
		if GameSettings.game == 3 or GameSettings.game == 5 then names = { "Lorelei", "Bruno", "Agatha", "Lance", "Champion" } end
		local trainers, list = TrainerData.getCommonTrainers() or {}, {}
		for i, name in ipairs(names) do list[i] = trainers[name] or {} end
		return list
	end

	-- They can only be fought with all 8 badges, and in order
	local function eliteFourBeaten(badges)
		if badges < 8 then return 0 end
		local list = league()
		for i = 1, 4 do
			if not list[i][1] or not Program.hasDefeatedTrainer(list[i][1]) then return i - 1 end
		end
		return 4
	end

	local function badgesWon()
		local badges, bits = 0, Program.readBadgeBits() or 0
		for i = 0, 7 do badges = badges + Utils.getbits(bits, i, 1) end
		return badges
	end

	-- Badges and Elite Four only ever go up, so one bad reading would stay for the whole run. The game moves its save data
	-- around in memory (at battles and doors), so only believe what reads the same twice in a row.
	local function updateProgress()
		local badges = badgesWon()
		local eliteFour = eliteFourBeaten(badges)
		local saveId = tostring(Memory.readdword(Utils.getSaveBlock2Addr() + 0xA)) -- the player's trainer id
		local progress = table.concat({ saveId, badges, eliteFour }, "|")
		local clock = gameClock()
		local steady = progress == lastProgress and lastClock and clock >= lastClock and clock - lastClock <= 3
		lastProgress, lastClock = progress, clock
		if not steady then return end
		-- Another trainer id: the same game was started again from the beginning
		if run.SaveId and run.SaveId ~= saveId then goBack(-1)
		elseif clock < math.max(tonumber(run.Clock) or 0, checkpoints[1] and checkpoints[#checkpoints].clock or 0) then goBack(clock) end
		run.SaveId, run.Clock = saveId, clock
		-- Without an earlier reading there is no telling when these were won
		local hadBadges, hadEliteFour = tonumber(run.Badges), tonumber(run.EliteFour)
		for i = (hadBadges or badges) + 1, badges do reached("Badge " .. i) end
		for i = (hadEliteFour or eliteFour) + 1, eliteFour do reached("Elite Four " .. i) end
		run.Badges = math.max(badges, hadBadges or 0)
		-- The game forgets who was beaten when you leave the Elite Four, so keep the furthest
		run.EliteFour = math.max(eliteFour, hadEliteFour or 0)
		if not checkpoints[1] or not Battle.inActiveBattle() then addCheckpoint(clock) end -- endFight does the battles
	end

	-- "Rival 1", "Roxanne" and so on, or nil for an ordinary trainer. The randomizer gives everyone a new name every run.
	local function knownAs(trainerId)
		for name, ids in pairs(TrainerData.getCommonTrainers() or {}) do
			for _, id in ipairs(ids) do
				if id == trainerId and name ~= "Tate Liza" then return name end -- also listed as "Tate & Liza"
			end
		end
	end

	local function stageOf(trainerId)
		for i, ids in ipairs(league()) do
			for _, id in ipairs(ids) do
				if id == trainerId then return i == 5 and "Champion" or ("Elite Four " .. i) end
			end
		end
	end

	-- The tracker knows which areas are dungeons in every game (all floors are one area). It counts some gyms too; skip those.
	local function addDungeon(mapId)
		local area = (RouteData.Info[mapId] or {}).area
		if not area or not area.dungeon or area.name:find("Gym") then return end
		local visited = run.Dungeons or ""
		if not ("; " .. visited .. "; "):find("; " .. area.name .. "; ", 1, true) then
			run.Dungeons = visited == "" and area.name or (visited .. "; " .. area.name)
		end
	end

	local function trainersBeaten()
		local n, save = 0, Utils.getSaveBlock1Addr()
		for id in pairs(TrainerData.Trainers or {}) do
			if TrainerData.shouldUseTrainer(id) and Program.hasDefeatedTrainer(id, save) then n = n + 1 end
		end
		return n
	end

	-- The tracker's own rule for this profile. True as soon as the Pokemon faints, a moment before its game over screen
	local function hasLost()
		local conditions = GameOverScreen.LossConditions
		return (conditions[Options["Game Over condition"] or ""] or conditions.LeadPokemonFaints)() == true
	end

	---------------------------------------- Why a Pokemon fainted ----------------------------------------
	-- A battle runs on small scripts. One that waits for its message (waitmessage, 0x12) has the number of that message right before it:
	-- in the script itself (printstring, 0x10) or in a list (printfromtable, 0x13). The numbers are the same in all five games:
	-- https://github.com/pret/pokefirered/blob/master/include/constants/battle_string_ids.h
	local MESSAGES = { [42] = "Poison", [48] = "Burn", [94] = "Wrap or a similar move", [96] = "Crashing after a missed kick", [100] = "Recoil",
		[102] = "Sandstorm", [103] = "Hail", [106] = "Leech Seed", [140] = "Destiny Bond", [145] = "Nightmare", [147] = "Curse", [149] = "Spikes",
		[151] = "Perish Song", [162] = "Future Sight or Doom Desire", [207] = "Rough Skin", [230] = "Confusion", [313] = "Liquid Ooze" }
	-- These come after the HP is gone; the others before. True: it is always about the Pokemon whose turn the game is handling
	local COMES_AFTER = { [100] = true, [106] = true, [149] = false, [207] = true, [313] = false }

	local function battleMoment()
		return Memory.readbyte(GameSettings.gBattlerAttacker), Battle.turnCount, Memory.readbyte(GameSettings.gCurrentTurnActionNumber)
	end
	-- gCurrentMove isn't in the tracker's lists, but it is always the same distance from an address that is
	local function currentMove()
		local id = Memory.readword(GameSettings.gBattlerAttacker - 0x21)
		return MoveData.isValid(id) and MoveData.Moves[id].name or nil
	end

	local function messageAt(script)
		if Memory.readbyte(script) ~= 0x12 then return end
		if Memory.readbyte(script - 1) == 0x08 and Memory.readbyte(script - 5) == 0x13 then
			local choice = Memory.readbyte(GameSettings.gBattleCommunication + 5)
			return Memory.readword(Memory.readdword(script - 4) + choice * 2)
		elseif Memory.readbyte(script - 3) == 0x10 then
			return Memory.readword(script - 2)
		end
	end

	local function setCause(cause, how)
		faint.Cause, faint.CauseHow = cause, how
		if lostFrames then -- the run was already lost when this became clear
			run.Cause, run.CauseHow = cause, how
			saveCurrentRun()
		end
	end

	local function onScript(script)
		local attacker, turn, action = battleMoment()
		-- Right after attackstring (0x02), "X used Y!": count your own moves
		if attacker == 0 and not over and Memory.readbyte(script) == 0x03 and Memory.readbyte(script - 1) == 0x02 then
			local move = currentMove()
			if move then addTo("MovesUsed", move, 1) end
			return
		end
		local id = messageAt(script)
		if not id or not MESSAGES[id] then return end
		if COMES_AFTER[id] == nil then
			message = { text = MESSAGES[id], attacker = attacker, turn = turn, action = action }
		elseif faint and faint.turn == turn and faint.action == action and (faint.battler == attacker or not COMES_AFTER[id]) then
			setCause(MESSAGES[id], "")
		end
	end

	local function onFaint(battler)
		local attacker, turn, action = battleMoment()
		faint = { battler = battler, turn = turn, action = action }
		if message and message.attacker == attacker and message.turn == turn and message.action == action then
			setCause(message.text, "")
		elseif action >= Battle.numBattlers then
			setCause("End of the turn", "") -- Leech Seed only says so afterwards
		elseif attacker % 2 == 0 then
			setCause("Your own " .. (currentMove() or "move"), "")
		else
			local how, flags = {}, Memory.readbyte(GameSettings.gMoveResultFlags)
			if Memory.readbyte(GameSettings.gBattlerAttacker + 6) == 2 then how[#how + 1] = "Critical hit" end -- gCritMultiplier
			if Utils.getbits(flags, 1, 1) == 1 then how[#how + 1] = "Super effective" end
			if Utils.getbits(flags, 2, 1) == 1 then how[#how + 1] = "Not very effective" end
			setCause(currentMove() or "Unknown", table.concat(how, "; "))
		end
	end

	-- Every frame: the messages and the moment the HP is gone are too short for twice a second
	function self.afterEachFrame()
		if not tracking or not Battle.inActiveBattle() then return end
		local script = Memory.readdword(GameSettings.gBattlescriptCurrInstr)
		if script ~= lastScript and script >= 0x08000008 and script < 0x0A000000 then onScript(script) end
		lastScript = script
		for battler = 0, Battle.numBattlers == 4 and 2 or 0, 2 do
			local hp = Memory.readword(GameSettings.gBattleMons + battler * Program.Addresses.sizeofBattlePokemon + 0x28)
			-- In some double battles the one beside you isn't yours
			local mine = Memory.readword(GameSettings.gBattlerPartyIndexes + battler * 2) < (Battle.partySize or 6)
			if hp == 0 and (lastHP[battler] or 0) > 0 and mine then onFaint(battler) end
			lastHP[battler] = hp
		end
		-- A lost battle is written down 4 seconds after the faint: by then the game has said everything about it
		if lostFrames then
			lostFrames = lostFrames + 1
			if lostFrames >= 240 then writeLostFight() end
		end
	end

	---------------------------------------- Battles ----------------------------------------
	local OUTCOMES = { [1] = "Won", [2] = "Lost", [3] = "Draw", [4] = "Ran", [5] = "Ran", [6] = "Foe fled", [7] = "Caught" }

	local function newFight()
		fight, message, faint, lastScript, lastHP, lostFrames = { Second = playtime() }, nil, nil, nil, {}, nil
	end

	local function endFight(result)
		if not fight or fight.saved or not fight.Foe then return end
		fight.saved = true
		local lead = TrackerAPI.getPlayerPokemon(1) or {}
		fight.Date, fight.Profile, fight.Run, fight.RunId = os.date("%Y-%m-%d %H:%M"), profileName(), Main.currentSeed, runId
		fight.Result = result
		fight.Seconds = playtime() - fight.Second
		fight.Pokemon, fight.Level = pokemonName(lead.pokemonID), lead.level
		fight.HPAfter, fight.HPMax = fight.HPAfter or lead.curHP, (lead.stats or {}).hp
		fight.KOs = math.max(Memory.readbyte(GameSettings.gBattleResults + 1), fight.KOs or 0) -- opponentFaintCounter
		fight.Clock = fight.Clock or gameClock()
		if faint then fight.Cause, fight.CauseHow = faint.Cause, faint.CauseHow end
		run.KOs = (tonumber(run.KOs) or 0) + fight.KOs
		if not over and (lead.curHP or 0) > 0 and lead.curHP * 10 <= (fight.HPMax or 0) then run.CloseCalls = (tonumber(run.CloseCalls) or 0) + 1 end
		addLine("Battle History.csv", BATTLE_COLUMNS, fight)
		addCheckpoint(fight.Clock, true)
	end

	function writeLostFight()
		if not lostFrames then return end
		lostFrames = nil
		endFight("Lost")
		saveCurrentRun()
	end

	function self.afterBattleBegins()
		writeLostFight()
		if tracking then newFight() end
	end
	function self.afterBattleEnds()
		writeLostFight()
		if tracking then endFight(OUTCOMES[Memory.readbyte(GameSettings.gBattleOutcome)] or "Other") end
		fight = nil
	end

	local function foeTeam()
		local team, left = {}, 0
		for i = 1, 6 do
			local p = Tracker.getPokemon(i, false)
			if p and PokemonData.isValid(p.pokemonID) and (p.level or 0) > 0 then
				team[#team + 1] = string.format("%s Lv.%d", pokemonName(p.pokemonID), p.level)
				if (p.curHP or 0) > 0 then left = left + 1 end
			end
		end
		return table.concat(team, "; "), left
	end

	local function updateFight(enemy, lead, place)
		fight = fight or { Second = playtime() } -- the tracker was started in the middle of a battle
		if not fight.Foe then
			fight.Foe, fight.Place, fight.HPBefore = foe, place, lead.curHP
			fight.FoeTeam = foeTeam()
		end
		fight.Turns, fight.Clock = Battle.turnCount + 1, gameClock()
		fight.enemy = enemy
	end

	-- What only matters at the end: how close it was
	local function lastMoments()
		if fight then
			run.Turns = fight.Turns
			-- "Retry the battle" can come before this battle is written down
			fight.HPAfter = (TrackerAPI.getPlayerPokemon(1) or {}).curHP
			fight.KOs = Memory.readbyte(GameSettings.gBattleResults + 1)
			local enemy = fight.enemy
			local maxHP = enemy and enemy.stats and enemy.stats.hp or 0
			if maxHP > 0 then run.FoeHP = math.ceil(100 * (enemy.curHP or 0) / maxHP) end
			local _, left = foeTeam()
			run.FoeLeft = left
		end
		if faint then run.Cause, run.CauseHow = faint.Cause, faint.CauseHow end
		lostFrames = 0
	end

	-- The game keeps these itself, so they are right even if the tracker was off for a while
	local function updateCounters()
		local stats = Constants.GAME_STATS
		run.Steps = Utils.getGameStat(stats.STEPS)
		run.Healed = Utils.getGameStat(stats.USED_POKECENTER) + Utils.getGameStat(stats.RESTED_AT_HOME)
		run.WildBattles = Utils.getGameStat(stats.WILD_BATTLES)
		run.TrainerBattles = Utils.getGameStat(stats.TRAINER_BATTLES)
		run.Caught = Utils.getGameStat(stats.POKEMON_CAPTURES)
		run.Shopped = Utils.getGameStat(stats.SHOPPED)
		local heals = 0
		for _, n in pairs(Program.GameData.Items.HPHeals or {}) do
			if n <= 999 then heals = heals + n end
		end
		run.HealsLeft = heals
	end

	local function updateTime(fighting, place)
		local now = playtime()
		local passed = lastTime and now - lastTime or 0
		lastTime = now
		if passed <= 0 or passed > 5 then return end
		addTo("Places", place, passed)
		if fighting then run.BattleSeconds = (tonumber(run.BattleSeconds) or 0) + passed end
	end

	---------------------------------------- The stats screen ----------------------------------------
	-- The quotes around values make this more than splitting at commas
	local function readCsv(fileName)
		local file = io.open(FileManager.prependDir(fileName), "r")
		if not file then return {} end
		local text = file:read("a"):gsub("^\239\187\191", ""):gsub("\r", "")
		file:close()
		local rows, header = {}, nil
		for line in text:gmatch("[^\n]+") do
			local values, at = {}, 1
			while at <= #line + 1 do
				if line:sub(at, at) == '"' then
					local value, stop = "", at + 1
					while true do
						local quote = line:find('"', stop, true) or #line + 1
						value = value .. line:sub(stop, quote - 1)
						if line:sub(quote + 1, quote + 1) ~= '"' then at = quote + 2 break end
						value, stop = value .. '"', quote + 2
					end
					values[#values + 1] = value
				else
					local comma = line:find(",", at, true) or #line + 1
					values[#values + 1] = line:sub(at, comma - 1)
					at = comma + 1
				end
			end
			if not header then header = values
			else
				local row = {}
				for i, name in ipairs(header) do row[name] = values[i] or "" end
				rows[#rows + 1] = row
			end
		end
		return rows
	end

	local function num(value) return tonumber(value) or 0 end
	local function percent(part, whole) return whole > 0 and string.format("%.0f%%", 100 * part / whole) or "-" end
	local function duration(seconds)
		if seconds < 60 then return string.format("%d s", seconds) end
		if seconds < 3600 then return string.format("%d min", math.floor(seconds / 60)) end
		return string.format("%.1f h", seconds / 3600)
	end
	local function plural(n, word) return string.format("%d %s%s", n, word, n == 1 and "" or "s") end

	-- { name = count } to a list, most first
	local function ranked(counts)
		local list = {}
		for name, n in pairs(counts) do list[#list + 1] = { name = name, n = n } end
		table.sort(list, function(a, b) if a.n ~= b.n then return a.n > b.n end return a.name < b.name end)
		return list
	end

	-- How far a run got (8 badges, the Elite Four, winning) and to whom it was lost.
	local function study(row)
		local r = { row = row, far = row.Result == "Won" and 13 or num(row.Badges) + num(row.EliteFour) }
		r.seconds = num(row.Seconds) > 0 and num(row.Seconds) or num(row.Minutes) * 60
		r.place = (row.Stage or "") ~= "" and row.Stage or row.Location or ""
		local who, mon = (row.BeatenBy or ""):match("^(.-): (.*)$")
		local known = who and who:match("^(.-) %(.*%)$")
		r.first = known == "First wild encounter"
		if r.first then r.place = known end
		if row.Result == "Lost" then
			r.lostAt = known and known:gsub("^Rival %d+$", "Rival") or r.place
			r.lostTo = known and not r.first and known .. "'s " .. mon or mon
		end
		r.splits = {}
		for _, item in ipairs(readList(row.Splits)) do r.splits[item.name] = item.n end
		return r
	end

	-- This profile's runs, oldest first, with the current one if it has ended
	local function loadRuns()
		local runs, name = {}, toUtf8(profileName())
		for _, row in ipairs(readCsv("Run History.csv")) do
			if row.Profile == name and row.Pokemon ~= "" then runs[#runs + 1] = study(row) end
		end
		if tracking and over then runs[#runs + 1] = study(run) end
		return runs
	end

	-- Every page is a list of lines: text on the left, a value on the right, and for some a bar behind it
	local function overviewPage(runs)
		local seconds, badge, dry, longest, calls = 0, 0, 0, 0, 0
		local timed, fighting, beforeBadge = 0, 0, 0
		local best = runs[1]
		for _, r in ipairs(runs) do
			seconds = seconds + r.seconds
			if r.far >= 1 then badge, dry = badge + 1, 0 else dry = dry + 1 end
			longest = math.max(longest, dry)
			calls = calls + num(r.row.CloseCalls)
			if r.far > best.far or (r.far == best.far and num(r.row.Trainers) > num(best.row.Trainers)) then best = r end
			-- Older runs, and runs that were already going, don't have these times
			if r.splits["Pokemon"] and (r.far == 0 or r.splits["Badge 1"]) then
				timed, fighting = timed + r.seconds, fighting + num(r.row.BattleSeconds)
				beforeBadge = beforeBadge + (r.splits["Badge 1"] or r.seconds)
			end
		end
		return {
			{ "Runs", #runs }, { "Time played", duration(seconds) }, { "Per run", duration(seconds / #runs) },
			{ "Best run", string.format("#%s, %s", best.row.Run, best.far == 13 and "won" or plural(num(best.row.Badges), "badge")) },
			{ "Got a badge", string.format("%d (%s)", badge, percent(badge, #runs)) },
			{ "Runs since a badge", dry }, { "Longest without one", longest },
			{ "Time before badge 1", percent(beforeBadge, timed) }, { "Time in battles", percent(fighting, timed) },
			{ "Won with 10% HP or less", calls },
		}
	end

	local function milestonesPage(runs)
		local frlg = GameSettings.game == 3
		local leaders = frlg and { "Brock", "Misty", "Lt. Surge", "Erika", "Koga", "Sabrina", "Blaine", "Giovanni" }
			or { "Roxanne", "Brawly", "Wattson", "Flannery", "Norman", "Winona", "Tate & Liza", GameSettings.game == 2 and "Juan" or "Wallace" }
		local lines = { { "Lost before the rival", 0 }, { "Beat the first rival", 0 } }
		for i, name in ipairs(leaders) do lines[i + 2] = { string.format("Badge %d (%s)", i, name), 0 } end
		lines[11] = { "Champion", 0 }
		local first = 0
		for _, r in ipairs(runs) do
			local at = r.far == 13 and 11 or r.far > 0 and math.min(r.far, 8) + 2 or num(r.row.Trainers) > 0 and 2 or 1
			if at == 1 and r.first then first = first + 1 else lines[at][2] = lines[at][2] + 1 end
		end
		if not frlg then table.insert(lines, 1, { "First wild encounter", first }) end
		for _, line in ipairs(lines) do line.bar = line[2] / #runs end
		return lines
	end

	local function countedPage(counts, none)
		local lines, list = {}, ranked(counts)
		for i = 1, math.min(#list, 12) do lines[i] = { list[i].name, list[i].n, bar = list[i].n / list[1].n } end
		return #lines > 0 and lines or { { none } }
	end

	local function lostToPage(runs)
		local counts = {}
		for _, r in ipairs(runs) do
			if (r.lostAt or "") ~= "" then counts[r.lostAt] = (counts[r.lostAt] or 0) + 1 end
		end
		return countedPage(counts, "No lost runs yet.")
	end

	local function causePage(runs)
		local counts, known, crits, super = {}, 0, 0, 0
		for _, r in ipairs(runs) do
			local cause = r.row.Cause or ""
			if cause ~= "" then
				counts[cause], known = (counts[cause] or 0) + 1, known + 1
				if (r.row.CauseHow or ""):find("Critical hit", 1, true) then crits = crits + 1 end
				if (r.row.CauseHow or ""):find("Super effective", 1, true) then super = super + 1 end
			end
		end
		local lines = countedPage(counts, "Saved from now on.")
		if known > 0 then
			while #lines > 10 do table.remove(lines) end
			table.insert(lines, 1, { "By a critical hit", percent(crits, known) })
			table.insert(lines, 2, { "By a super effective hit", percent(super, known) })
		end
		return lines
	end

	local function placesPage(runs)
		local counts, total = {}, 0
		for _, r in ipairs(runs) do
			for _, item in ipairs(readList(r.row.Places)) do counts[item.name], total = (counts[item.name] or 0) + item.n, total + item.n end
		end
		local lines = countedPage(counts, "Saved from now on.")
		for _, line in ipairs(lines) do
			if line[2] then line[2] = percent(line[2], total) end
		end
		return lines
	end

	local function describe(lines, r)
		local row = r.row
		lines[#lines + 1] = { string.format("#%s  %s Lv.%s", row.Run, row.Pokemon, row.Level), duration(r.seconds), head = true }
		lines[#lines + 1] = { string.format("%s, %s", r.far == 13 and "Won" or plural(num(row.Badges), "badge"), plural(num(row.Trainers), "trainer")) }
		if row.Result == "Lost" then lines[#lines + 1] = { string.format("Lost to %s", r.lostTo or "?") } else lines[#lines + 1] = { row.Result } end
	end
	local function bestPage(runs)
		local sorted, lines = {}, {}
		for i, r in ipairs(runs) do sorted[i] = r; r.order = i end
		table.sort(sorted, function(a, b)
			if a.far ~= b.far then return a.far > b.far end
			if num(a.row.Trainers) ~= num(b.row.Trainers) then return num(a.row.Trainers) > num(b.row.Trainers) end
			if num(a.row.Level) ~= num(b.row.Level) then return num(a.row.Level) > num(b.row.Level) end
			return a.order < b.order
		end)
		for i = 1, math.min(#sorted, 4) do describe(lines, sorted[i]) end
		return lines
	end
	local function lastPage(runs)
		local lines = {}
		for i = #runs, math.max(#runs - 3, 1), -1 do describe(lines, runs[i]) end
		return lines
	end

	local function currentPage()
		if not tracking or not run.Pokemon or run.Pokemon == "" then return { { "No Pokemon yet." } } end
		local lines = { { string.format("#%s  %s Lv.%s", Main.currentSeed, run.Pokemon, run.Level), duration(playtime()), head = true } }
		if over and (run.Cause or "") ~= "" then lines[2] = { "Lost to " .. run.Cause } end
		lines[#lines + 1] = { "Time in battles", percent(num(run.BattleSeconds), playtime()) }
		lines[#lines + 1] = { "Knocked out", num(run.KOs) }
		lines[#lines + 1] = { "Won with 10% HP or less", num(run.CloseCalls) }
		local moves = {}
		for _, item in ipairs(readList(run.MovesUsed)) do moves[item.name] = item.n end
		for i, item in ipairs(ranked(moves)) do
			if i <= 3 then lines[#lines + 1] = { "Used " .. item.name, item.n .. "x" } end
		end
		local splits = readList(run.Splits)
		for i = math.max(#splits - (11 - #lines), 1), #splits do lines[#lines + 1] = { splits[i].name .. " at", duration(splits[i].n) } end
		return lines
	end

	local PAGES = {
		{ "Overview", overviewPage }, { "How far you got", milestonesPage }, { "Lost most to (or at)", lostToPage }, { "What finished you", causePage },
		{ "Where your time goes", placesPage }, { "Best runs", bestPage }, { "Last runs", lastPage }, { "This run", currentPage, always = true },
	}
	local screen = { page = 1, lines = {} }
	local LEFT, TOP = Constants.SCREEN.WIDTH + Constants.SCREEN.MARGIN, Constants.SCREEN.MARGIN
	local WIDTH = Constants.SCREEN.RIGHT_GAP - Constants.SCREEN.MARGIN * 2

	local function showPage(page)
		screen.page = (page - 1) % #PAGES + 1
		local build = PAGES[screen.page]
		if #screen.runs == 0 and not build.always then screen.lines = { { "No finished runs yet." }, { "New Run adds the one you played." } }
		else screen.lines = build[2](screen.runs) end
	end
	local function openScreen()
		if Program.currentScreen ~= screen then screen.previous = Program.currentScreen end
		screen.runs = loadRuns()
		showPage(screen.page)
		Program.changeScreenView(screen)
	end
	self.configureOptions = openScreen -- the Options button on the extension's own page

	local function turnPage(by) showPage(screen.page + by) Program.redraw(true) end
	screen.Pager = { nextPage = function() turnPage(1) end, prevPage = function() turnPage(-1) end }
	screen.Buttons = {
		Previous = { type = Constants.ButtonTypes.PIXELIMAGE, image = Constants.PixelImages.LEFT_ARROW, textColor = "Lower box text",
			box = { LEFT + 40, TOP + 137, 10, 10 }, onClick = function() turnPage(-1) end },
		Next = { type = Constants.ButtonTypes.PIXELIMAGE, image = Constants.PixelImages.RIGHT_ARROW, textColor = "Lower box text",
			box = { LEFT + 86, TOP + 137, 10, 10 }, onClick = function() turnPage(1) end },
		Back = Drawing.createUIElementBackButton(function() Program.changeScreenView(screen.previous or TrackerScreen) end, "Lower box text"),
	}
	function screen.checkInput(xmouse, ymouse) Input.checkButtonsClicked(xmouse, ymouse, screen.Buttons) end

	-- A quarter of the way from the background to the text: visible in every theme, and the text on top stays readable
	local function mix(back, front)
		local color = 0xFF000000
		for shift = 0, 16, 8 do
			local b, f = Utils.getbits(back, shift, 8), Utils.getbits(front, shift, 8)
			color = color + math.floor(b + (f - b) / 4) * 2 ^ shift
		end
		return math.floor(color)
	end

	function screen.drawScreen()
		Drawing.drawBackgroundAndMargins()
		local fill, border = Theme.COLORS["Lower box background"], Theme.COLORS["Lower box border"]
		local color, headColor, shadow = Theme.COLORS["Lower box text"], Theme.COLORS["Intermediate text"], Utils.calcShadowColor(fill)
		local barColor = mix(fill, color)
		gui.defaultTextBackground(fill)
		Drawing.drawText(LEFT, TOP - 2, Utils.toUpperUTF8(PAGES[screen.page][1]), Theme.COLORS["Header text"], Utils.calcShadowColor(Theme.COLORS["Main background"]))
		gui.drawRectangle(LEFT, TOP + 10, WIDTH, Constants.SCREEN.HEIGHT - TOP * 2 - 10, border, fill)
		for i, line in ipairs(screen.lines) do
			local y, value = TOP + 2 + i * 10, tostring(line[2] or "")
			local valueWidth = Utils.calcWordPixelLength(value)
			if (line.bar or 0) > 0 then
				gui.drawRectangle(LEFT + 2, y + 1, math.max(math.floor((WIDTH - 4) * line.bar), 1), 8, barColor, barColor)
			end
			Drawing.drawText(LEFT + 3, y, Utils.shortenText(tostring(line[1]), WIDTH - 12 - valueWidth, true), line.head and headColor or color, shadow)
			Drawing.drawText(LEFT + WIDTH - 5 - valueWidth, y, value, line.head and headColor or color, shadow)
		end
		local pageText = string.format("%d / %d", screen.page, #PAGES)
		Drawing.drawText(LEFT + 68 - math.floor(Utils.calcWordPixelLength(pageText) / 2), TOP + 136, pageText, color, shadow)
		for _, button in pairs(screen.Buttons) do Drawing.drawButton(button, shadow) end
	end

	local BARS = { -- 10x10
		{0,0,0,0,0,0,0,1,1,1}, {0,0,0,0,0,0,0,1,1,1}, {0,0,0,0,0,0,0,1,1,1}, {0,0,0,1,1,1,0,1,1,1}, {0,0,0,1,1,1,0,1,1,1},
		{0,0,0,1,1,1,0,1,1,1}, {1,1,0,1,1,1,0,1,1,1}, {1,1,0,1,1,1,0,1,1,1}, {1,1,0,1,1,1,0,1,1,1}, {1,1,0,1,1,1,0,1,1,1},
	}
	-- "Run stats" in the tracker's main menu, and next to "Grade my notes" on the game over screen
	local function arrangeMenu()
		local x, y, right = LEFT + 4, TOP + 13, false
		local rows = math.ceil(#Utils.getSortedList(NavigationMenu.Buttons) / 2)
		local step = rows > 5 and 20 or 22 -- a sixth row only fits with less space in between
		if rows <= 5 then y = TOP + 18 end
		for _, button in ipairs(Utils.getSortedList(NavigationMenu.Buttons)) do
			button.box = { right and x + 69 or x, y, 63, 16 }
			if right then y = y + step end
			right = not right
		end
	end
	local function addButtons()
		if not Main.IsOnBizhawk() then return end
		NavigationMenu.Buttons.RunStats = { type = Constants.ButtonTypes.ICON_BORDER, index = 11, image = BARS, getText = function() return "Run stats" end,
			textColor = NavigationMenu.Colors.text, boxColors = { NavigationMenu.Colors.border, NavigationMenu.Colors.boxFill },
			isVisible = function() return not NavigationMenu.showCredits end, onClick = openScreen }
		arrangeMenu()
		local grade = GameOverScreen.Buttons.NotesGrade
		grade.box[3] = 80
		GameOverScreen.Buttons.RunStats = { type = Constants.ButtonTypes.FULL_BORDER, textColor = "Lower box text",
			draw = function(button, shadow) Drawing.drawText(button.box[1] + 4, button.box[2] + 2, "Stats", Theme.COLORS[button.textColor], shadow) end,
			boxColors = { "Lower box border", "Lower box background" }, box = { grade.box[1] + 84, grade.box[2], 28, 16 }, onClick = openScreen }
	end
	local function removeButtons()
		if not NavigationMenu.Buttons.RunStats then return end
		NavigationMenu.Buttons.RunStats, GameOverScreen.Buttons.RunStats = nil, nil
		GameOverScreen.Buttons.NotesGrade.box[3] = 112
		arrangeMenu()
		if Program.currentScreen == screen then Program.changeScreenView(TrackerScreen) end
	end

	-- For the tracker's "Check for Updates"; the tracker itself then downloads the main branch
	function self.checkForUpdates()
		local isOlder = function(current, latest) return Utils.isNewerVersion(latest, current) end
		local api = "https://api.github.com/repos/" .. self.github .. "/releases/latest"
		return Utils.checkForVersionUpdate(api, self.version, '"tag_name":%s*"v?(%d+%.%d+)"', isOlder), self.url .. "/releases/latest"
	end

	function self.startup()
		local rom = (GameSettings.getRomName() or ""):gsub("_", " ")
		tracking = rom == (profileName() .. " " .. FileManager.PostFixes.AUTORANDOMIZED):gsub("_", " ")
		runId = findRunId()
		run = loadCurrentRun()
		if run.Run then loadCheckpoints() end
		over = run.Result == "Lost" or run.Result == "Won"
		addButtons()
		-- Kept on Main, because the tracker loads this file again for every new game
		Main.RunHistoryOriginal = Main.RunHistoryOriginal or Main.GenerateNextRom
		Main.GenerateNextRom = function()
			local nextRom = Main.RunHistoryOriginal()
			if nextRom then
				local ok, err = pcall(addToHistory)
				if not ok then print("> Run History: " .. tostring(err)) end
			end
			return nextRom
		end
	end

	function self.unload()
		if Main.RunHistoryOriginal then Main.GenerateNextRom = Main.RunHistoryOriginal end
		removeButtons()
	end

	-- Twice a second
	function self.afterProgramDataUpdate()
		if not tracking or not Program.isValidMapLocation() then return end
		local lead = TrackerAPI.getPlayerPokemon(1)
		if not lead or not PokemonData.isValid(lead.pokemonID) or (lead.level or 0) == 0 then return end

		local fighting = Battle.inActiveBattle()
		local status = GameOverScreen.status
		-- The tracker saves its play time every few minutes, so after a crash it starts a little too low
		if updates == 0 and (tonumber(run.Seconds) or 0) > playtime() then extraTime = extraTime + tonumber(run.Seconds) - playtime() end
		if over then
			-- Only a new battle after "continue" or "retry", or an earlier save, means the run really goes on
			local goesOn = fighting or gameClock() < (tonumber(run.Clock) or 0)
			if run.Result == "Won" or status ~= GameOverScreen.Statuses.STILL_PLAYING or not goesOn or hasLost() then return end
			over, run.Result, run.BeatenBy, run.Stage = false, nil, nil, nil
			run.Cause, run.CauseHow, run.Turns, run.FoeHP, run.FoeLeft = nil, nil, nil, nil, nil
		end

		local place = RouteData.getRouteOrAreaName(TrackerAPI.getMapId()) or ""
		if not run.Pokemon or run.Pokemon == "" then
			reached("Pokemon")
			run.Started, run.Starter = os.date("%Y-%m-%d %H:%M"), pokemonName(lead.pokemonID)
		end
		if fighting then
			local enemy = TrackerAPI.getEnemyPokemon()
			if enemy and PokemonData.isValid(enemy.pokemonID) then
				local who = "Wild"
				stage = nil
				if Battle.isWildEncounter then
					-- The game marks the Lv.2 one you save Birch from (Ruby, Sapphire, Emerald) with BATTLE_TYPE_FIRST_BATTLE (1 << 4)
					if Utils.getbits(Memory.readdword(GameSettings.gBattleTypeFlags), 4, 1) == 1 then who = "First wild encounter (Wild)" end
				else
					local trainer = TrackerAPI.getTrainerGameData() or {}
					local trainerId = TrackerAPI.getOpponentTrainerId()
					stage = stageOf(trainerId)
					who = ((trainer.trainerClass or "") .. " " .. (trainer.trainerName or "")):match("^%s*(.-)%s*$")
					local known = knownAs(trainerId)
					if known then who = string.format("%s (%s)", known, who) end
				end
				foe = string.format("%s: %s Lv.%d", who, pokemonName(enemy.pokemonID), enemy.level or 0)
				updateFight(enemy, lead, place)
			end
		end

		run.Profile, run.Run, run.RunId = profileName(), Main.currentSeed, runId
		run.Pokemon, run.Level = pokemonName(lead.pokemonID), lead.level
		-- Every Pokemon that was in front: evolutions, or a switch to another one
		if not ("; " .. (run.Forms or "") .. "; "):find("; " .. run.Pokemon .. "; ", 1, true) then
			run.Forms = (run.Forms or "") == "" and run.Pokemon or (run.Forms .. "; " .. run.Pokemon)
		end
		local species = PokemonData.Pokemon[lead.pokemonID]
		run.BST, run.Types = species.bst, species.types[1]
		if (species.types[2] or "") ~= "" and species.types[2] ~= species.types[1] then run.Types = run.Types .. "; " .. species.types[2] end
		local ability = AbilityData.Abilities[PokemonData.getAbilityId(lead.pokemonID, lead.abilityNum)]
		run.Ability = ability and ability.name or ""
		run.Item = (lead.heldItem or 0) > 0 and TrackerAPI.getItemName(lead.heldItem) or ""
		run.Ball = ({ "Left", "Middle", "Right" })[Utils.getStarterMonChoice()]
		updateProgress()
		local stats, moves = lead.stats or {}, {}
		run.HP, run.Atk, run.Def, run.SpA, run.SpD, run.Spe = stats.hp, stats.atk, stats.def, stats.spa, stats.spd, stats.spe
		for _, m in ipairs(lead.moves or {}) do
			if MoveData.isValid(m.id) then moves[#moves + 1] = MoveData.Moves[m.id].name end
		end
		run.Moves = table.concat(moves, "; ")
		run.Location = place
		addDungeon(TrackerAPI.getMapId())
		updateTime(fighting, place)
		run.Seconds, run.Minutes = playtime(), math.floor(playtime() / 60)
		local team = {}
		for i = 2, 6 do
			local p = (Program.GameData.PlayerTeam or {})[i]
			if p and p.isEgg ~= 1 and PokemonData.isValid(p.pokemonID) then
				team[#team + 1] = string.format("%s Lv.%d", pokemonName(p.pokemonID), p.level or 0)
			end
		end
		run.Team = table.concat(team, "; ")

		if status == GameOverScreen.Statuses.LOST or (fighting and hasLost()) then
			over, run.Result, run.BeatenBy, run.Stage = true, "Lost", foe, stage
			lastMoments()
		elseif status == GameOverScreen.Statuses.WON then
			over, run.Result = true, "Won"
		end
		-- Counting trainers reads a lot of memory: every 5 seconds is plenty
		if updates % 10 == 0 or over then
			local before = tonumber(run.Trainers)
			run.Trainers = trainersBeaten()
			if before == 0 and run.Trainers > 0 then reached("First trainer") end
			updateCounters()
		end
		updates = updates + 1

		local key = table.concat({ run.Pokemon, run.Level, run.SaveId or "", run.Badges or 0, run.EliteFour or 0, run.Trainers or 0, run.HP or 0, run.Atk or 0, run.SpA or 0, run.Spe or 0, run.Moves, run.Location, run.Team, run.Result or "",
			run.Cause or "", run.KOs or 0, math.floor(playtime() / 30) }, "|")
		if key ~= savedKey then saveCurrentRun(); savedKey = key end
	end

	return self
end
return RunHistory
