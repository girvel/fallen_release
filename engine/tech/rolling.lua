local colors = require("engine.tech.colors")
local translation = require("engine.tech.translation")
local ui = require("engine.tech.ui")
local hot_reload = require("engine.tech.hot_reload")
local ffi_fix = require("engine.tech.ffi_fix")
local ffi = require("ffi")
local rolling = {}

--- @class rolling.die
--- @field mesh love.Mesh
--- @field model number[]
--- @field pos number[]
--- @field rot number[]
--- @field body userdata
--- @field geom userdata
--- @field tri_data userdata
--- @field prototype rolling.prototype

--- @class rolling.scene
--- @field dice rolling.die[]
--- @field canvas_pair {[1]: love.Canvas, depthstencil: love.Canvas}
--- @field dc integer
--- @field to_check ability|skill
--- @field roll d.roll
--- @field current_value integer?
--- @field crit_type d.crit_type?
--- @field bonuses {position: vector, text: string, font_size?: number}[]
--- @field result boolean?

--- @class rolling.prototype
--- @field vertices number[][]
--- @field texture_vertices number[][]
--- @field faces integer[][]
--- @field face_values? integer[]
--- @field mesh_vertices number[][]
--- @field ode_vertices userdata
--- @field ode_indices userdata

----------------------------------------------------------------------------------------------------
-- [SECTION] Physics
----------------------------------------------------------------------------------------------------

hot_reload.once(function()
  ffi.cdef [[
    typedef float dReal;
    typedef void* dWorldID;
    typedef void* dSpaceID;
    typedef void* dBodyID;
    typedef void* dGeomID;
    typedef void* dJointGroupID;
    typedef void* dJointID;
    typedef void* dTriMeshDataID;

    // Structs required for creating the temporary Contact Joints
    typedef struct dMass {
      dReal mass;
      dReal c[4];
      dReal I[12];
    } dMass;

    typedef struct dSurfaceParameters {
      int mode;
      dReal mu, mu2, rho, rho2, rhoN;
      dReal bounce, bounce_vel;
      dReal soft_erp, soft_cfm;
      dReal motion1, motion2, motionN;
      dReal slip1, slip2;
    } dSurfaceParameters;

    typedef struct dContactGeom {
      dGeomID g1, g2;
      int side1, side2;
      dReal pos[4];
      dReal normal[4];
      dReal depth;
    } dContactGeom;

    typedef struct dContact {
      dSurfaceParameters surface;
      dContactGeom geom;
      dReal fdir1[3];
    } dContact;

    // Core API
    void dInitODE();
    void dCloseODE();
    dWorldID dWorldCreate();
    void dWorldDestroy(dWorldID world);
    void dWorldSetGravity(dWorldID, dReal x, dReal y, dReal z);
    void dWorldSetDamping(dWorldID, dReal linear_scale, dReal angular_scale);
    void dWorldQuickStep(dWorldID, dReal stepsize);
    void dWorldStep(dWorldID world, dReal stepsize);

    // Spaces and Geoms (Collision)
    dSpaceID dHashSpaceCreate(dSpaceID space);
    void dSpaceDestroy(dSpaceID);
    dGeomID dCreatePlane(dSpaceID space, dReal a, dReal b, dReal c, dReal d);
    dGeomID dCreateSphere(dSpaceID space, dReal radius);
    void dSpaceCollide(dSpaceID space, void *data, void (*callback)(void *data, dGeomID o1, dGeomID o2));
    void dGeomDestroy(dGeomID);

    // Bodies (Physics)
    dBodyID dBodyCreate(dWorldID);
    void dGeomSetBody(dGeomID geom, dBodyID body);
    void dBodySetPosition(dBodyID, dReal x, dReal y, dReal z);
    void dBodySetLinearVel(dBodyID, dReal x, dReal y, dReal z);
    void dBodySetAngularVel(dBodyID, dReal x, dReal y, dReal z);
    const dReal *dBodyGetPosition(dBodyID);
    const dReal *dBodyGetRotation(dBodyID);
    const dReal *dBodyGetLinearVel(dBodyID);
    const dReal *dBodyGetAngularVel(dBodyID);
    void dBodyDestroy(dBodyID);
    
    // Mass
    void dMassSetSphereTotal(dMass*, dReal total_mass, dReal radius);
    void dBodySetMass(dBodyID, const dMass* mass);

    // Joints
    dJointGroupID dJointGroupCreate(int max_size);
    void dJointGroupDestroy(dJointGroupID);
    void dJointGroupEmpty(dJointGroupID);
    int dCollide(dGeomID o1, dGeomID o2, int flags, dContactGeom *contact, int skip);
    dJointID dJointCreateContact(dWorldID, dJointGroupID, const dContact*);
    void dJointAttach(dJointID, dBodyID body1, dBodyID body2);
    
    // Geoms
    dBodyID dGeomGetBody(dGeomID geom);
    dTriMeshDataID dGeomTriMeshDataCreate();
    void dGeomTriMeshDataBuildSingle(dTriMeshDataID g, 
                                     const void* Vertices, int VertexStride, int VertexCount, 
                                     const void* Indices, int IndexCount, int TriStride);
    void dGeomPlaneSetParams(dGeomID plane, dReal a, dReal b, dReal c, dReal d);

    // TriMeshes
    dGeomID dCreateTriMesh(dSpaceID space, dTriMeshDataID Data,
                           void* Callback, void* ArrayCallback, void* RayCallback);
    void dGeomTriMeshDataPreprocess(dTriMeshDataID g);
    int dGeomTriMeshGetTriangleCount(dGeomID);
    void dGeomTriMeshDataDestroy(dTriMeshDataID);

    typedef void (*dMessageFunction)(int errnum, const char *msg, void *ap);
    void dSetErrorHandler(dMessageFunction fn);
    void dSetDebugHandler(dMessageFunction fn);
    void dSetMessageHandler(dMessageFunction fn);

    int vsnprintf(char *buf, size_t size, const char *fmt, void *ap);
    int _vsnprintf(char *buf, size_t size, const char *fmt, void *ap);
  ]]
end, ...)

local ode = ffi_fix.load("libode")
local world, space, contact_group, shader, walls

local die_r = 64
local fall_h = 128
local die_r_meters = .5

local to_physics = die_r_meters / die_r
local fall_h_meters = fall_h * to_physics

local camera_distance = 400

local to_screen = function(model)
  local perspective = camera_distance / (camera_distance - model[12])
  local w, h = love.graphics.getDimensions()
  local x = w/2 + (model[4] / to_physics) * perspective
  local y = h/2 + (model[8] / to_physics) * perspective
  return x, y
end

rolling.init = function()
  ode.dInitODE()
  world = ode.dWorldCreate()
  ode.dWorldSetGravity(world, 0, 0, -9.81)
  ode.dWorldSetDamping(world, .005, .02)
  space = ode.dHashSpaceCreate(nil)
  contact_group = ode.dJointGroupCreate(0)
  ode.dCreatePlane(space, 0, 0, 1, 0)

  local vsnprintf = ffi.os == "Windows" and ffi.C._vsnprintf or ffi.C.vsnprintf
  local format_ode_msg = function(msg, ap)
    local buf = ffi.new("char[1024]")
    vsnprintf(buf, 1023, msg, ap)
    buf[1023] = 0
    return ffi.string(buf)
  end

  ode.dSetDebugHandler(ffi.cast("dMessageFunction", function() end))
  ode.dSetMessageHandler(ffi.cast("dMessageFunction", function() end))
  ode.dSetMessageHandler(ffi.cast("dMessageFunction", function(errnum, msg, ap)
    Log.error("ODE error %s: %s", errnum, format_ode_msg(msg, ap))
  end))

  local w, h = love.graphics.getDimensions()
  walls = {
    ode.dCreatePlane(space, 1, 0, 0, 0),
    ode.dCreatePlane(space, -1, 0, 0, -w * to_physics),
    ode.dCreatePlane(space, 0, 1, 0, 0),
    ode.dCreatePlane(space, 0, -1, 0, -h * to_physics),
  }

  local vec4 = function(hexstr)
    local v = Vector.hex(hexstr)
    return ("vec4(%.2f, %.2f, %.2f, %.2f)"):format(v.r, v.g, v.b, v.a or 1)
  end

  local shader_code = ([[
    #if defined(GL_ES) && __VERSION__ < 300
      #extension GL_OES_standard_derivatives : enable
    #endif

    uniform mat4 model;
    uniform mat4 view;
    uniform mat4 projection;
    uniform float highlighted_face;
    uniform float highlighted_t;
    uniform float highlighted_duration;

    varying vec3 v_barycentric;
    varying float v_is_highlighted;

    #ifdef VERTEX
    attribute vec3 VertexBarycentric;
    attribute float FaceI;

    vec4 position(mat4 transform_projection, vec4 vertex_position) {
      v_barycentric = VertexBarycentric;
      v_is_highlighted = FaceI == highlighted_face ? 1. : 0.;
      return projection * view * model * vertex_position;
    }
    #endif

    #ifdef PIXEL
    vec4 effect(vec4 color, Image tex, vec2 texture_coords, vec2 screen_coords) {
      vec4 it = Texel(tex, texture_coords) * color;
      vec3 pixel_thickness = fwidth(v_barycentric);
      const vec4 number_color = vec4(.93, .93, .93, 1);

      if (any(lessThan(v_barycentric, pixel_thickness / 2))) return %COLOR_LINE%;
      if (1 - it.r < .01 && it.g < .01 && it.b < .01) return %COLOR_MAIN%;
      if (abs(v_is_highlighted - 1.) <= 0.45) {
        vec3 v = distance(number_color, it) <= .01 ? vec3(.97, .90, .70) : it.rgb;
        const vec3 luminance_factor = vec3(0.2126, 0.7152, 0.0722);
        vec3 grayscale = vec3(dot(v, luminance_factor));
        float k = 1 + .5 * highlighted_t / highlighted_duration;
        return vec4(mix(grayscale, v, k), 1);
      }
      return it;
    }
    #endif
  ]])
    :gsub("%%COLOR_LINE%%", vec4("#ededed"))
    :gsub("%%COLOR_MAIN%%", vec4("#943ca6"))
  shader = love.graphics.newShader(shader_code)
end

if hot_reload.is_reloading then rolling.init() end

local collision_mode do
  local dContactBounce = 0x0004
  local dContactApprox1 = 0x3000
  local dContactRolling = 0x2000
  collision_mode = bit.bor(dContactBounce, dContactApprox1, dContactRolling)
end

local collision_callback = ffi.cast("void (*)(void *, dGeomID, dGeomID)", function(data, a, b)
  local contacts = ffi.new("dContact[4]")
  local contacts_n = ode.dCollide(a, b, 4, contacts[0].geom, ffi.sizeof("dContact"))

  for i = 0, contacts_n - 1 do
    local contact = contacts[i]
    contact.surface.mode = collision_mode
    contact.surface.mu = 0.6  -- plastic on wood
    contact.surface.bounce = .35
    contact.surface.bounce_vel = .1
    contact.surface.rho = .01
    contact.surface.rho2 = .01
    contact.surface.rhoN = .01

    local joint = ode.dJointCreateContact(world, contact_group, contact)
    ode.dJointAttach(joint, ode.dGeomGetBody(a), ode.dGeomGetBody(b))
  end
end)

local update_model = function(model, pos, rot)
  local w, h = love.graphics.getDimensions()
  local half_w = w * to_physics / 2
  local half_h = h * to_physics / 2

  model[1] = rot[0]
  model[2] = rot[1]
  model[3] = rot[2]

  model[5] = rot[4]
  model[6] = rot[5]
  model[7] = rot[6]

  model[9] = rot[8]
  model[10] = rot[9]
  model[11] = rot[10]

  model[4] = pos[0] - half_w
  model[8] = pos[1] - half_h
  model[12] = pos[2]
end

--- @param scene rolling.scene
--- @param dt number
local update_physics = function(scene, dt)
  ode.dSpaceCollide(space, nil, collision_callback)
  ode.dWorldStep(world, dt)
  ode.dJointGroupEmpty(contact_group)
  for _, die in ipairs(scene.dice) do
    die.pos = ode.dBodyGetPosition(die.body)
    die.rot = ode.dBodyGetRotation(die.body)

    update_model(die.model, die.pos, die.rot)
  end
end

jit.off(update_physics)

----------------------------------------------------------------------------------------------------
-- [SECTION] Dice
----------------------------------------------------------------------------------------------------

local dice_texture = love.graphics.newImage("engine/assets/textures/dice.png")

local d4 do
  local top_y = 1.4
  local eq_y = -0.3
  local bot_y = -1.0
  local r = 0.8

  d4 = {
    vertices = {
      { 0, top_y,  0},
      { r,  eq_y,  0},
      { 0,  eq_y,  r},
      {-r,  eq_y,  0},
      { 0,  eq_y, -r},
      { 0, bot_y,  0},
    },

    texture_vertices = {
      {3,  3},
      {15, 3},
      {9, 21},
      {21, 21},
      {27, 3},
      {33, 21},
      {1, 1},
    },

    faces = {
      {1, 3, 2, 3, 1, 2},
      {1, 2, 5, 2, 4, 3},
      {1, 4, 3, 4, 2, 5},
      {1, 5, 4, 5, 6, 4},

      {6, 2, 3, 7, 7, 7},
      {6, 5, 2, 7, 7, 7},
      {6, 3, 4, 7, 7, 7},
      {6, 4, 5, 7, 7, 7},
    },

    face_values = {1, 2, 3, 4, 1, 2, 3, 4},
  }

  local max_len = math.max(top_y, math.sqrt(r * r + eq_y * eq_y), math.abs(bot_y))
  local k = die_r_meters / max_len

  d4.ode_vertices = ffi.new("float[?]", #d4.vertices * 4)
  for i, vertex in ipairs(d4.vertices) do
    d4.ode_vertices[(i - 1) * 4]     = vertex[1] * k
    d4.ode_vertices[(i - 1) * 4 + 1] = vertex[2] * k
    d4.ode_vertices[(i - 1) * 4 + 2] = vertex[3] * k
    d4.ode_vertices[(i - 1) * 4 + 3] = 0
  end

  d4.ode_indices = ffi.new("int[?]", #d4.faces * 3)
  for i, face in ipairs(d4.faces) do
    d4.ode_indices[(i - 1) * 3]     = face[1] - 1
    d4.ode_indices[(i - 1) * 3 + 1] = face[2] - 1
    d4.ode_indices[(i - 1) * 3 + 2] = face[3] - 1
  end

  local barycentrics = {
    {1, 0, 0},
    {0, 1, 0},
    {0, 0, 1},
  }

  local tw, th = dice_texture:getDimensions()

  d4.mesh_vertices = Table.new(#d4.faces * 3, 0)
  for face_i, face in ipairs(d4.faces) do
    for i = 1, 3 do
      local triangle_index = face[i]
      local b = barycentrics[i]
      local vertex = d4.vertices[triangle_index]
      local texture_vertex = d4.texture_vertices[face[i + 3] or triangle_index]
      table.insert(d4.mesh_vertices, {
        k * vertex[1],
        k * vertex[2],
        k * vertex[3],
        (texture_vertex[1] - .5) / tw,
        (texture_vertex[2] - .5) / th,
        b[1], b[2], b[3],
        face_i,
      })
    end
  end
end

local F = (1 + math.sqrt(5)) / 2  -- Golden ratio
local d20 do
  d20 = {
    vertices = {
      {-1,  F,  0},
      {1,  F,  0},
      {-1, -F,  0},
      {1, -F,  0},
      {0, -1,  F},
      {0,  1,  F},
      {0, -1, -F},
      {0,  1, -F},
      {F,  0, -1},
      {F,  0,  1},
      {-F,  0, -1},
      {-F,  0,  1}
    },

    texture_vertices = {
      {46, 83},
      {55, 68},
      {100, 83},
      {82, 53},
      {91, 68},
      {100, 53},
      {82, 83},
      {64, 83},
      {73, 68},
      {64, 53},
      {73, 98},
      {118, 83},

      {109, 68},
      {37, 68},
      {127, 68},
      {28, 83},
      {55, 98},
      {91, 98},
    },

    faces = {  -- 3 vertices, 3 texture vertices (optional)
      {12, 11, 3, 3, 18, 7},
      {2, 6, 10, 5, 6, 13},
      {11, 8, 7, 8, 11, 7},
      {4, 10, 5, 5, 9, 4},
      {6, 12, 5, 12, 13, 15},
      {4, 7, 9, 5, 7, 9},
      {1, 11, 12, 17, 8, 1},
      {8, 2, 9},
      {4, 3, 7, 5, 3, 7},
      {1, 2, 8, 2, 8, 1},
      {4, 5, 3, 3, 5, 13},
      {1, 6, 2, 1, 14, 2},
      {3, 5, 12, 3, 13, 12},
      {4, 9, 10, 9, 10, 4},
      {1, 12, 6, 1, 16, 14},
      {9, 7, 8, 8, 9, 7},
      {1, 8, 11, 17, 8, 11},
      {5, 10, 6, 5, 4, 6},
      {7, 3, 11, 7, 18, 11},
      {10, 9, 2},
    },
  }

  local k = .5 / math.sqrt(1 + F * F)
  d20.ode_vertices = ffi.new("float[?]", #d20.vertices * 4)
  for i, vertex in ipairs(d20.vertices) do
    d20.ode_vertices[(i - 1) * 4] = vertex[1] * k
    d20.ode_vertices[(i - 1) * 4 + 1] = vertex[2] * k
    d20.ode_vertices[(i - 1) * 4 + 2] = vertex[3] * k
    d20.ode_vertices[(i - 1) * 4 + 3] = 0
  end

  d20.ode_indices = ffi.new("int[?]", #d20.faces * 3)
  for i, face in ipairs(d20.faces) do
    d20.ode_indices[(i - 1) * 3] = face[1] - 1
    d20.ode_indices[(i - 1) * 3 + 1] = face[2] - 1
    d20.ode_indices[(i - 1) * 3 + 2] = face[3] - 1
  end

  local barycentrics = {
    {1, 0, 0},
    {0, 1, 0},
    {0, 0, 1},
  }

  local tw, th = dice_texture:getDimensions()

  local N = die_r_meters / math.sqrt(1 + F*F)
  d20.mesh_vertices = Table.new(#d20.faces * 3, 0)
  for face_i, face in ipairs(d20.faces) do
    for i = 1, 3 do
      local triangle_index = face[i]
      local b = barycentrics[i]
      local vertex = d20.vertices[triangle_index]
      local texture_vertex = d20.texture_vertices[face[i + 3] or triangle_index]
      table.insert(d20.mesh_vertices, {
        N * vertex[1],
        N * vertex[2],
        N * vertex[3],
        (texture_vertex[1] - .5) / tw,
        (texture_vertex[2] - .5) / th,
        b[1], b[2], b[3],
        face_i,
      })
    end
  end
end

local d = {
  [4] = d4,
  [20] = d20,
}

local default_mesh_format = {
  {"VertexPosition", "float", 3},
  {"VertexTexCoord", "float", 2},
  {"VertexBarycentric", "float", 3},
  {"FaceI", "float", 1},
}

--- @param list rolling.die[]
--- @param prototype rolling.prototype
--- @return rolling.die
local add_d = function(list, prototype)
  local mesh = love.graphics.newMesh(default_mesh_format, prototype.mesh_vertices, "triangles", "static")
  mesh:setTexture(dice_texture)

  local body = ode.dBodyCreate(world)
  local w, h = love.graphics.getDimensions()

  if #list == 0 then
    ode.dBodySetPosition(
      body,
      w/2 * to_physics,
      h/2 * to_physics,
      fall_h_meters
    )
  else
    local prev = ode.dBodyGetPosition(list[#list].body)
    ode.dBodySetPosition(
      body,
      w/2 * to_physics,
      h/2 * to_physics,
      prev[2] + die_r_meters * 1.5
    )
  end

  local v = Vector.one:rotate(Random.float(0, 2 * math.pi)):mul_mut(Random.float(30, 50))
  ode.dBodySetLinearVel(body, v.x, v.y, 0)
  ode.dBodySetAngularVel(
    body,
    Random.float(math.pi, 3 * math.pi),
    Random.float(math.pi, 3 * math.pi),
    Random.float(math.pi, 3 * math.pi)
  )

  local mass = ffi.new("dMass")
  ode.dMassSetSphereTotal(mass, 1.0, die_r_meters)
  ode.dBodySetMass(body, mass)
  local tri_data = ode.dGeomTriMeshDataCreate()
  ode.dGeomTriMeshDataBuildSingle(
    tri_data, prototype.ode_vertices, 4 * ffi.sizeof("float"), #prototype.vertices,
    prototype.ode_indices, #prototype.faces * 3, 3 * ffi.sizeof("int")
  )
  ode.dGeomTriMeshDataPreprocess(tri_data)
  local die_geom = ode.dCreateTriMesh(space, tri_data, nil, nil, nil)
  ode.dGeomSetBody(die_geom, body)

  local model = {
    1, 0, 0, 0,
    0, 1, 0, 0,
    0, 0, 1, 0,
    0, 0, 0, 1,
  }

  local pos = ode.dBodyGetPosition(body)
  local rot = ode.dBodyGetRotation(body)
  update_model(model, pos, rot)

  local result = {
    mesh = mesh,
    body = body,
    geom = die_geom,
    tri_data = tri_data,

    model = model,
    pos = pos,
    rot = rot,

    prototype = prototype,
  }
  table.insert(list, result)
  return result
end

--- @param die rolling.die
local remove_d = function(die)
  ode.dBodyDestroy(die.body)
  ode.dGeomDestroy(die.geom)
  ode.dGeomTriMeshDataDestroy(die.tri_data)

  die.body = nil
  die.geom = nil
  die.tri_data = nil
end

--- @param die rolling.die
--- @return number
local get_face = function(die)
  local key_min = math.huge
  local face_i = 10
  local rot = die.rot
  for i, face in ipairs(die.prototype.faces) do
    local a = V(unpack(die.prototype.vertices[face[1]]))
    local b = V(unpack(die.prototype.vertices[face[2]]))
    local c = V(unpack(die.prototype.vertices[face[3]]))

    local ab = b - a
    local ac = c - a

    local n = ab:cross(ac)

    -- Rotation matrix =
    -- [ rot[0]  rot[1]  rot[2]  ]
    -- [ rot[4]  rot[5]  rot[6]  ]
    -- [ rot[8]  rot[9]  rot[10] ]

    local nx = rot[0] * n.x + rot[1] * n.y + rot[2] * n.z
    local ny = rot[4] * n.x + rot[5] * n.y + rot[6] * n.z
    local nz = rot[8] * n.x + rot[9] * n.y + rot[10] * n.z

    if nz > 0 then
      local key = math.abs(nx) + math.abs(ny)
      if key < key_min then
        key_min = key
        face_i = i
      end
    end
  end
  local map = die.prototype.face_values
  return map and map[face_i] or face_i
end

----------------------------------------------------------------------------------------------------
-- [SECTION] Graphics
----------------------------------------------------------------------------------------------------

local value_prev, value_animation_t0
local bonuses_n_prev, bonus_animation_t0
local result_prev, result_animation_t0

local POP_DURATION = .5
local BONUS_MAX_W = 500
local BONUS_MAX_H = 50

--- @param scene rolling.scene
--- @param dt number
local update_graphics = function(scene, dt)
  local prev_color = {love.graphics.getColor()}
  love.graphics.setColor(0, 0, 0, .5)
  love.graphics.rectangle("fill", 0, 0, love.graphics.getDimensions())
  love.graphics.setColor(prev_color)

  ui.start_alignment("center")
  ui.start_frame(0, 50)
    ui.start_font(64)
      local skill_name = translation.skills[scene.to_check] or translation.abilities[scene.to_check]
      ui.text(skill_name:utf_capitalize())
    ui.finish_font()

    ui.offset(0, 40)

    ui.start_font(100)
      if scene.current_value then
        ui.text("  /%s", scene.dc)
      else
        ui.text(scene.dc)
      end
    ui.finish_font()

    ui.offset(0, 40)

    ui.start_font(40)
      for _, dice in ipairs(scene.roll.parts) do
        if dice.sides_n == 1 then
          if dice.comment then
            ui.text("%+d: %s", dice.dice_n, dice.comment:utf_capitalize())
          else
            ui.text("%+d", dice.dice_n)
          end
        end
      end
    ui.finish_font()
  ui.finish_frame()
  ui.finish_alignment()

  local prev_shader = love.graphics.getShader()
  love.graphics.setShader(shader)
  local prev_canvas = love.graphics.getCanvas()
  love.graphics.setCanvas(scene.canvas_pair)
  love.graphics.setDepthMode("less", true)
  love.graphics.clear()

  for _, die in ipairs(scene.dice) do
    shader:send("model", "row", die.model)
    love.graphics.draw(die.mesh)
  end

  love.graphics.setDepthMode("always", false)
  love.graphics.setShader(prev_shader)
  love.graphics.setCanvas(prev_canvas)

  love.graphics.draw(scene.canvas_pair[1])

  if scene.current_value then
    ui.start_frame(-170, 145, nil, 100)
    ui.start_alignment("center", "center")
      if value_prev ~= scene.current_value then
        value_animation_t0 = love.timer.getTime()
      end

      local font_size = 100
      if value_animation_t0 then
        local rt = love.timer.getTime() - value_animation_t0
        if rt > POP_DURATION then
          value_animation_t0 = nil
        else
          font_size = font_size + (1 - rt / POP_DURATION) * 50
        end
      end

      ui.start_color(colors.yellow)
      ui.start_font(font_size)
        ui.text("%02d", scene.current_value)
      ui.finish_font()
      ui.finish_color()
    ui.finish_alignment()
    ui.finish_frame()
  end

  if scene.result == nil then
    ui.start_color(colors.yellow)
    ui.start_wrapping(false)
      local bonuses_n = #scene.bonuses
      if bonuses_n ~= bonuses_n_prev then
        bonus_animation_t0 = love.timer.getTime()
      end

      local rt
      if bonus_animation_t0 then
        rt = love.timer.getTime() - bonus_animation_t0
        if rt > POP_DURATION then
          bonus_animation_t0 = nil
        end
      end

      for i, bonus in ipairs(scene.bonuses) do
        local x, y = unpack(bonus.position)
        local font_size = bonus.font_size or 40
        if i == bonuses_n and bonus_animation_t0 then
          font_size = font_size + font_size/2 * (1 - rt/POP_DURATION)
        end

        ui.start_frame(x, y, BONUS_MAX_W)
        ui.start_font(font_size)
          ui.text(bonus.text)
        ui.finish_font()
        ui.finish_frame()

        bonus.position = bonus.position + V(0, -50) * dt
      end
    ui.finish_wrapping()
    ui.finish_color()
  else
    if result_prev ~= scene.result then
      result_animation_t0 = love.timer.getTime()
    end

    local font_size, growth
    if love.graphics.getWidth() < 1280 then
      font_size = 100
      growth = 30
    else
      font_size = 150
      growth = 50
    end

    if result_animation_t0 then
      local rt = love.timer.getTime() - result_animation_t0
      if rt > POP_DURATION then
        result_animation_t0 = nil
      else
        font_size = font_size + growth * (1 - rt/POP_DURATION)
      end
    end

    ui.start_frame()
    ui.start_alignment("center", "center")
    ui.start_font(font_size)
    ui.start_wrapping(false)
      if scene.crit_type == "nat_20" then
        ui.text("КРИТИЧЕСКИЙ УСПЕХ")
      elseif scene.crit_type == "nat_1" then
        ui.text("КРИТИЧЕСКИЙ ПРОВАЛ")
      elseif scene.result then
        ui.text("УСПЕХ")
      else
        ui.text("ПРОВАЛ")
      end
    ui.finish_wrapping()
    ui.finish_font()
    ui.finish_alignment()
    ui.finish_frame()
  end

  value_prev = scene.current_value
  bonuses_n_prev = #scene.bonuses
  result_prev = scene.result
end

----------------------------------------------------------------------------------------------------
-- [SECTION] API
----------------------------------------------------------------------------------------------------

--- @param this_roll d.roll
--- @return boolean
rolling.can_handle = function(this_roll)
  if #this_roll.reroll > 0 then return false end

  local at_least_one_dice = false
  for _, part in ipairs(this_roll.parts) do
    if part.sides_n > 1 then
      at_least_one_dice = true
      if part.dice_n ~= 1 then return false end
      if part.sides_n ~= 20 and part.sides_n ~= 4 then return false end
    end
  end

  if not at_least_one_dice then return false end

  return true
end

--- @async
--- @param this_roll d.roll
--- @param to_check ability|skill
--- @param dc integer
--- @return boolean
rolling.check = function(this_roll, to_check, dc)
  local t
  value_prev = nil
  bonuses_n_prev = nil
  result_prev = nil

  local w, h = love.graphics.getDimensions()

  local aspect = w / h
  local near, far = 1, 10000
  local f = (2 * camera_distance) / (h * to_physics)
  local projection = {
    f / aspect, 0, 0, 0,
    0, f, 0, 0,
    0, 0, (far + near) / (near - far), (2 * far * near) / (near - far),
    0, 0, -1, 0,
  }

  local view = {
    1, 0, 0, 0,
    0, 1, 0, 0,
    0, 0, 1, -camera_distance,
    0, 0, 0, 1,
  }

  shader:send("projection", "row", projection)
  shader:send("view", "row", view)
  shader:send("highlighted_face", 0)

  local die_canvas = love.graphics.newCanvas(w, h)
  local depth_canvas = love.graphics.newCanvas(w, h, {format = "depth16", readable = false})

  --- @type rolling.scene
  local scene = {
    dice = {},
    canvas_pair = {die_canvas, depthstencil = depth_canvas},
    to_check = to_check,
    dc = dc,
    bonuses = {},
    roll = this_roll,
  }

  --- @type table<d.dice, rolling.die[]>
  local dice_matching = {}
  for _, dice in ipairs(this_roll.parts) do
    if dice.sides_n > 1 then
      local prototype = assert(d[dice.sides_n])
      local match = {add_d(scene.dice, prototype)}
      if dice.advantage ~= 0 then
        table.insert(match, add_d(scene.dice, prototype))
      end
      dice_matching[dice] = match
    end
  end

  local SPACING = 2.5 * die_r
  for i, object in ipairs(scene.dice) do
    local pos = {
      [0] = (w/2 + (i - 1/2 - #scene.dice/2) * SPACING) * to_physics,
      h/2 * to_physics,
      camera_distance/2,
    }

    local l = math.sqrt(3 * F + 2)
    local c = 1 / l
    local s = F * F / l
    local rot = {
      [0] = 0,  [1] = 0,  [2] = -1,
      [4] = -c, [5] = s,  [6] = 0,
      [8] = s,  [9] = c,  [10] = 0,
    }

    update_model(object.model, pos, rot)
  end

  -- START SCREEN --
  local started = false
  while not started do
    local dt = coroutine.yield()
    update_graphics(scene, dt)

    w, h = love.graphics.getDimensions()
    ui.start_frame(0, h - 200)
    ui.start_font(64)
    ui.start_alignment("center")
      if ui.choice({"БРОСИТЬ"}) or ui.keyboard("return") then
        started = true
      end
    ui.finish_alignment()
    ui.finish_font()
    ui.finish_frame()
  end

  w, h = love.graphics.getDimensions()
  ode.dGeomPlaneSetParams(walls[2], -1, 0, 0, -w * to_physics)
  ode.dGeomPlaneSetParams(walls[4], 0, -1, 0, -h * to_physics)
  scene.current_value = 0

  local skipping = false
  local handle_skipping = function()
    if ui.mousedown_anywhere(1) or ui.keyboard("space", "return") then
      skipping = true
    end
  end

  -- DICE ROLLING ITSELF --
  local elapsed = 0
  while elapsed < 30 do
    local dt
    if skipping then
      dt = 1/60
    else
      dt = coroutine.yield()
      update_graphics(scene, dt)
      handle_skipping()
    end
    update_physics(scene, dt)
    elapsed = elapsed + dt

    for _, die in ipairs(scene.dice) do
      local linear_v = ode.dBodyGetLinearVel(die.body)
      local angular_v = ode.dBodyGetAngularVel(die.body)
      if math.abs(linear_v[0]) + math.abs(linear_v[1]) + math.abs(linear_v[2]) > .001
        or math.abs(angular_v[0]) + math.abs(angular_v[1]) + math.abs(angular_v[2]) > .05
      then
        goto continue
      end
    end
    do break end
    ::continue::
  end

  skipping = false

  -- DICE RESULTS ANIMATION --
  local main_die_center
  local repr = ""
  for dice_i, dice in ipairs(this_roll.parts) do
    if dice.sides_n <= 1 then goto continue end

    local die_results = {}
    local die_centers = {}
    for _, object in ipairs(dice_matching[dice]) do
      table.insert(die_results, get_face(object))
      table.insert(die_centers, V(to_screen(object.model)))
    end

    local part_result = die_results[1]
    local die_center = die_centers[1]
    if dice.advantage > 0 then
      if die_results[2] > part_result then
        part_result = die_results[2]
        die_center = die_centers[2]
      end
    elseif dice.advantage < 0 then
      if die_results[2] < part_result then
        part_result = die_results[2]
        die_center = die_centers[2]
      end
    end

    main_die_center = die_center

    local ADVANTAGE_CHAR = "↑"
    local DISADVANTAGE_CHAR = "↓"

    if dice_i > 1 then repr = repr.." + " end
    repr = repr..part_result.." (d"..dice.sides_n
    if dice.advantage > 0 then repr = repr..ADVANTAGE_CHAR end
    if dice.advantage < 0 then repr = repr..DISADVANTAGE_CHAR end
    if dice.comment then
      repr = repr..", "..dice.comment
    end
    repr = repr..")"

    if dice_i == 1 then
      if part_result == 20 then
        scene.crit_type = "nat_20"
        scene.result = true
        break
      elseif part_result == 1 then
        scene.crit_type = "nat_1"
        scene.result = false
        break
      end
    end

    scene.current_value = scene.current_value + part_result

    do
      local bonus = {
        text = tostring(part_result),
        position = die_center,
      }
      if dice_i == 1 then
        bonus.font_size = 60
      else
        bonus.text = "+"..bonus.text
        if dice.comment then
          bonus.text = bonus.text.." ("..dice.comment..")"
        end
      end
      table.insert(scene.bonuses, bonus)
    end

    if not skipping then
      t = love.timer.getTime()
      while love.timer.getTime() - t < 1 do
        local dt = coroutine.yield()
        update_graphics(scene, dt)
        handle_skipping()
      end
    end
    ::continue::
  end

  -- BONUSES ANIMATION --
  if not scene.crit_type then
    for _, dice in ipairs(this_roll.parts) do
      if dice.sides_n ~= 1 then goto continue end
      scene.current_value = scene.current_value + dice.dice_n

      local text
      if dice.comment then
        text = ("%+d: %s"):format(dice.dice_n, dice.comment:utf_capitalize())
      else
        text = ("%+d"):format(dice.dice_n)
      end
      local bonus = {text = text}

      local sw, sh = love.graphics.getDimensions()
      for _ = 1, 10 do
        bonus.position = V(
          Math.clamp(0, main_die_center.x + Random.float(-100, 100), sw - BONUS_MAX_W),
          Math.clamp(0, main_die_center.y + Random.float(-100, 100), sh - BONUS_MAX_H)
        )
        for _, existing_bonus in ipairs(scene.bonuses) do
          if math.abs(bonus.position.x - existing_bonus.position.x) <= BONUS_MAX_W
            and math.abs(bonus.position.y - existing_bonus.position.y) <= BONUS_MAX_H
          then
            goto continue_inner
          end
        end
        do break end
        ::continue_inner::
      end

      table.insert(scene.bonuses, bonus)

      if dice.dice_n < 0 then
        repr = repr.." - "..math.abs(dice.dice_n)
      else
        repr = repr.." + "..dice.dice_n
      end
      if dice.comment then
        repr = repr.." ("..dice.comment..")"
      end

      if not skipping then
        t = love.timer.getTime()
        while love.timer.getTime() - t < 1 do
          local dt = coroutine.yield()
          update_graphics(scene, dt)
          handle_skipping()
        end
      end

      ::continue::
    end

    scene.result = scene.current_value >= dc
  end

  Log.debug("%s = %s", repr, scene.current_value)

  local value
  if scene.crit_type == "nat_20" then
    value = "20!"
  elseif scene.crit_type == "nat_1" then
    value = "1!"
  else
    value = scene.current_value
  end
  Log.debug(
    "%s %s/%s (%s) | Ability check",
    to_check:utf_sub(1, 3):utf_upper(),
    value,
    dc,
    scene.result and "+" or "-"
  )

  -- RESULT ANIMATION --
  t = love.timer.getTime()
  while love.timer.getTime() - t < 2 do
    update_graphics(scene, coroutine.yield())
  end

  for _, object in ipairs(scene.dice) do
    remove_d(object)
  end
  return scene.result
end

hot_reload.mark_as_containing_assets(rolling, ...)
Ldump.mark(rolling, {}, ...)
return rolling
