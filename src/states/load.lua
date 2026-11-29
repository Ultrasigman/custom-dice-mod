-- custom-dice-mod for Dice Have No Eyes.
-- Mod Name: custom-dice-mod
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

local face_keys = {
	0xfffc0000, 0xff9afc00, 0xff00fcef, 0xffc600fc, 0xfff8fc00,
	0xff0039fc, 0xffff9800, 0xff00b9ff, 0xfffcbcfc, 0xff9a450f,
}

-- The three lighting tones used by the stock d8 shadow atlas.
local face_light = {1, 1, 1, 1}
local face_shade = {169 / 255, 171 / 255, 199 / 255, 1}
local face_shadow = {113 / 255, 113 / 255, 144 / 255, 1}

local function d10_geometry()
	local vertices, faces = {}, {}
	local step = math.pi / 5
	local pole_height = 1.27
	-- This ring height makes each kite planar.
	local ring_height = pole_height * (1 - math.cos(step)) / (1 + math.cos(step))
	for i = 0, 9 do
		local height = i % 2 == 0 and ring_height or -ring_height
		vertices[i + 1] = vec3(math.cos(i * step), math.sin(i * step), height)
	end
	vertices[11], vertices[12] = vec3(0, 0, pole_height), vec3(0, 0, -pole_height)
	for i = 0, 9 do
		local upper = i % 2 == 1
		local pole = upper and 11 or 12
		local corners = {pole, (i - 1) % 10 + 1, i + 1, (i + 1) % 10 + 1}
		local origin = vertices[pole]
		local normal = vertices[corners[2]]:vsub(origin):crossi(vertices[corners[3]]:vsub(origin)):normalisei()
		if normal:dot(origin) < 0 then normal:smuli(-1) end
		-- Opposite faces add up to eleven.
		local number = i < 5 and i + 1 or 15 - i
		faces[number] = {corners = corners, normal = normal, azimuth = i * step, upper = upper}
	end
	return vertices, faces
end

local function project_d10(vertices, faces, yaw, pitch, roll, scale, centre, front_face)
	local horizontal = vec3(math.cos(yaw), math.sin(yaw), 0)
	local view = vec3(horizontal.x * math.cos(pitch), horizontal.y * math.cos(pitch), math.sin(pitch))
	local right = vec3(-horizontal.y, horizontal.x, 0)
	local up = view:copy():crossi(right)
	local screen_right = right:smul(math.cos(roll)):fmai(up, math.sin(roll))
	local screen_up = up:smul(math.cos(roll)):fmai(right, -math.sin(roll))
	local light = view:smul(0.60):fmai(screen_right, -0.45):fmai(screen_up, 0.65):normalisei()

	local points, visible, edges = {}, {}, {}
	for i, vertex in ipairs(vertices) do
		points[i] = vec2(centre + vertex:dot(screen_right) * scale, centre - vertex:dot(screen_up) * scale)
	end
	for number, face in ipairs(faces) do
		if face.normal:dot(view) > 0.0001 then
			local polygon = {}
			for i, a in ipairs(face.corners) do
				local b = face.corners[i % #face.corners + 1]
				local key = math.min(a, b) * #vertices + math.max(a, b)
				local edge = edges[key]
				if edge then
					edge.shared = true
				else
					edges[key] = {points[a], points[b], shared = false}
				end
				polygon[#polygon + 1] = points[a].x
				polygon[#polygon + 1] = points[a].y
			end
			local incidence = face.normal:dot(light)
			local fully_lit = number == front_face or (not front_face and incidence > 0.82)
			local shade = fully_lit and face_light or (incidence > 0.28 and face_shade or face_shadow)
			visible[#visible + 1] = {polygon = polygon, colour = face_keys[number], shade = shade}
		end
	end
	return {faces = visible, edges = edges}
end

local d10_art
local function get_d10_art()
	if d10_art then return d10_art end

	local size = 52
	local scale = 18.9
	local columns, rows = 10, 11
	local vertices, faces = d10_geometry()
	local graphics = love.graphics
	local body = graphics.newCanvas(columns * size, rows * size)
	local shadow = graphics.newCanvas(columns * size, rows * size)
	local pips = graphics.newCanvas(columns * size, rows * size)
	local frames = {}
	local function frame(column, row, yaw, pitch, roll, radius, front_face)
		local projection = project_d10(vertices, faces, yaw, pitch, roll, radius, size / 2, front_face)
		projection.x, projection.y = column * size, row * size
		frames[#frames + 1] = projection
	end

	for number, face in ipairs(faces) do
		local pitch = face.upper and math.rad(31) or math.rad(-31)
		frame(number - 1, 0, face.azimuth, pitch, face.upper and 0 or math.pi, scale, number)
	end
	for i = 0, 14 do
		local phase = i * math.pi * 2 / 15
		frame(i % columns, 7 + math.floor(i / columns), phase, math.rad(28) * math.sin(phase), phase, scale)
	end
	for i = 0, 15 do
		frame(i % 8, 9 + math.floor(i / 8), i * 0.22, math.rad(26), i * 0.21, scale * (0.25 + 0.75 * i / 15))
	end

	graphics.push("all")
	graphics.origin()
	graphics.setScissor()
	graphics.setShader()
	graphics.setLineStyle("rough")
	graphics.setLineWidth(1)
	graphics.setBlendMode("replace", "premultiplied")
	for _, target in ipairs({body, shadow}) do
		local drawing_body = target == body
		target:setFilter("nearest", "nearest")
		graphics.setCanvas(target)
		graphics.clear(0, 0, 0, 0)
		for _, view in ipairs(frames) do
			graphics.origin()
			graphics.translate(view.x, view.y)
			for _, facet in ipairs(view.faces) do
				if drawing_body then
					graphics.setColor(colour.unpack_argb(facet.colour))
				else
					graphics.setColor(facet.shade)
				end
				graphics.polygon("fill", facet.polygon)
			end
			if drawing_body then
				-- Magenta is the silhouette colour key in the game's shader.
				graphics.setColor(1, 0, 1, 1)
				for _, edge in pairs(view.edges) do
					if not edge.shared then
						graphics.line(edge[1].x, edge[1].y, edge[2].x, edge[2].y)
					end
				end
			end
		end
	end

	-- Preview faces show a single kite so a neighbour's effect never appears on it.
	graphics.setCanvas(body)
	local centre = size / 2
	local tile = {centre, centre - 12, centre + 12, centre - 1, centre, centre + 12, centre - 12, centre - 1}
	for i, key in ipairs(face_keys) do
		graphics.origin()
		graphics.translate((i - 1) * size, 6 * size)
		graphics.setColor(colour.unpack_argb(key))
		graphics.polygon("fill", tile)
		graphics.setColor(1, 0, 1, 1)
		graphics.polygon("line", tile)
	end

	graphics.origin()
	graphics.setCanvas(pips)
	graphics.clear(0, 0, 0, 0)
	graphics.setBlendMode("alpha", "alphamultiply")
	pips:setFilter("nearest", "nearest")
	graphics.setColor(0, 0, 0, 1)
	for value = 1, columns do
		local label = tostring(value)
		local font = display:get_font_raw("quicksand_bold", #label > 1 and 15 or 16, "normal", true)
		graphics.setFont(font)
		local x = (value - 1) * size + math.floor((size - font:getWidth(label)) / 2)
		for row = 0, rows - 1 do
			local y = row * size + math.floor((size - font:getHeight()) / 2) + 3
			graphics.print(label, x, y)
		end
	end
	graphics.pop()

	d10_art = {body = body, shadow = shadow, pips = pips, layout = vec2(columns, rows)}
	return d10_art
end

local function patch_dice(source)
	source = replace(source, "#define SIDE_MAX 8", "#define SIDE_MAX 10")
	local colour_key_registration = assert(source:match('dice_shader:send%("colour_key",.-\n%)'))
	local keys = {}
	for i, key in ipairs(face_keys) do
		keys[i] = ("\t{colour.unpack_argb(0x%08x)}"):format(key)
	end
	source = replace(source, colour_key_registration, 'dice_shader:send("colour_key",\n' .. table.concat(keys, ",\n") .. "\n)")

	local constructor = "return function(k, args)\n\tlocal e = k:entity()"
	source = replace(source, constructor, constructor .. [[

	local is_d10 = args.side_values and #args.side_values == 10
	local art = is_d10 and require("src.custom_dice_mod.d10_art")()
	local pip_count = is_d10 and 10 or 8
	local pip_texture = art and art.pips or pips_img
	local pip_layout = art and art.layout or pips_layout]])
	source = replace(source, "for i = 1, 8 do --(default values in)", "for i = 1, pip_count do --(default values in)")
	source = replace(source, "local lookups = side_effects:map(function(v)", [[local graphics_effects = side_effects:copy()
	for i = #graphics_effects + 1, 10 do
		graphics_effects[i] = "none"
	end
	local lookups = graphics_effects:map(function(v)]])
	source = replace(source, "#side_colour1_uniform, 8,", "#side_colour1_uniform, 10,")
	source = replace(source, "#side_colour2_uniform, 8,", "#side_colour2_uniform, 10,")
	source = replace(source, "#side_pattern_uniform, 8,", "#side_pattern_uniform, 10,")
	source = replace(source, "texture = img,\n\t\tlayout = layout,", [[texture = art and art.body or img,
		layout = art and art.layout or layout,]])
	source = replace(source, "shadow = shadow_img,\n\t\t\tgreyscale", "shadow = art and art.shadow or shadow_img,\n\t\t\tgreyscale")
	source = replace(source, 'e.animation:set("spawn")', [[if is_d10 then
		e.animation:add("roll", {generate_frames = {0, 7, 15}, fps = 24, loop = true})
	end
	e.animation:set("spawn")]])
	source = replace(source, "texture = assets.dice_reflection,\n\t\tlayout = layout,", [[texture = art and art.body or assets.dice_reflection,
		layout = art and art.layout or layout,]])
	source = replace(source, "shadow = assets.dice_shadow_reflection,", "shadow = art and art.shadow or assets.dice_shadow_reflection,")
	source = replace(source, "reflection.angle = e.sprite.angle", [[reflection.angle = e.sprite.angle
					if is_d10 then
						reflection.scale.y = -reflection.scale.y
						reflection.angle = -reflection.angle
					end]])
	source = replace(source, "texture = pips_img,\n\t\tlayout = pips_layout,", "texture = pip_texture,\n\t\tlayout = pip_layout,")
	source = replace(source, "texture = assets.pips_reflection,\n\t\t\tlayout = pips_layout,", [[texture = is_d10 and pip_texture or assets.pips_reflection,
			layout = pip_layout,]])
	source = replace(source, 'for i = 1, 8 do\n\t\tlocal name = "pip_"..i', 'for i = 1, pip_count do\n\t\tlocal name = "pip_"..i')
	source = replace(source, "math.clamp((self:points() or 1) - 1, 0, 7)", "math.clamp((self:points() or 1) - 1, 0, pip_count - 1)")
	source = replace(source, "and self:points() == 1\n\t\t\t\tand face_anim_done()", "and not is_d10\n\t\t\t\tand self:points() == 1\n\t\t\t\tand face_anim_done()")
	source = replace(source, 'e.pips_animation:set("pip_" .. math.clamp(self:points(), 1, 8), true)',
		'e.pips_animation:set("pip_" .. math.clamp(self:points(), 1, pip_count), true)')
	return replace(source, 'self.pips.visible = d.side_frames == "default"', [[self.pips.visible = d.side_frames == "default"
				and (not is_d10 or d:points() ~= nil)]])
end

local function patch_d8(source)
	local graphics = assert(source:match("s%.texture = d8_img.-if e%.pips_reflection then.-\n\tend"))
	source = replace(source, graphics, [[local is_d10 = #e.dice.side_values == 10
	if not is_d10 then
		]] .. graphics:gsub("\n\t", "\n\t\t") .. "\n\tend")
	return replace(source, 'if e.dice.side_effects[i] == "none" then', 'if not is_d10 and e.dice.side_effects[i] == "none" then')
end

local function patch_peek(source)
	source = replace(source, "if #peeked.side_values > 6 then\n\t\t\t\toffsets = self.visual_offsets_8\n\t\t\tend", [[
if #peeked.side_values > 6 then
				offsets = self.visual_offsets_8
			end
			local is_d10 = #peeked.side_values == 10
			if is_d10 and not self._gfx.dice_d10 then
				local art = require("src.custom_dice_mod.d10_art")()
				self._gfx.dice_d10 = {
					img = art.body,
					y_frame = 6,
					extra_offset = vec2(),
					framesize = vec2(art.body:getDimensions()):vdivi(art.layout),
					q = lg.newQuad(0, 0, 0, 0, art.body),
				}
				self.visual_offsets_10 = {}
				for i = 0, 9 do
					self.visual_offsets_10[i + 1] = vec2(i % 5 - 2, math.floor(i / 5))
				end
			end
			if is_d10 then
				gfx_cfg = self._gfx.dice_d10
				offsets = self.visual_offsets_10
			end
			local face_spacing = is_d10 and vec2(26, 26) or self.visual_offset_scale]])
	source = replace(source, "gfx_cfg.extra_offset) * self.visual_offset_scale", "gfx_cfg.extra_offset) * face_spacing")
	source = replace(source, "total_offset, self.visual_offset_scale * 0.49", "total_offset, face_spacing * 0.49")
	source = replace(source, "local text_start_y = 1 * self.visual_offset_scale.y + 25", "local text_start_y = face_spacing.y + 25")
	source = replace(source, "lg.translate(0, 1 * self.visual_offset_scale.y + 25)", "lg.translate(0, face_spacing.y + 25)")
	source = replace(source, "if hovered_side then", 'if hovered_side and (not is_d10 or hovered_effect ~= "none") then')
	source = replace(source, [[display_big_string = ("$value\n$effect"):apply_template({
					value = value,
					effect = lines:shift()
				})]], [[local title = lines:shift()
				display_big_string = is_d10 and title or ("$value\n$effect"):apply_template({value = value, effect = title})]])
	return replace(source, "if gfx_cfg == self._gfx.dice then", [[if is_d10 then
					lg.setShader()
					lg.setBlendMode("alpha", "alphamultiply")
					lg.setColor(table.unpack4(effect == "stuck" and dice_colours.pip_stuck or dice_colours.pip))
					local label = tostring(side_value)
					local single_digit = #label == 1
					display:set_font("ui", single_digit and 15 or 14)
					local width = lg.getFont():getWidth(label) / display.print_scale
					local max_width = single_digit and 8.5 or 12
					lg.scale(math.min(1, max_width / width), 1)
					display:printf(label, -20, single_digit and -7 or -6, 40, "center")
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
	source = replace(source, "local cost = fudge_price(raw)", "local cost = count == 10 and 0 or fudge_price(raw) -- free during testing")
	source = replace(source, "local is_d8 = args.d8 or args.ref and #args.ref.dice.side_values == 8", [[
local values = args.ref and args.ref.dice.side_values or args.side_values
			local is_d10 = values and #values == 10
			local is_d8 = args.d8 or is_d10 or (args.ref and #values == 8)]])
	source = replace(source, "side_values = (not args.ref and args.side_values and table.copy(args.side_values)) or nil,", "side_values = values and (not args.ref or is_d10) and table.copy(values) or nil,")
	return replace(source, "label = s,\n", 'label = self.dice and #self.dice.config.side_values == 10 and "d10" or s,\n')
end

local function patch_game(source)
	source = replace(source, 'local d = require(args.d8 and "src.entities.dice_d8" or "src.entities.dice")(self.k, {', [[
local use_d8_factory = args.d8 or (args.side_values and #args.side_values == 10)
		local d = require(use_d8_factory and "src.entities.dice_d8" or "src.entities.dice")(self.k, {]])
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
	loaders["src.custom_dice_mod.d10_art"] = function() return get_d10_art end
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
