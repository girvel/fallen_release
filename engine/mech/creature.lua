local translation = require("engine.tech.translation")
local xp = require("engine.mech.xp")
local health = require "engine.mech.health"
local abilities = require "engine.mech.abilities"
local sound     = require "engine.tech.sound"
local creature = {}


--- @class _creature_methods
creature.methods = {}

--- @param entity table
creature.mix_in = function(entity)
  Table.assert_fields(entity, {"base_abilities", "level"})
  if entity.hp then
    Error("Do not pass entity with .hp initialized to creature.mix_in, it uses a long rest during "
      .."initialization => health is reset; entity: %s", entity)
  end

  if entity.resources == nil then entity.resources = {} end
  if entity.inventory == nil then entity.inventory = {} end
  if entity.perks == nil then entity.perks = {} end
  if entity.conditions == nil then entity.conditions = {} end
  if entity.transparent_flag == nil then entity.transparent_flag = true end
  if entity.creature_flag == nil then entity.creature_flag = true end
  if entity.moving_flag == nil then entity.moving_flag = true end
  if entity.xp == nil then entity.xp = 0 end
  if entity.sounds == nil then
    entity.sounds = {
      hit = sound.multiple("engine/assets/sounds/hit/body", .3),
    }
  end

  Table.extend(entity, creature.methods)

  entity:rest("full")
  entity:rotate(entity.direction or Vector.right)
end

--- @param entity table
creature.mix_in_perks = function(entity)
  if entity.inventory == nil then entity.inventory = {} end
  if entity.perks == nil then entity.perks = {} end
  if entity.conditions == nil then entity.conditions = {} end
  entity.modify = creature.methods.modify
  entity.add_condition = creature.methods.add_condition
end

--- @alias creature_modification
--- | '"resources"'
--- | '"max_hp"'
--- | '"ability_score"'
--- | '"skill_modifier"'
--- | '"attack_roll"'
--- | '"damage_roll"'
--- | '"opportunity_attack_trigger"'
--- | '"initiative_roll"'
--- | '"armor"'
--- | '"dex_armor_bonus"'
--- | '"activation"'
--- | '"hp"'
--- | '"incoming_damage"'
--- | '"incoming_attack_roll"'
--- | '"incoming_is_critical"'
--- | '"outgoing_damage"'
--- | '"saving_throw"'
--- | '"light"'
--- | '"additional_actions"'
--- | '"hit_dice_result"'
--- | '"on_kill"'
--- | '"check_roll"'

--- @param self entity
--- @param modname creature_modification|string
--- @param value any
--- @param ... any
creature.methods.modify = function(self, modname, value, ...)
  modname = "modify_" .. modname
  for _, p in ipairs(self.perks) do
    local mod = p[modname]
    if mod then
      value = mod(p, self, value, ...)
    end
  end

  for _, p in ipairs(self.conditions) do
    local mod = p[modname]
    if mod then
      value = mod(p, self, value, ...)
    end
  end

  for _, it in pairs(self.inventory) do
    if it.perks then
      for _, p in ipairs(it.perks) do
        local mod = p[modname]
        if mod then
          value = mod(p, self, value, ...)
        end
      end
    end
  end

  return value
end

--- @param self entity
--- @param new_condition condition
creature.methods.add_condition = function(self, new_condition)
  local collision_i
  for i, condition in ipairs(self.conditions) do
    if condition.codename == new_condition.codename then
      collision_i = i
      break
    end
  end

  if collision_i then
    table.remove(self.conditions, collision_i)
  end

  table.insert(self.conditions, new_condition)
end

--- @alias rest_type "move"|"short"|"long"|"full"

--- @param self entity
--- @param rest_type rest_type
creature.methods.get_resources = function(self, rest_type)
  local result = {}
  if rest_type == "move" then
    result = {
      actions = 1,
      bonus_actions = 1,
      reactions = 1,
      movement = 6,
    }
  elseif rest_type == "short" then
    result = {}
  elseif rest_type == "long" then
    result =  {}
  elseif rest_type == "full" then
    return Table.extend(
      self:get_resources("move"),
      self:get_resources("short"),
      self:get_resources("long")
    )
  else
    Error("Unknown rest type %q", rest_type)
  end

  return self:modify("resources", result, rest_type)
end

--- @param self entity
creature.methods.get_max_hp = function(self)
  return math.max(1, self:modify("max_hp", self.max_hp or self.level * self:get_modifier("con")))
end

--- @param self entity
--- @param rest_type rest_type
creature.methods.rest = function(self, rest_type)
  if rest_type == "long" or rest_type == "full" then
    health.set_hp(self, self:get_max_hp())
  end

  Table.extend(self.resources, self:get_resources(rest_type))
end

--- @param self entity
--- @param direction? vector
creature.methods.rotate = function(self, direction)
  if direction then
    self.direction = direction
  else
    direction = self.direction
  end

  for _, item in pairs(self.inventory) do
    item.direction = direction
  end
  if self.animate then
    self:animate()
  end
end

--- Compute armor class; doesn't take priority over .armor
--- @param self entity
creature.methods.get_armor = function(self)
  return self.armor
    or self:modify("armor", 10 + self:modify("dex_armor_bonus", self:get_modifier("dex")))
end

--- @param self entity
--- @param ability_or_skill ability|skill
--- @return number
creature.methods.get_modifier = function(self, ability_or_skill)
  assert(abilities.skill_bases[ability_or_skill] or abilities.set[ability_or_skill])
  local ability = abilities.skill_bases[ability_or_skill] or ability_or_skill
  local score = self:get_score(ability)
  local modifier = abilities.get_modifier(score)
  return self:modify("modifier", modifier, ability_or_skill)
end

--- @param self entity
--- @param ability ability
--- @return number
creature.methods.get_score = function(self, ability)
  return self:modify(
    "ability_score",
    self.base_abilities[ability],
    ability
  )
end

--- @param self entity
--- @param ability_or_skill ability|skill
--- @return d.roll
creature.methods.get_roll = function(self, ability_or_skill)
  assert(abilities.skill_bases[ability_or_skill] or abilities.set[ability_or_skill])
  local roll = D(20)
  local base_ability = abilities.skill_bases[ability_or_skill] or ability_or_skill
  roll:add_bonus(
    self:get_modifier(base_ability),
    translation.abilities[base_ability]
  )
  return self:modify("check_roll", roll, ability_or_skill)
end

local SUCCESS = sound.multiple("engine/assets/sounds/check_succeeded")
local FAILURE = sound.multiple("engine/assets/sounds/check_failed")

--- @param self entity
--- @param to_check ability|skill
--- @param dc integer difficulty class
--- @return boolean
creature.methods.ability_check_precog = function(self, to_check, dc)
  local result, crit_type = self:get_roll(to_check):roll()
  local success
  if crit_type == "nat_20" then
    success = true
  elseif crit_type == "nat_1" then
    success = false
  else
    success = result >= dc
  end

  Log.debug(
    "%s (%s) %s / %s | Ability check for %s",
    to_check:utf_sub(1, 3):utf_upper(), success and "+" or "-", result, dc, self
  )
  return success
end

--- @param self entity
--- @param success boolean
creature.methods.ability_check_enact = function(self, success)
  local sounds = success and SUCCESS or FAILURE
  sounds:play_at(self.position)
end

--- @param self entity
--- @param to_check ability|skill
--- @param dc integer difficulty class
--- @return boolean
creature.methods.ability_check = function(self, to_check, dc)
  local success = self:ability_check_precog(to_check, dc)
  self:ability_check_enact(success)
  return success
end

--- @param self entity
--- @param to_check ability
--- @param dc integer difficulty class
--- @return boolean
creature.methods.saving_throw = function(self, to_check, dc)
  local roll = self:modify("saving_throw", D(20) + self:get_modifier(to_check), to_check)
  local result = roll:roll()
  local success = result >= dc

  Log.debug(
    "%s (%s) %s / %s | Saving throw for %s",
    to_check:utf_upper(), success and "+" or "-", result, dc, self
  )

  local sounds = success and SUCCESS or FAILURE
  sounds:play_at(self.position)

  return success
end

--- @param self entity
--- @param weapon item?
--- @return integer
creature.methods.get_combat_modifier = function(self, weapon)
  local str = self:get_modifier("str")
  if not weapon then return str end

  if weapon.tags.ranged then
    return self:get_modifier("dex")
  end

  if weapon.tags.finesse then
    return math.max(str, self:get_modifier("dex"))
  end

  return str
end

--- @param self entity
--- @param mod ability
creature.methods.get_spell_dc = function(self, mod)
  return 10 + xp.get_proficiency_bonus(self.level or 1) + self:get_modifier(mod)
end

--- @param self entity
--- @param slot string
--- @return d.roll
creature.methods.get_attack_roll = function(self, slot)
  local weapon = self.inventory[slot]
  local roll = D(20)
    + xp.get_proficiency_bonus(self.level)
    + self:get_combat_modifier(weapon)

  if weapon then
    roll = roll + (weapon.bonus or 0)
  end

  return self:modify("attack_roll", roll, slot)
end

--- @param self entity
--- @param slot string
--- @return d.roll
creature.methods.get_damage_roll = function(self, slot)
  local weapon = self.inventory[slot]  --[[@as item]]
  if not weapon then
    return D.new()
      :add_bonus(1)
      :add_bonus(self:get_modifier("str"), "Сила")
  end

  local roll = weapon.damage_roll:copy()
  if weapon.tags.versatile and not self.inventory.offhand then
    for _, part in ipairs(roll.parts) do
      if part.sides_n ~= 1 then
        part.sides_n = part.sides_n + 2
        break
      end
    end
  end

  if weapon.bonus and weapon.bonus > 0 then
    local COMMENTS = {
      "магическое оружие",
      "редкое оружие",
      "легендарное оружие",
    }

    local comment = COMMENTS[weapon.bonus] or COMMENTS[3]
    roll:add_bonus(weapon.bonus, comment)
  end

  if slot == "hand" or weapon.tags.ranged then
    roll = roll + self:get_combat_modifier(weapon)
  end

  return self:modify("damage_roll", roll, slot)
end

--- @param self entity
creature.methods.get_initiative_roll = function(self)
  return self:modify("initiative_roll", D(20) + self:get_modifier("dex"))
end

--- Whether the entity can use actions at this moment
creature.methods.can_act = function(self)
  return not State.level.locked_entities[self] and not (State.combat and State.combat:get_current() ~= self)
end

--- Whether the entity is free from cutscenes/combat
creature.methods.is_free = function(self)
  return not State.level.locked_entities[self] and not (State.combat and State:in_combat(self))
end

Ldump.mark(creature, {
  {methods = "const"},
}, ...)
return creature
