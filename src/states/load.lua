-- custom-dice-mod for Dice Have No Eyes.
local supported_build = "2026.11.27-76d72f4"
local entry_path = "src/states/load.lua"

local function uint_le(bytes, offset, length)
	local value = 0
	for i = offset + length - 1, offset, -1 do
		value = value * 256 + bytes:byte(i)
	end
	return value
end

-- Read the original loading state from the fused game ZIP, past the save overlay.
local function read_zip_entry(file)
	local size = assert(file:seek("end"))
	local tail_start = math.max(0, size - 65557)
	assert(file:seek("set", tail_start))
	local tail = assert(file:read("*a"))
	local eocd
	for i = #tail - 21, 1, -1 do
		if tail:sub(i, i + 3) == "PK\5\6" and uint_le(tail, i + 20, 2) == #tail - i - 21 then
			eocd = i
			break
		end
	end
	assert(eocd, "installed game ZIP directory is missing")

	local directory_size = uint_le(tail, eocd + 12, 4)
	local directory_start = tail_start + eocd - 1 - directory_size
	local archive_start = directory_start - uint_le(tail, eocd + 16, 4)
	assert(file:seek("set", directory_start))
	local directory = assert(file:read(directory_size))
	local position = 1
	while position + 45 <= #directory do
		assert(directory:sub(position, position + 3) == "PK\1\2", "invalid game ZIP directory entry")
		local name_length = uint_le(directory, position + 28, 2)
		local extra_length = uint_le(directory, position + 30, 2)
		local comment_length = uint_le(directory, position + 32, 2)
		local name_start = position + 46
		if directory:sub(name_start, name_start + name_length - 1) == entry_path then
			local offset = uint_le(directory, position + 42, 4)
			local compressed_size = uint_le(directory, position + 20, 4)
			local method = uint_le(directory, position + 10, 2)
			assert(file:seek("set", archive_start + offset))
			local header = assert(file:read(30))
			assert(header:sub(1, 4) == "PK\3\4", "invalid game ZIP entry")
			assert(file:seek("cur", uint_le(header, 27, 2) + uint_le(header, 29, 2)))
			local content = assert(file:read(compressed_size))
			if method == 0 then return content end
			assert(method == 8, "unsupported compression in game ZIP entry")
			return love.data.decompress("string", "deflate", content)
		end
		position = name_start + name_length + extra_length + comment_length
	end
	error("missing game file: " .. entry_path)
end

local function original_entry()
	local source = love.filesystem.getSource()
	local file = io.open(source .. "/" .. entry_path, "rb")
	if file then
		local content = file:read("*a")
		file:close()
		return content
	end

	file = assert(io.open(source, "rb"))
	local ok, result = pcall(read_zip_entry, file)
	file:close()
	assert(ok, result)
	return result
end

local function replace(source, marker, replacement)
	local first, last = source:find(marker, 1, true)
	assert(first and not source:find(marker, last + 1, true), "game source structure changed: " .. marker)
	return source:sub(1, first - 1) .. replacement .. source:sub(last + 1)
end

local function patch_dice(source)
	-- The eighth body frame stands in for physical faces 9 and 10. Keep the
	-- original roll frames and change the effect applied to that colour key.
	source = replace(source, "uniform vec4 colour_out1[SIDE_MAX];\nuniform vec4 colour_out2[SIDE_MAX];\nuniform int pattern_out[SIDE_MAX];", [[
uniform vec4 colour_out1[10];
uniform vec4 colour_out2[10];
uniform int pattern_out[10];
uniform int extra_face;]])
	source = replace(source, "if (tex_c == colour_key[i]) {", [[if (tex_c == colour_key[i]) {
				int effect = (i == SIDE_MAX - 1 && extra_face >= SIDE_MAX) ? extra_face : i;]])
	source = replace(source, "pattern_out[i]", "pattern_out[effect]")
	source = replace(source, "mix(colour_out1[i], colour_out2[i], p)", "mix(colour_out1[effect], colour_out2[effect], p)")

	local constructor = "return function(k, args)\n\tlocal e = k:entity()"
	source = replace(source, constructor, [[
local function numbered_pips()
	if not assets.pips_d10 then
		local width, height = assets.pips_d8:getDimensions()
		local cell_width, cell_height = width / 8, height / 11
		local canvas = lg.newCanvas(cell_width * 10, height)
		local font = lg.newFont(19)
		canvas:setFilter("nearest", "nearest")
		lg.push("all")
		lg.setCanvas(canvas)
		lg.origin()
		lg.setShader()
		lg.clear(0, 0, 0, 0)
		lg.setFont(font)
		lg.setColor(0, 0, 0, 1)
		for value = 1, 10 do
			local label = tostring(value)
			local x = (value - 1) * cell_width + math.floor((cell_width - font:getWidth(label)) / 2)
			for row = 0, 10 do
				local y = row * cell_height + math.floor((cell_height - font:getHeight()) / 2)
				lg.print(label, x, y)
			end
		end
		lg.pop()
		assets.pips_d10 = canvas
	end
	return assets.pips_d10
end

]] .. constructor .. [[

	local is_d10 = args.side_values and #args.side_values == 10
	local pip_count = is_d10 and 10 or 8
	local pip_texture = is_d10 and numbered_pips() or pips_img
	local pip_layout = is_d10 and vec2(10, 11) or pips_layout]])
	source = replace(source, "for i = 1, 8 do --(default values in)", "for i = 1, pip_count do --(default values in)")
	source = replace(source, "local lookups = side_effects:map(function(v)", [[local graphics_effects = side_effects:copy()
	for i = #graphics_effects + 1, 10 do
		graphics_effects[i] = "none"
	end
	local lookups = graphics_effects:map(function(v)]])
	source = replace(source, "#side_colour1_uniform, 8,", "#side_colour1_uniform, 10,")
	source = replace(source, "#side_colour2_uniform, 8,", "#side_colour2_uniform, 10,")
	source = replace(source, "#side_pattern_uniform, 8,", "#side_pattern_uniform, 10,")
	source = replace(source, "pattern_out = side_pattern_uniform,", "pattern_out = side_pattern_uniform,\n\t\t\textra_face = 0,")
	source = replace(source, "texture = pips_img,\n\t\tlayout = pips_layout,", "texture = pip_texture,\n\t\tlayout = pip_layout,")
	source = replace(source, "texture = assets.pips_reflection,\n\t\t\tlayout = pips_layout,", [[texture = is_d10 and pip_texture or assets.pips_reflection,
			layout = pip_layout,]])
	source = replace(source, 'for i = 1, 8 do\n\t\tlocal name = "pip_"..i', 'for i = 1, pip_count do\n\t\tlocal name = "pip_"..i')
	source = replace(source, "math.clamp((self:points() or 1) - 1, 0, 7)", "math.clamp((self:points() or 1) - 1, 0, pip_count - 1)")
	source = replace(source, "and self:points() == 1\n\t\t\t\tand face_anim_done()", "and not is_d10\n\t\t\t\tand self:points() == 1\n\t\t\t\tand face_anim_done()")
	source = replace(source, 'e.pips_animation:set("pip_" .. math.clamp(self:points(), 1, 8), true)', [[
if is_d10 then
					self.sprite.uniforms.extra_face = self:side() - 1
					e.reflection.uniforms.extra_face = self:side() - 1
				end
				e.pips_animation:set("pip_" .. math.clamp(self:points(), 1, pip_count), true)]])
	return replace(source, 'self.pips.visible = d.side_frames == "default"', [[self.pips.visible = d.side_frames == "default"
				and (not is_d10 or d:points() ~= nil)]])
end

local function patch_d8(source)
	source = replace(source, [[e.pips_sprite.texture = assets.pips_d8
	if e.pips_reflection then
		e.pips_reflection.texture = assets.pips_d8
	end]], [[local is_d10 = #e.dice.side_values == 10
	if not is_d10 then
		e.pips_sprite.texture = assets.pips_d8
		if e.pips_reflection then
			e.pips_reflection.texture = assets.pips_d8
		end
	end]])
	source = replace(source, "s.uniforms.colour_out1[i] = dice_colours.light_navy", [[local plain = is_d10 and dice_colours.light_cyan or dice_colours.light_navy
			s.uniforms.colour_out1[i] = plain]])
	return replace(source, "s.uniforms.colour_out2[i] = dice_colours.light_navy", "s.uniforms.colour_out2[i] = plain")
end

local function patch_peek(source)
	source = replace(source, "if #peeked.side_values > 6 then\n\t\t\t\toffsets = self.visual_offsets_8\n\t\t\tend", [[
if #peeked.side_values > 6 then
				offsets = self.visual_offsets_8
			end
			local is_d10 = #peeked.side_values == 10
			if is_d10 and not self._gfx.pips_d10 then
				local texture = assets.pips_d10
				self._gfx.pips_d10 = {
					img = texture,
					framesize = vec2(texture:getDimensions()):vdivi(vec2(10, 11)),
					q = lg.newQuad(0, 0, 0, 0, texture),
					y_frame = 6,
				}
				self.visual_offsets_10 = {}
				for i = 0, 9 do
					self.visual_offsets_10[i + 1] = vec2(i % 5 - 2, math.floor(i / 5))
				end
			end
			if is_d10 then offsets = self.visual_offsets_10 end]])
	source = replace(source, "and (side - 1) --(face art is colour-keyed per side)", "and (is_d10 and math.min(side - 1, 7) or side - 1)")
	source = replace(source, "local temp_pip = peeked.sprite.uniforms.pip_colour", [[local temp_pip = peeked.sprite.uniforms.pip_colour
				local temp_extra_face = peeked.sprite.uniforms.extra_face
				if is_d10 then peeked.sprite.uniforms.extra_face = side - 1 end]])
	source = replace(source, "peeked.sprite.uniforms.pip_colour = temp_pip", [[peeked.sprite.uniforms.pip_colour = temp_pip
				peeked.sprite.uniforms.extra_face = temp_extra_face]])
	return replace(source, "if gfx_cfg == self._gfx.dice then", [[if is_d10 then
					pips_cfg, pip_col = self._gfx.pips_d10, math.clamp(side_value, 1, 10) - 1
				elseif gfx_cfg == self._gfx.dice then]])
end

local function patch_shop(source)
	source = replace(source, "local function fudge_price(raw)", [[
-- One d10 in every prototype assortment. Keep the rare vanilla d8 slot.
		for i, option in ipairs(dice_options) do
			if not option.d8 then
				dice_options[i] = {
					side_values = {1, 2, 3, 4, 5, 6, 7, 8, 9, 10},
					side_effects = {"bust"},
					add_effects = {},
				}
				break
			end
		end

		local function fudge_price(raw)]])
	source = replace(source, "local count = v.d8 and 8 or 6", "local count = v.side_values and #v.side_values or (v.d8 and 8 or 6)")
	source = replace(source, "(v.d8 and tweaks.d8_shop_price_bonus or 0)", "(count > 6 and tweaks.d8_shop_price_bonus or 0)")
	source = replace(source, "local is_d8 = args.d8 or args.ref and #args.ref.dice.side_values == 8", [[
local values = args.ref and args.ref.dice.side_values or args.side_values
			local is_d10 = values and #values == 10
			local is_d8 = args.d8 or is_d10 or (args.ref and #values == 8)]])
	source = replace(source, "side_values = (not args.ref and args.side_values and table.copy(args.side_values)) or nil,", "side_values = values and (not args.ref or is_d10) and table.copy(values) or nil,")
	return replace(source, "label = s,\n", 'label = self.dice and #self.dice.config.side_values == 10 and "d10" or s,\n')
end

local function patch_game(source)
	source = replace(source, 'local d = require(args.d8 and "src.entities.dice_d8" or "src.entities.dice")(self.k, {', [[
local octahedral_art = args.d8 or (args.side_values and #args.side_values == 10)
		local d = require(octahedral_art and "src.entities.dice_d8" or "src.entities.dice")(self.k, {]])
	return replace(source, "local p = v.dice and v.dice:points()\n\t\t\tif p and r[p] then", [[
local p = v.dice and v.dice:points()
			if p and p <= 10 then
				for face = #r + 1, p do r[face] = 0 end
			end
			if p and r[p] then]])
end

local function patch_gameover(source)
	return replace(source, "side_effects = table.copy(v.dice.side_effects),", [[side_effects = table.copy(v.dice.side_effects),
			side_values = #v.dice.side_values == 10 and table.copy(v.dice.side_values) or nil,]])
end

local function patch_dupe_baby(source)
	return replace(source, "d8 = #by.dice.side_values > 6,", [[d8 = #by.dice.side_values > 6,
					side_values = #by.dice.side_values == 10 and by.dice.side_values or nil,]])
end

local function prepare_patches()
	local patches = {
		["src.entities.dice"] = patch_dice,
		["src.entities.dice_d8"] = patch_d8,
		["src.entities.dice_peek"] = patch_peek,
		["src.entities.dupe_baby"] = patch_dupe_baby,
		["src.entities.shop"] = patch_shop,
		["src.states.game"] = patch_game,
		["src.states.gameover"] = patch_gameover,
	}
	local sources, loaders = {}, {}
	for name, patch in pairs(patches) do
		assert(not package.loaded[name] and not package.preload[name], "game module already registered: " .. name)
		local path = name:gsub("%.", "/") .. ".lua"
		local source = patch((assert(love.filesystem.read(path)):gsub("\r\n", "\n")))
		sources[path] = source
		loaders[name] = assert(loadstring(source, "@" .. path))
	end
	return {sources = sources, loaders = loaders}
end

local function enable(patches)
	-- Preload still has priority. Animation Speed can read and patch these
	-- sources further during its synchronous initialization in game_state.
	table.insert(package.loaders, 2, function(name)
		return patches.loaders[name]
	end)
	package.preload["src.game_state"] = function(name)
		package.preload[name] = nil
		local load_state = assert(love.filesystem.load("src/game_state.lua"))
		local read = love.filesystem.read
		love.filesystem.read = function(path, ...)
			local source = patches.sources[path]
			if source then return source, #source end
			return read(path, ...)
		end
		local ok, result = pcall(load_state, name)
		love.filesystem.read = read
		if not ok then error(result, 0) end
		return result
	end
end

local boot = assert(loadstring(original_entry(), "@" .. entry_path))
if BUILD_ID == supported_build then
	local ok, patches = pcall(prepare_patches)
	if ok then
		enable(patches)
		print("custom-dice-mod enabled for " .. BUILD_ID)
	else
		print("custom-dice-mod skipped: " .. tostring(patches))
	end
else
	print("custom-dice-mod uses the original game for build " .. tostring(BUILD_ID))
end
return boot(...)
