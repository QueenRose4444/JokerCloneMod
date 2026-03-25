-- We create the config to hold both the toggle and the mode index!
local mod = SMODS.current_mod
mod.config = mod.config or { enabled = true, mode = 1 }

-- Create a global function so Balatro's UI knows what to do when you click the cycle arrows
G.FUNCS.jcmod_change_mode = function(args)
    -- args.to_key gives us the number of the option selected (1 through 5)
    mod.config.mode = args.to_key
end

-- This adds our menu inside Steamodded's mod list
mod.config_tab = function()
    return {
        n = G.UIT.ROOT,
        config = { align = "cm", padding = 0.1, colour = G.C.CLEAR, spacing = 0.2 },
        nodes = {
            {
                n = G.UIT.R,
                config = { align = "cm" },
                nodes = {
                    create_toggle({
                        label = "Enable Mod",
                        ref_table = mod.config,
                        ref_value = "enabled"
                    })
                }
            },
            {
                n = G.UIT.R,
                config = { align = "cm" },
                nodes = {
                    create_option_cycle({
                        label = "Cloning Mode",
                        scale = 0.8,
                        options = {
                            "Fill ALL Slots (Destroys Others)",
                            "Dupe x2 (Keeps Others)",
                            "Dupe x3 (Keeps Others)",
                            "Dupe x4 (Keeps Others)",
                            "Dupe x5 (Keeps Others)"
                        },
                        opt_callback = 'jcmod_change_mode',
                        current_option = mod.config.mode or 1
                    })
                }
            }
        }
    }
end

-- Hook into the game's function for adding cards to your Joker area
local original_add_to_deck = Card.add_to_deck
function Card:add_to_deck(from_debuff)
    -- Run the original base game logic first
    original_add_to_deck(self, from_debuff)
    
    -- Check if mod is enabled
    if not mod.config.enabled then return end

    -- Check if it's a joker and not loaded from a save
    if self.ability.set == 'Joker' and not self.clone_spawned then
        
        -- Tag it so we don't infinitely loop
        self.clone_spawned = true
        
        -- Use Event Manager to queue this action slightly so the game doesn't crash
        G.E_MANAGER:add_event(Event({
            trigger = 'after',
            delay = 0.2, 
            func = function()
                if not G.jokers or not G.jokers.cards then return true end
                
                -- Make sure it actually ended up in our Joker zone!
                if self.area ~= G.jokers then return true end
                
                local current_mode = mod.config.mode or 1
                
                -- ==============================================================
                -- MODE 1: FILL ALL SLOTS (Destroys other jokers)
                -- ==============================================================
                if current_mode == 1 then
                    -- Calculate exactly how many clones we need RIGHT NOW before any dissolve animations mess with the limit!
                    local clones_to_make = G.jokers.config.card_limit - 1
                    
                    local negatives_map = {}
                    local destroyed_count = 0
                    
                    for i = 1, #G.jokers.cards do
                        local other_card = G.jokers.cards[i]
                        if other_card ~= self and not other_card.getting_sliced then
                            destroyed_count = destroyed_count + 1
                            if other_card.edition and other_card.edition.negative then
                                negatives_map[destroyed_count] = true
                            end
                            
                            other_card.getting_sliced = true
                            other_card:start_dissolve()
                        end
                    end
                    
                    G.E_MANAGER:add_event(Event({
                        trigger = 'after',
                        delay = 0.3,
                        func = function()
                            if clones_to_make > 0 then
                                for i = clones_to_make, 1, -1 do
                                    local copy = copy_card(self, nil, nil, nil, self.playing_card)
                                    copy.ability.eternal = true
                                    copy.clone_spawned = true 
                                    
                                    -- If this slot had a negative before, give the negative edition to the new clone
                                    if negatives_map[i] then
                                        copy:set_edition({negative = true}, true, true)
                                    end
                                    
                                    copy:add_to_deck()
                                    G.jokers:emplace(copy, 'front')
                                end
                            end
                            return true
                        end
                    }))
                
                -- ==============================================================
                -- MODE 2+: DUPE SPECIFIC AMOUNT (Keeps other jokers safe!)
                -- ==============================================================
                else
                    -- Mode 2 = 1 extra copy (2 total), Mode 3 = 2 extra copies (3 total), etc.
                    local copies_to_make = current_mode - 1
                    
                    -- We count how many cards are currently in the Joker zone (excluding 'self' if it's there early)
                    local current_jokers = 0
                    for i = 1, #G.jokers.cards do
                        if G.jokers.cards[i] ~= self then
                            current_jokers = current_jokers + 1
                        end
                    end
                    
                    -- Calculate available slots right now (total limit minus the old jokers AND the new one)
                    local available_slots = G.jokers.config.card_limit - (current_jokers + 1)
                    
                    if self.edition and self.edition.negative then
                        available_slots = available_slots + copies_to_make
                    end
                    
                    local actual_copies = math.min(copies_to_make, math.max(0, available_slots))
                    
                    G.E_MANAGER:add_event(Event({
                        trigger = 'after',
                        delay = 0.3,
                        func = function()
                            if actual_copies > 0 then
                                for i = 1, actual_copies do
                                    local copy = copy_card(self, nil, nil, nil, self.playing_card)
                                    copy.clone_spawned = true 
                                    
                                    copy:add_to_deck()
                                    G.jokers:emplace(copy, 'back')
                                end
                            end
                            return true
                        end
                    }))
                end
                
                return true
            end
        }))
    end
end

-- Ensure clones save properly so they don't multiply again when resuming a run
local card_save_ref = Card.save
function Card:save()
    local t = card_save_ref(self)
    t.jcmod_clone_spawned = self.clone_spawned
    return t
end

local card_load_ref = Card.load
function Card:load(t, other_card)
    card_load_ref(self, t, other_card)
    if t.jcmod_clone_spawned then
        self.clone_spawned = true
    end
end


-- ==============================================================
-- BALATRO MULTIPLAYER (MPAPI) CONFIG SYNC
-- Soft dependency: this whole block is skipped if MPAPI isn't
-- loaded, so the mod works fine in singleplayer too.
-- ==============================================================
if MPAPI then

    -- Helper: package just the two primitive values we care about.
    -- Keeping it minimal avoids JSON parse errors on the backend.
    local function jcmod_build_sync_payload()
        return {
            enabled = mod.config.enabled and true or false,  -- force actual bool
            mode    = tonumber(mod.config.mode) or 1
        }
    end

    -- Helper: apply an incoming payload to local config.
    -- Called both on initial join and on reconnect.
    local function jcmod_apply_sync_payload(data)
        if type(data.enabled) == "boolean" then
            mod.config.enabled = data.enabled
        end
        if type(data.mode) == "number" and data.mode >= 1 and data.mode <= 5 then
            mod.config.mode = data.mode
        end
    end

    -- Register our custom network action.
    -- Clients receive this packet and immediately override their local config.
    MPAPI.ACTIONS.register("jcmod_sync_config", function(data)
        -- Only clients should apply an incoming sync; the host sent it.
        if not MPAPI.NETWORK_STATE.is_host then
            jcmod_apply_sync_payload(data)
        end
    end)

    -- When any player joins the lobby, the host broadcasts their config.
    -- This covers the normal join flow BEFORE the run starts.
    MPAPI.EVENTS.on_player_join(function(player_id)
        if MPAPI.NETWORK_STATE.is_host then
            MPAPI.ACTIONS.send("jcmod_sync_config", jcmod_build_sync_payload())
        end
    end)

    -- Re-broadcast on reconnect so a returning player stays in sync mid-run.
    MPAPI.EVENTS.on_player_reconnect(function(player_id)
        if MPAPI.NETWORK_STATE.is_host then
            MPAPI.ACTIONS.send("jcmod_sync_config", jcmod_build_sync_payload())
        end
    end)

end
-- End of MPAPI sync block