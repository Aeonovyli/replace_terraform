return function(context)
    local is_liquid_content_id = context.is_liquid_content_id
    local make_shape_filter = context.make_shape_filter
    local run_on_construct = context.run_on_construct
    local activate_spawners = context.activate_spawners
    local push_action = context.push_action
    local sort_pos = context.sort_pos
    local pos1 = context.pos1
    local pos2 = context.pos2

    local terraform_kernel_radius = tonumber(core.settings:get("worldedit_terraform_guass_radius")) or 2
    local terraform_sigma = tonumber(core.settings:get("worldedit_terraform_gauss_sigma")) or 4
    local terraform_smoothing_passes = 4
    local terraform_reference_radius = 75
    local terraform_cliff_height_threshold = 2
    terraform_kernel_radius = math.max(0, math.floor(terraform_kernel_radius))
    terraform_sigma = math.max(0.001, terraform_sigma)

    local function create_terraform_kernel(radius, sigma)
        local kernel = {}
        local sum = 0
        for x = -radius, radius do
            kernel[x + radius + 1] = {}
            for y = -radius, radius do
                kernel[x + radius + 1][y + radius + 1] = {}
                for z = -radius, radius do
                    local value = math.exp(-(x * x + y * y + z * z) / (2 * sigma * sigma))
                    kernel[x + radius + 1][y + radius + 1][z + radius + 1] = value
                    sum = sum + value
                end
            end
        end
        for x = 1, 2 * radius + 1 do
            for y = 1, 2 * radius + 1 do
                for z = 1, 2 * radius + 1 do
                    kernel[x][y][z] = kernel[x][y][z] / sum
                end
            end
        end
        return kernel
    end

    local terraform_kernel = create_terraform_kernel(terraform_kernel_radius, terraform_sigma)

    local terraform_surface_kernel = {}
    local terraform_surface_kernel_sum = 0
    for x = -terraform_kernel_radius, terraform_kernel_radius do
        terraform_surface_kernel[x + terraform_kernel_radius + 1] = {}
        for z = -terraform_kernel_radius, terraform_kernel_radius do
            local weight = terraform_kernel[x + terraform_kernel_radius + 1]
                [terraform_kernel_radius + 1]
                [z + terraform_kernel_radius + 1]
            terraform_surface_kernel[x + terraform_kernel_radius + 1][z + terraform_kernel_radius + 1] = weight
            terraform_surface_kernel_sum = terraform_surface_kernel_sum + weight
        end
    end
    for x = 1, 2 * terraform_kernel_radius + 1 do
        for z = 1, 2 * terraform_kernel_radius + 1 do
            terraform_surface_kernel[x][z] = terraform_surface_kernel[x][z] / terraform_surface_kernel_sum
        end
    end

    local function get_terraform_node_id(names)
        for _, node_name in ipairs(names) do
            if core.registered_nodes[node_name] then
                return core.get_content_id(node_name)
            end
        end
    end

    local terraform_dirt_cid = get_terraform_node_id({
        "mcl_core:dirt",
        "default:dirt"
    })

    local function is_terraform_ore_node(content_id)
        local node_name = core.get_name_from_content_id(content_id) or ""
        local def = core.registered_nodes[node_name]
        local groups = def and def.groups or {}
        return (groups.ore and groups.ore > 0)
            or node_name:find("_ore", 1, true) ~= nil
            or node_name:find(":ore_", 1, true) ~= nil
            or node_name:find("stone_with_", 1, true) ~= nil
            or node_name:find("deepslate_with_", 1, true) ~= nil
            or node_name:find("andesite_with_", 1, true) ~= nil
            or node_name:find("diorite_with_", 1, true) ~= nil
            or node_name:find("granite_with_", 1, true) ~= nil
            or node_name:find("tuff_with_", 1, true) ~= nil
            or node_name:find("netherrack_with_", 1, true) ~= nil
            or node_name:find("blackstone_with_", 1, true) ~= nil
            or node_name:find("basalt_with_", 1, true) ~= nil
            or node_name:find("end_stone_with_", 1, true) ~= nil
    end

    local function is_terraform_support_node(content_id)
        local node_name = core.get_name_from_content_id(content_id)
        local def = core.registered_nodes[node_name]
        return def ~= nil and def.walkable ~= false and not def.buildable_to
            and not is_liquid_content_id(content_id)
    end

    local function is_terraform_surface_node(content_id)
        local node_name = core.get_name_from_content_id(content_id)
        local def = core.registered_nodes[node_name]
        if not def or node_name == "air" or node_name == "ignore"
            or is_terraform_ore_node(content_id)
            or is_liquid_content_id(content_id) or def.walkable == false
            or def.buildable_to then
            return false
        end
        local groups = def.groups or {}
        return not (groups.leaves and groups.leaves > 0)
            and not (groups.plant and groups.plant > 0)
            and not (groups.flora and groups.flora > 0)
            and not (groups.sapling and groups.sapling > 0)
            and not (groups.tree and groups.tree > 0)
            and not (groups.flower and groups.flower > 0)
    end

    local function is_terraform_grass_surface(content_id)
        local node_name = core.get_name_from_content_id(content_id) or ""
        return node_name:find("dirt_with_grass", 1, true) ~= nil
            or node_name:find("grass_block", 1, true) ~= nil
    end

    local function is_terraform_dirt_surface(content_id)
        local node_name = core.get_name_from_content_id(content_id) or ""
        return node_name:find("dirt", 1, true) ~= nil
            or node_name:find("grass_block", 1, true) ~= nil
    end

    local function terraform_area(name, target_min, target_max)
        local smoothing_halo = terraform_kernel_radius * terraform_smoothing_passes
        local reference_halo = math.max(smoothing_halo, terraform_reference_radius)
        local read_min = {
            x = target_min.x - reference_halo,
            y = target_min.y - 1,
            z = target_min.z - reference_halo
        }
        local read_max = {
            x = target_max.x + reference_halo,
            y = target_max.y + 1,
            z = target_max.z + reference_halo
        }
        local vm = core.get_voxel_manip()
        local minp, maxp = vm:read_from_map(read_min, read_max)
        local area = VoxelArea:new({MinEdge = minp, MaxEdge = maxp})
        local original_data = vm:get_data()
        local data = {}
        local air_cid = core.get_content_id("air")
        for i, cid in ipairs(original_data) do
            data[i] = cid
        end
        local param2 = vm:get_param2_data()
        local indices, old_nodes, old_param2 = {}, {}, {}
        local new_nodes, new_param2, positions = {}, {}, {}
        local changed = 0
        local original_solid_count = 0
        local smoothed_solid_count = 0
        local in_shape = make_shape_filter(name, target_min, target_max)
        local heights = {}
        local source_heights = {}
        local reference_heights = {}
        local surface_nodes = {}
        local nearest_sources = {}
        local nearest_grass_sources = {}
        local queue_x, queue_z = {}, {}
        local grass_queue_x, grass_queue_z = {}, {}

        for x = read_min.x, read_max.x do
            heights[x] = {}
            source_heights[x] = {}
            reference_heights[x] = {}
            surface_nodes[x] = {}
            nearest_sources[x] = {}
            nearest_grass_sources[x] = {}
            for z = read_min.z, read_max.z do
                for y = target_max.y, target_min.y, -1 do
                    local cid = original_data[area:index(x, y, z)]
                    if is_terraform_surface_node(cid) then
                        heights[x][z] = y
                        source_heights[x][z] = y
                        surface_nodes[x][z] = cid
                        break
                    end
                end
                if source_heights[x][z] then
                    nearest_sources[x][z] = {x = x, z = z}
                    queue_x[#queue_x + 1] = x
                    queue_z[#queue_z + 1] = z
                    if is_terraform_grass_surface(surface_nodes[x][z]) then
                        nearest_grass_sources[x][z] = {x = x, z = z}
                        grass_queue_x[#grass_queue_x + 1] = x
                        grass_queue_z[#grass_queue_z + 1] = z
                    end
                end
            end
        end

        local queue_head = 1
        local neighbor_offsets = {
            {x = -1, z = 0},
            {x = 1, z = 0},
            {x = 0, z = -1},
            {x = 0, z = 1}
        }
        while queue_head <= #queue_x do
            local x, z = queue_x[queue_head], queue_z[queue_head]
            queue_head = queue_head + 1
            for _, offset in ipairs(neighbor_offsets) do
                local nx, nz = x + offset.x, z + offset.z
                if nx >= read_min.x and nx <= read_max.x
                    and nz >= read_min.z and nz <= read_max.z
                    and not nearest_sources[nx][nz] then
                    nearest_sources[nx][nz] = nearest_sources[x][z]
                    queue_x[#queue_x + 1] = nx
                    queue_z[#queue_z + 1] = nz
                end
            end
        end

        local grass_queue_head = 1
        while grass_queue_head <= #grass_queue_x do
            local x, z = grass_queue_x[grass_queue_head], grass_queue_z[grass_queue_head]
            grass_queue_head = grass_queue_head + 1
            for _, offset in ipairs(neighbor_offsets) do
                local nx, nz = x + offset.x, z + offset.z
                if nx >= read_min.x and nx <= read_max.x
                    and nz >= read_min.z and nz <= read_max.z
                    and not nearest_grass_sources[nx][nz] then
                    nearest_grass_sources[nx][nz] = nearest_grass_sources[x][z]
                    grass_queue_x[#grass_queue_x + 1] = nx
                    grass_queue_z[#grass_queue_z + 1] = nz
                end
            end
        end

        local max_search_distance = math.max(
            read_max.x - read_min.x,
            read_max.z - read_min.z)
        local edge_blend_width = math.min(
            terraform_reference_radius,
            math.max(1, math.floor(math.min(
                target_max.x - target_min.x + 1,
                target_max.z - target_min.z + 1) / 2)))
        for x = target_min.x, target_max.x do
            for z = target_min.z, target_max.z do
                local reference_height = source_heights[x] and source_heights[x][z]
                if not reference_height then
                    local estimates = {}
                    local directions = {
                        {x = -1, z = 0},
                        {x = 1, z = 0},
                        {x = 0, z = -1},
                        {x = 0, z = 1}
                    }
                    local found = {}
                    for dir_index, direction in ipairs(directions) do
                        for distance = 1, max_search_distance do
                            local sx = x + direction.x * distance
                            local sz = z + direction.z * distance
                            local height = source_heights[sx] and source_heights[sx][sz]
                            if height then
                                found[dir_index] = {height = height, distance = distance}
                                break
                            end
                        end
                    end

                    for _, pair in ipairs({{1, 2}, {3, 4}}) do
                        local first, second = found[pair[1]], found[pair[2]]
                        if first and second then
                            estimates[#estimates + 1] =
                                (first.height * second.distance + second.height * first.distance)
                                / (first.distance + second.distance)
                        end
                    end
                    local height_sum = 0
                    for _, height in ipairs(estimates) do
                        height_sum = height_sum + height
                    end
                    if #estimates > 0 then
                        reference_height = height_sum / #estimates
                    end
                end
                if reference_height then
                    reference_heights[x][z] = reference_height
                    if not heights[x][z] then
                        heights[x][z] = reference_height
                    end
                end
            end
        end

        local cliff_columns = {}
        for x = target_min.x, target_max.x do
            cliff_columns[x] = {}
            for z = target_min.z, target_max.z do
                local reference_height = reference_heights[x][z]
                local neighbor_heights = {}
                local has_steep_step = false
                if reference_height then
                    for _, offset in ipairs(neighbor_offsets) do
                        local nx, nz = x + offset.x, z + offset.z
                        local neighbor_height = reference_heights[nx] and reference_heights[nx][nz]
                        if not neighbor_height then
                            neighbor_height = source_heights[nx] and source_heights[nx][nz]
                        end
                        if neighbor_height then
                            neighbor_heights[#neighbor_heights + 1] = neighbor_height
                            if math.abs(reference_height - neighbor_height)
                                > terraform_cliff_height_threshold then
                                has_steep_step = true
                            end
                        end
                    end
                end
                local neighbor_min, neighbor_max
                for _, height in ipairs(neighbor_heights) do
                    neighbor_min = math.min(neighbor_min or height, height)
                    neighbor_max = math.max(neighbor_max or height, height)
                end
                cliff_columns[x][z] = has_steep_step
                    and neighbor_min ~= nil
                    and neighbor_max - neighbor_min > terraform_cliff_height_threshold
            end
        end

        for pass = 1, terraform_smoothing_passes do
            local pass_halo = terraform_kernel_radius * (terraform_smoothing_passes - pass)
            local pass_min_x, pass_max_x = target_min.x - pass_halo, target_max.x + pass_halo
            local pass_min_z, pass_max_z = target_min.z - pass_halo, target_max.z + pass_halo
            local smoothed_heights = {}
            for x = pass_min_x, pass_max_x do
                smoothed_heights[x] = {}
                for z = pass_min_z, pass_max_z do
                    local weighted_height, total_weight = 0, 0
                    for kx = -terraform_kernel_radius, terraform_kernel_radius do
                        for kz = -terraform_kernel_radius, terraform_kernel_radius do
                            local neighbor_height = heights[x + kx] and heights[x + kx][z + kz]
                            if neighbor_height then
                                local weight = terraform_surface_kernel[kx + terraform_kernel_radius + 1]
                                    [kz + terraform_kernel_radius + 1]
                                weighted_height = weighted_height + neighbor_height * weight
                                total_weight = total_weight + weight
                            end
                        end
                    end
                    if total_weight > 0 then
                        smoothed_heights[x][z] = weighted_height / total_weight
                    end
                end
            end
            heights = smoothed_heights
        end

        local terraform_heights = {}
        for x = target_min.x, target_max.x do
            terraform_heights[x] = {}
            for z = target_min.z, target_max.z do
                local surface_height = heights[x] and heights[x][z]
                if surface_height then
                    local reference_height = reference_heights[x] and reference_heights[x][z]
                    if cliff_columns[x][z] and reference_height then
                        surface_height = reference_height
                    elseif reference_height then
                        local edge_distance = math.min(
                            x - target_min.x,
                            target_max.x - x,
                            z - target_min.z,
                            target_max.z - z)
                        local blend = math.min(edge_distance / edge_blend_width, 1)
                        blend = blend * blend * (3 - 2 * blend)
                        surface_height = reference_height * (1 - blend) + surface_height * blend
                    end
                    local original_height = source_heights[x] and source_heights[x][z]
                    if cliff_columns[x][z] and reference_height then
                        surface_height = reference_height
                    elseif original_height then
                        local adjustment = (surface_height - original_height) * 0.25
                        adjustment = math.max(-1, math.min(1, adjustment))
                        surface_height = original_height + adjustment
                    elseif reference_height then
                        local adjustment = surface_height - reference_height
                        adjustment = math.max(-1, math.min(1, adjustment))
                        surface_height = reference_height + adjustment
                    end
                    terraform_heights[x][z] = math.floor(surface_height + 0.5)
                end
            end
        end

        local filtered_heights = {}
        for x = target_min.x, target_max.x do
            filtered_heights[x] = {}
            for z = target_min.z, target_max.z do
                filtered_heights[x][z] = terraform_heights[x][z]
            end
        end
        for x = target_min.x, target_max.x do
            for z = target_min.z, target_max.z do
                local surface_height = terraform_heights[x][z]
                if surface_height and not source_heights[x][z] and not cliff_columns[x][z] then
                    local neighbors = {}
                    for dx = -1, 1 do
                        for dz = -1, 1 do
                            if dx ~= 0 or dz ~= 0 then
                                local neighbor_height =
                                    terraform_heights[x + dx] and terraform_heights[x + dx][z + dz]
                                if neighbor_height then
                                    neighbors[#neighbors + 1] = neighbor_height
                                end
                            end
                        end
                    end
                    if #neighbors >= 5 then
                        table.sort(neighbors)
                        local middle = math.floor((#neighbors + 1) / 2)
                        local median = neighbors[middle]
                        if surface_height > median + 1 then
                            filtered_heights[x][z] = median + 1
                        elseif surface_height < median - 1 then
                            filtered_heights[x][z] = median - 1
                        end
                    end
                end
            end
        end
        terraform_heights = filtered_heights

        local function is_retained_support(x, y, z)
            local cid = original_data[area:index(x, y, z)]
            if not is_terraform_support_node(cid) then
                return false
            end
            if x >= target_min.x and x <= target_max.x
                and z >= target_min.z and z <= target_max.z
                and y >= target_min.y and y <= target_max.y
                and in_shape(x, y, z) then
                local surface_height = terraform_heights[x][z]
                if surface_height and y > surface_height and is_terraform_surface_node(cid) then
                    return false
                end
            end
            return true
        end

        local function has_short_horizontal_support(x, y, z)
            local axes = {
                {x = 1, z = 0},
                {x = 0, z = 1}
            }
            for _, axis in ipairs(axes) do
                for left_distance = 1, 2 do
                    for right_distance = 1, 2 do
                        if left_distance + right_distance - 1 <= 2 then
                            local left_x = x - axis.x * left_distance
                            local left_z = z - axis.z * left_distance
                            local right_x = x + axis.x * right_distance
                            local right_z = z + axis.z * right_distance
                            if is_retained_support(left_x, y, left_z)
                                and is_retained_support(right_x, y, right_z) then
                                return true
                            end
                        end
                    end
                end
            end
            return false
        end

        local fillable_air = {}
        for x = target_min.x, target_max.x do
            fillable_air[x] = {}
            for z = target_min.z, target_max.z do
                fillable_air[x][z] = {}
                local surface_height = terraform_heights[x][z]
                local supported = is_retained_support(x, target_min.y - 1, z)
                for ty = target_min.y, target_max.y do
                    local cid = original_data[area:index(x, ty, z)]
                    if surface_height and ty <= surface_height and in_shape(x, ty, z) then
                        if cid == air_cid or is_liquid_content_id(cid) then
                            local can_fill = supported or has_short_horizontal_support(x, ty, z)
                            if can_fill then
                                fillable_air[x][z][ty] = true
                            end
                            supported = can_fill
                        else
                            supported = is_retained_support(x, ty, z)
                        end
                    else
                        supported = is_retained_support(x, ty, z)
                    end
                end
            end
        end

        for z = target_min.z, target_max.z do
            for x = target_min.x, target_max.x do
                local surface_height = terraform_heights[x][z]
                if surface_height and not (cliff_columns[x][z] and source_heights[x][z]) then
                    local source_x, source_z, source_score
                    local grass_x, grass_z, grass_score
                    for sx = x - smoothing_halo, x + smoothing_halo do
                        for sz = z - smoothing_halo, z + smoothing_halo do
                            local source_height = source_heights[sx] and source_heights[sx][sz]
                            local source_surface = surface_nodes[sx] and surface_nodes[sx][sz]
                            if source_height and source_surface then
                                local dx, dz = sx - x, sz - z
                                local height_delta = source_height - surface_height
                                local score = dx * dx + dz * dz + height_delta * height_delta * 0.1
                                if not source_score or score < source_score then
                                    source_x, source_z, source_score = sx, sz, score
                                end
                                if is_terraform_grass_surface(source_surface)
                                    and (not grass_score or score < grass_score) then
                                    grass_x, grass_z, grass_score = sx, sz, score
                                end
                            end
                        end
                    end

                    local source_surface = source_x and surface_nodes[source_x][source_z]
                    if not source_x then
                        local nearest = nearest_sources[x] and nearest_sources[x][z]
                        if nearest then
                            source_x, source_z = nearest.x, nearest.z
                            source_surface = surface_nodes[source_x][source_z]
                        end
                    end
                    local has_grass_surface = grass_x ~= nil
                        and (not source_surface or grass_score <= source_score + 16)
                    if has_grass_surface then
                        source_surface = surface_nodes[grass_x][grass_z]
                        source_x, source_z = grass_x, grass_z
                    elseif not source_surface
                        or (is_terraform_dirt_surface(source_surface)
                            and not is_terraform_grass_surface(source_surface)) then
                        local nearest_grass = nearest_grass_sources[x] and nearest_grass_sources[x][z]
                        if nearest_grass then
                            local grass_height =
                                source_heights[nearest_grass.x][nearest_grass.z]
                            if math.abs(grass_height - surface_height) <= smoothing_halo + 2 then
                                source_x, source_z = nearest_grass.x, nearest_grass.z
                                source_surface = surface_nodes[source_x][source_z]
                            end
                        end
                    end
                    for ty = target_min.y, target_max.y do
                        if in_shape(x, ty, z) then
                            local i = area:index(x, ty, z)
                            local old_cid = data[i]
                            local old_name = core.get_name_from_content_id(original_data[i])
                            local old_def = core.registered_nodes[old_name]
                            if is_terraform_surface_node(original_data[i]) then
                                original_solid_count = original_solid_count + 1
                            end
                            local new_cid = air_cid
                            if ty > surface_height then
                                if old_cid ~= air_cid and not is_terraform_surface_node(old_cid) then
                                    new_cid = old_cid
                                end
                            elseif old_def and not is_terraform_surface_node(original_data[i])
                                and old_cid ~= air_cid and not is_liquid_content_id(original_data[i]) then
                                new_cid = old_cid
                            else
                                smoothed_solid_count = smoothed_solid_count + 1
                                local depth = surface_height - ty
                                if depth == 0 then
                                    new_cid = source_surface or old_cid
                                elseif terraform_dirt_cid then
                                    new_cid = terraform_dirt_cid
                                elseif is_terraform_surface_node(original_data[i]) then
                                    new_cid = original_data[i]
                                elseif source_x then
                                    local source_cid = original_data[area:index(source_x, ty, source_z)]
                                    if is_terraform_surface_node(source_cid) then
                                        new_cid = source_cid
                                    elseif source_surface then
                                        new_cid = source_surface
                                    end
                                elseif source_surface then
                                    new_cid = source_surface
                                end
                            end

                            if (old_cid == air_cid or is_liquid_content_id(old_cid))
                                and new_cid ~= air_cid and new_cid ~= old_cid
                                and not fillable_air[x][z][ty] then
                                new_cid = old_cid
                            end

                            if old_cid ~= new_cid or (new_cid == air_cid and param2[i] ~= 0) then
                                changed = changed + 1
                                indices[#indices + 1] = i
                                old_nodes[#old_nodes + 1] = old_cid
                                old_param2[#old_param2 + 1] = param2[i]
                                data[i] = new_cid
                                param2[i] = 0
                                new_nodes[#new_nodes + 1] = new_cid
                                new_param2[#new_param2 + 1] = 0
                                positions[#positions + 1] = {x = x, y = ty, z = z}
                            end
                        end
                    end
                end
            end
        end

        if original_solid_count > 0 and smoothed_solid_count == 0 then
            return false, "Terraform would remove all solid nodes in the selected area; select a larger area."
        end
        if changed == 0 then
            return true, "Terraform made no changes."
        end

        vm:set_data(data)
        vm:set_param2_data(param2)
        vm:update_liquids()
        vm:write_to_map()
        run_on_construct(positions)
        activate_spawners(positions)
        push_action(name, {
            action_type = "terraform",
            p1 = read_min,
            p2 = read_max,
            indices = indices,
            old_nodes = old_nodes,
            old_param2 = old_param2,
            new_nodes = new_nodes,
            new_param2 = new_param2,
            positions = positions
        })
        return true, "Terraform smoothed " .. changed .. " nodes."
    end

    local function run_terraform(name, param)
        if param:match("%S") then
            return false, "Usage: /terraform"
        end
        local p1, p2 = sort_pos(pos1[name], pos2[name])
        return terraform_area(name, p1, p2)
    end

    core.register_chatcommand("terraform", {
        privs = {server = true},
        description = "Smooth terrain surfaces and fill gaps in the selected pos1/pos2 area.",
        func = function(name, param)
            if not pos1[name] or not pos2[name] then
                return false, "Set pos1 and pos2 first."
            end
            return run_terraform(name, param)
        end
    })
end
