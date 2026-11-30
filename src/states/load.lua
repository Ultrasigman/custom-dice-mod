-- custom-dice-mod for Dice Have No Eyes.
-- Mod Name: custom-dice-mod
local supported_build = "2026.11.30-aa562bc"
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
	0xff234681, 0xff6b317f, 0xff3c895e, 0xff7d241e, 0xffea37cd,
	0xff4d66b6, 0xff825c37, 0xff7cb84f, 0xff44cc97, 0xffe37a99,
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

local function number_opposite_faces(faces)
	local numbered, used = {}, {}
	local number = 1
	for i, face in ipairs(faces) do
		if not used[i] then
			for j = i + 1, #faces do
				if face.normal:dot(faces[j].normal) < -0.9999 then
					numbered[number], numbered[#faces + 1 - number] = face, faces[j]
					used[j] = true
					number = number + 1
					break
				end
			end
		end
	end
	assert(number == #faces / 2 + 1)
	return numbered
end

local function icosahedron_geometry()
	local phi = (1 + math.sqrt(5)) / 2
	local vertices, faces = {}, {}
	for _, x in ipairs({-1, 1}) do
		for _, y in ipairs({-phi, phi}) do
			vertices[#vertices + 1] = vec3(0, x, y)
			vertices[#vertices + 1] = vec3(x, y, 0)
			vertices[#vertices + 1] = vec3(y, 0, x)
		end
	end
	-- The vertices start at the corners of three golden rectangles. Every
	-- triple joined by edges of length two is one triangular face.
	local function adjacent(i, j)
		return math.abs(vertices[i]:distance_squared(vertices[j]) - 4) < 1e-6
	end
	for i = 1, #vertices - 2 do
		for j = i + 1, #vertices - 1 do
			if adjacent(i, j) then
				for k = j + 1, #vertices do
					if adjacent(i, k) and adjacent(j, k) then
						local normal = vertices[i]:vadd(vertices[j]):vaddi(vertices[k]):normalisei()
						faces[#faces + 1] = {corners = {i, j, k}, normal = normal}
					end
				end
			end
		end
	end
	for _, vertex in ipairs(vertices) do vertex:normalisei() end
	assert(#faces == 20)
	return vertices, number_opposite_faces(faces)
end

local function dodecahedron_geometry()
	local ico_vertices, ico_faces = icosahedron_geometry()
	local vertices, faces = {}, {}
	local corners_at = {}
	for i = 1, #ico_vertices do corners_at[i] = {} end
	-- The dual of the icosahedron has a vertex at the centre of each
	-- triangle and a pentagon around each original vertex.
	for i, face in ipairs(ico_faces) do
		vertices[i] = face.normal
		for _, corner in ipairs(face.corners) do
			local neighbours = corners_at[corner]
			neighbours[#neighbours + 1] = i
		end
	end
	for i, normal in ipairs(ico_vertices) do
		local corners = corners_at[i]
		assert(#corners == 5)
		local right = vertices[corners[1]]:fma(normal, -vertices[corners[1]]:dot(normal)):normalisei()
		local up = normal:copy():crossi(right)
		local function angle(vertex)
			return math.atan2(vertex:dot(up), vertex:dot(right))
		end
		table.sort(corners, function(a, b) return angle(vertices[a]) < angle(vertices[b]) end)
		faces[i] = {corners = corners, normal = normal}
	end
	return vertices, number_opposite_faces(faces)
end

local function camera_basis(yaw, pitch)
	local horizontal = vec3(math.cos(yaw), math.sin(yaw), 0)
	local view = vec3(horizontal.x * math.cos(pitch), horizontal.y * math.cos(pitch), math.sin(pitch))
	local right = vec3(-horizontal.y, horizontal.x, 0)
	return view, right, view:copy():crossi(right)
end

local function front_view(vertices, face)
	if face.azimuth then
		local pitch = face.upper and math.rad(31) or math.rad(-31)
		return face.azimuth, pitch, face.upper and 0 or math.pi
	end

	local normal = face.normal
	local yaw, pitch = math.atan2(normal.y, normal.x), math.asin(math.clamp(normal.z, -1, 1))
	local _, right, up = camera_basis(yaw, pitch)
	local corner = vertices[face.corners[1]]
	return yaw, pitch, math.atan2(-corner:dot(right), corner:dot(up))
end

local function project_die(vertices, faces, yaw, pitch, roll, scale, centre, front_face)
	local view, right, up = camera_basis(yaw, pitch)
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

local variants = {
	[10] = {geometry = d10_geometry, scale = 18.9, columns = 5, number_y = 3},
	[12] = {geometry = dodecahedron_geometry, scale = 24, columns = 4, number_y = 0, tile_radius = 12},
	[20] = {geometry = icosahedron_geometry, scale = 24, columns = 5, number_y = 0, tile_radius = 14, tile_y = 3},
}
local art_by_size = {}
local function get_art(count)
	local variant = variants[count]
	if not variant then return end
	if art_by_size[count] then return art_by_size[count] end

	local size = 52
	local scale = variant.scale
	local columns, rows = count, 11
	local vertices, faces = variant.geometry()
	local graphics = love.graphics
	local body = graphics.newCanvas(columns * size, rows * size)
	local shadow = graphics.newCanvas(columns * size, rows * size)
	local pips = graphics.newCanvas(columns * size, rows * size)
	local frames = {}
	local function frame(column, row, yaw, pitch, roll, radius, front_face)
		local projection = project_die(vertices, faces, yaw, pitch, roll, radius, size / 2, front_face)
		projection.x, projection.y = column * size, row * size
		frames[#frames + 1] = projection
	end

	for number, face in ipairs(faces) do
		local yaw, pitch, roll = front_view(vertices, face)
		frame(number - 1, 0, yaw, pitch, roll, scale, number)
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

	-- Preview tiles show only their own face shape and effect.
	graphics.setCanvas(body)
	local centre = size / 2
	local tile = {centre, centre - 12, centre + 12, centre - 1, centre, centre + 12, centre - 12, centre - 1}
	if variant.tile_radius then
		tile = {}
		local corner_count = #faces[1].corners
		for i = 0, corner_count - 1 do
			local angle = math.tau * i / corner_count - math.pi / 2
			tile[#tile + 1] = centre + variant.tile_radius * math.cos(angle)
			tile[#tile + 1] = centre + (variant.tile_y or 0) + variant.tile_radius * math.sin(angle)
		end
	end
	for i = 1, count do
		graphics.origin()
		graphics.translate((i - 1) * size, 6 * size)
		graphics.setColor(colour.unpack_argb(face_keys[i]))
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
		local double_digit = #label > 1
		local font_size = double_digit and 15 or 16
		if count == 20 then font_size = double_digit and 12 or 14 end
		local font = display:get_font_raw("quicksand_bold", font_size, "normal", true)
		graphics.setFont(font)
		-- Leave room for the sloping edges above the middle of the triangle.
		local width = font:getWidth(label)
		local scale_x = count == 20 and math.min(1, 10 / width) or 1
		local inset_x = (size - width * scale_x) / 2
		if count == 20 then inset_x = inset_x + 0.5 end
		local x = (value - 1) * size + math.floor(inset_x)
		for row = 0, rows - 1 do
			local y = row * size + math.floor((size - font:getHeight()) / 2) + variant.number_y
			graphics.print(label, x, y, 0, scale_x, 1)
		end
	end
	graphics.pop()

	local art = {body = body, shadow = shadow, pips = pips, layout = vec2(columns, rows)}
	art.preview_columns = variant.columns
	art_by_size[count] = art
	return art
end

local custom_dice = {
	get_art = get_art,
	has_size = function(count) return variants[count] ~= nil end,
}

local function patch_dice(source)
	source = replace(source, "#define SIDE_MAX 8", "#define SIDE_MAX " .. #face_keys)
	local colour_key_registration = assert(source:match('dice_shader:send%("colour_key",.-\n%)'))
	local keys = {}
	for i, key in ipairs(face_keys) do
		keys[i] = ("\t{colour.unpack_argb(0x%08x)}"):format(key)
	end
	source = replace(source, colour_key_registration, 'dice_shader:send("colour_key",\n' .. table.concat(keys, ",\n") .. "\n)")

	local constructor = "return function(k, args)\n\tlocal e = k:entity()"
	source = replace(source, constructor, constructor .. [[

	local face_count = args.side_values and #args.side_values
	local art = require("src.custom_dice_mod.dice_art").get_art(face_count)
	local pip_count = art and face_count or 8
	local pip_texture = art and art.pips or pips_img
	local pip_layout = art and art.layout or pips_layout]])
	source = replace(source, "for i = 1, 8 do --(default values in)", "for i = 1, pip_count do --(default values in)")
	source = replace(source, "local lookups = side_effects:map(function(v)", ([[local graphics_effects = side_effects:copy()
	for i = #graphics_effects + 1, %d do
		graphics_effects[i] = "none"
	end
	local lookups = graphics_effects:map(function(v)]]):format(#face_keys))
	source = replace(source, "#side_colour1_uniform, 8,", "#side_colour1_uniform, " .. #face_keys .. ",")
	source = replace(source, "#side_colour2_uniform, 8,", "#side_colour2_uniform, " .. #face_keys .. ",")
	source = replace(source, "#side_pattern_uniform, 8,", "#side_pattern_uniform, " .. #face_keys .. ",")
	source = replace(source, "texture = img,\n\t\tlayout = layout,", [[texture = art and art.body or img,
		layout = art and art.layout or layout,]])
	source = replace(source, "shadow = shadow_img,\n\t\t\tgreyscale", "shadow = art and art.shadow or shadow_img,\n\t\t\tgreyscale")
	source = replace(source, 'e.animation:set("spawn")', [[if art then
		e.animation:add("roll", {generate_frames = {0, 7, 15}, fps = 24, loop = true})
	end
	e.animation:set("spawn")]])
	source = replace(source, "texture = assets.dice_reflection,\n\t\tlayout = layout,", [[texture = art and art.body or assets.dice_reflection,
		layout = art and art.layout or layout,]])
	source = replace(source, "shadow = assets.dice_shadow_reflection,", "shadow = art and art.shadow or assets.dice_shadow_reflection,")
	source = replace(source, "reflection.angle = e.sprite.angle", [[reflection.angle = e.sprite.angle
					if art then
						reflection.scale.y = -reflection.scale.y
						reflection.angle = -reflection.angle
					end]])
	source = replace(source, "texture = pips_img,\n\t\tlayout = pips_layout,", "texture = pip_texture,\n\t\tlayout = pip_layout,")
	source = replace(source, "texture = assets.pips_reflection,\n\t\t\tlayout = pips_layout,", [[texture = art and pip_texture or assets.pips_reflection,
			layout = pip_layout,]])
	source = replace(source, 'for i = 1, 8 do\n\t\tlocal name = "pip_"..i', 'for i = 1, pip_count do\n\t\tlocal name = "pip_"..i')
	source = replace(source, "math.clamp((self:points() or 1) - 1, 0, 7)", "math.clamp((self:points() or 1) - 1, 0, pip_count - 1)")
	source = replace(source, "and self:points() == 1\n\t\t\t\tand face_anim_done()", "and not art\n\t\t\t\tand self:points() == 1\n\t\t\t\tand face_anim_done()")
	source = replace(source, 'e.pips_animation:set("pip_" .. math.clamp(self:points(), 1, 8), true)',
		'e.pips_animation:set("pip_" .. math.clamp(self:points(), 1, pip_count), true)')
	return replace(source, 'self.pips.visible = d.side_frames == "default"', [[self.pips.visible = d.side_frames == "default"
				and (not art or d:points() ~= nil)]])
end

local function patch_d8(source)
	local graphics = assert(source:match("s%.texture = d8_img.-if e%.pips_reflection then.-\n\tend"))
	source = replace(source, graphics, [[local is_custom = require("src.custom_dice_mod.dice_art").has_size(#e.dice.side_values)
	if not is_custom then
		]] .. graphics:gsub("\n\t", "\n\t\t") .. "\n\tend")
	return replace(source, 'if e.dice.side_effects[i] == "none" then', 'if not is_custom and e.dice.side_effects[i] == "none" then')
end

local function patch_peek(source)
	source = replace(source, "if #peeked.side_values > 6 then\n\t\t\t\toffsets = self.visual_offsets_8\n\t\t\tend", [[
if #peeked.side_values > 6 then
				offsets = self.visual_offsets_8
			end
			local face_count = #peeked.side_values
			local art = require("src.custom_dice_mod.dice_art").get_art(face_count)
			if art then
				local config = self._gfx[face_count]
				if not config then
					config = {
						img = art.body,
						y_frame = 6,
						extra_offset = vec2(),
						framesize = vec2(art.body:getDimensions()):vdivi(art.layout),
						q = lg.newQuad(0, 0, 0, 0, art.body),
						offsets = {},
					}
					local columns = art.preview_columns
					local centre = (columns - 1) / 2
					for i = 0, face_count - 1 do
						config.offsets[i + 1] = vec2(i % columns - centre, math.floor(i / columns))
					end
					self._gfx[face_count] = config
				end
				gfx_cfg = config
				offsets = config.offsets
			end
			local face_spacing = art and vec2(26, 26) or self.visual_offset_scale
			local text_y = (art and offsets[face_count].y or 1) * face_spacing.y + 25]])
	source = replace(source, "gfx_cfg.extra_offset) * self.visual_offset_scale", "gfx_cfg.extra_offset) * face_spacing")
	source = replace(source, "total_offset, self.visual_offset_scale * 0.49", "total_offset, face_spacing * 0.49")
	source = replace(source, "local text_start_y = 1 * self.visual_offset_scale.y + 25", "local text_start_y = text_y")
	source = replace(source, "lg.translate(0, 1 * self.visual_offset_scale.y + 25)", "lg.translate(0, text_y)")
	source = replace(source, "if hovered_side then", 'if hovered_side and (not art or hovered_effect ~= "none") then')
	source = replace(source, [[display_big_string = ("$value\n$effect"):apply_template({
					value = value,
					effect = lines:shift()
				})]], [[local title = lines:shift()
				display_big_string = art and title or ("$value\n$effect"):apply_template({value = value, effect = title})]])
	return replace(source, "if gfx_cfg == self._gfx.dice then", [[if art then
					lg.setShader()
					lg.setBlendMode("alpha", "alphamultiply")
					lg.setColor(table.unpack4(effect == "stuck" and dice_colours.pip_stuck or dice_colours.pip))
					local label = tostring(side_value)
					local single_digit = #label == 1
					local font_size = single_digit and 15 or 14
					local label_y = single_digit and -7 or -6
					if face_count == 20 then
						font_size = font_size - 1
						label_y = label_y + 4
					end
					display:set_font("ui", font_size)
					local width = lg.getFont():getWidth(label) / display.print_scale
					local max_width = single_digit and 8.5 or 12
					lg.scale(math.min(1, max_width / width), 1)
					display:printf(label, -20, label_y, 40, "center")
				elseif gfx_cfg == self._gfx.dice then]])
end

local function patch_shop(source)
	local tweaks_import = 'local tweaks = require("src.tweaks")'
	source = replace(source, tweaks_import, tweaks_import .. '\nlocal custom_dice = require("src.custom_dice_mod.dice_art")')
	source = replace(source, "local is_d8 = args.d8 or args.ref and #args.ref.dice.side_values == 8", [[
local values = args.ref and args.ref.dice.side_values or args.side_values
			local is_custom = values and custom_dice.has_size(#values)
			local is_d8 = args.d8 or is_custom or (args.ref and #values == 8)]])
	source = replace(source, "side_values = (not args.ref and args.side_values and table.copy(args.side_values)) or nil,", "side_values = values and (not args.ref or is_custom) and table.copy(values) or nil,")
	source = replace(source, "draw_option_box(self, {\n", [[local count = self.dice and #self.dice.config.side_values
							draw_option_box(self, {
]])
	source = replace(source, "label = s,\n", 'label = custom_dice.has_size(count) and ("d" .. count) or s,\n')
	-- The run's shop_done handler pays any leftover change once.
	return replace(source, [[local owed = math.max(0, ui_money.total_money)
			e:publish("shop_done", e)
			for i = 1, math.floor(owed / 5) do k.state:add_coin({ value = 5 }) end
			for i = 1, owed % 5 do k.state:add_coin({}) end]], [[e:publish("shop_done", e)]])
end

local function patch_currency(source)
	local add_gem = assert(source:match("function state:add_gem%(pos%).-\n\tend"))
	source = replace(source, add_gem, [[local gem_values = {[8] = 20, [10] = 60, [12] = 120, [20] = 240}
	function state:add_gem(pos, sides)
		sides = sides or 8
		local values = {}
		for i = 1, sides do values[i] = i end
		local gem = self:add_dice({d8 = sides == 8, side_values = values, side_effects = {"bust"}, pos = pos})
		gem.dice.sell_cost = gem_values[sides]
		return gem
	end]])
	-- Large payouts skip straight to the existing d8 denomination.
	source = replace(source, "amount = amount % 20", "amount = amount % 20\n\t\t\tstate:queue_combine_coins()")
	source = replace(source, "if not v.dice.dead then\n\t\t\t\t\tv.dice.vel:vset(centre)", [[if not v.destroyed and v.dice and not v.dice.dead then
					v.dice.vel:vset(centre)]])
	local combine = assert(source:match("function state:combine_coins%(%).-%s+function state:queue_combine_coins%(%).-\n\tend"))
	source = replace(source, combine, [[local recipes = {
		{count = 5, coin_head = 2, result = 5},
		{count = 4, coin_head = 5, result = 8},
		{count = 3, sides = 8, result = 10},
		{count = 2, sides = 10, result = 12},
		{count = 2, sides = 12, result = 20},
	}
	local combining_coins, combine_queued = false, false

	local function is_currency(entity, recipe)
		local die = entity.dice
		if entity.destroyed or not die or die.dead or die.hp <= 0 or die.rolling or die:points() then return false end
		if recipe.coin_head then
			return entity.coin and die.side_values[2] == recipe.coin_head and die.side_effects[2] == "none"
		end
		return not entity.coin and not entity.item and #die.side_values == recipe.sides
			and die.sell_cost == gem_values[recipe.sides]
	end

	function state:combine_coins()
		while combining_coins or self.current_shop do async.stall() end
		combining_coins = true
		local combined = false
		for _, recipe in ipairs(recipes) do
			while true do
				local group = sequence()
				for _, entity in ipairs(self.player_dice) do
					if not entity._merging and is_currency(entity, recipe) then
						group:push(entity)
						if #group == recipe.count then break end
					end
				end
				if #group < recipe.count then break end

				local centre = gather_coins(group)
				local valid = group:all(function(entity)
					return self.player_dice:contains(entity) and is_currency(entity, recipe)
				end)
				if valid then
					for _, entity in ipairs(group) do self:destroy_dice_or_item(entity) end
					local small = recipe.result == 5
					require("src.entities.explosion")(self.k, {
						pos = centre:copy(),
						strength = small and 0.8 or 1,
						screenshake = small and 3 or 4,
						flash = 0,
						hop = small and 100 or 150,
						push = small and 150 or 200,
					})
					local result = small and self:add_coin({value = 5, pos = centre, nomerge = true})
						or self:add_gem(centre, recipe.result)
					result.dice:text_pop("MERGED")
					combined = true
				else
					for _, entity in ipairs(group) do entity._merging = nil end
				end
			end
		end
		combining_coins = false
		return combined
	end

	function state:queue_combine_coins()
		if combine_queued then return end
		combine_queued = true
		self.k.systems.async:call(function()
			wait_or_button(SAVE.accessibility.fast_anim and 0.05 or 0.25)
			while combining_coins or self.current_shop do async.stall() end
			combine_queued = false
			self:combine_coins()
		end)
	end]])
	source = replace(source, "for _, v in ipairs(loaded_data.items) do", [[-- Resume any merge that was pending when the run was saved.
		state:queue_combine_coins()
		for _, v in ipairs(loaded_data.items) do]])
	return replace(source, "--shop\n\t\t\t\t\t\t\tlocal shop_entity", [[-- Let a merge finish before taking the shop inventory snapshot.
							while combining_coins do async.stall() end
							local shop_entity]])
end

local function patch_game(source)
	source = replace(source, 'local d = require(args.d8 and "src.entities.dice_d8" or "src.entities.dice")(self.k, {', [[
local custom_dice = require("src.custom_dice_mod.dice_art")
		local use_d8_factory = args.d8 or (args.side_values and custom_dice.has_size(#args.side_values))
		local d = require(use_d8_factory and "src.entities.dice_d8" or "src.entities.dice")(self.k, {]])
	source = patch_currency(source)
	return replace(source, "local p = v.dice and v.dice:points()\n\t\t\tif p and r[p] then", ([[
local p = v.dice and v.dice:points()
			if p and p <= %d then
				for face = #r + 1, p do r[face] = 0 end
			end
			if p and r[p] then]]):format(#face_keys))
end

local function patch_gameover(source)
	return replace(source, "side_effects = table.copy(v.dice.side_effects),", [[side_effects = table.copy(v.dice.side_effects),
			side_values = require("src.custom_dice_mod.dice_art").has_size(#v.dice.side_values)
				and table.copy(v.dice.side_values) or nil,]])
end

local function patch_dupe_baby(source)
	return replace(source, "d8 = #by.dice.side_values > 6,", [[d8 = #by.dice.side_values > 6,
					side_values = require("src.custom_dice_mod.dice_art").has_size(#by.dice.side_values)
						and by.dice.side_values or nil,]])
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
	loaders["src.custom_dice_mod.dice_art"] = function() return custom_dice end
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
if BUILD_ID ~= supported_build then
	print("custom-dice-mod was tested on " .. supported_build .. ", running on " .. tostring(BUILD_ID))
end
local ok, patches = pcall(prepare_patches)
if ok then
	enable(patches)
	print("custom-dice-mod enabled for " .. tostring(BUILD_ID))
else
	print("custom-dice-mod skipped: " .. tostring(patches))
end
return boot(...)
