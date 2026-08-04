-module(m20260804083021_update_schema).
-moduledoc false.
-behaviour(kura_migration).
-include_lib("kura/include/kura.hrl").
-export([up/0, down/0]).

-spec up() -> [kura_migration:operation()].
up() ->
    [
        {create_table, ~"quest_progress", [
            #kura_column{name = id, type = uuid, primary_key = true, nullable = false},
            #kura_column{
                name = player_id,
                type = uuid,
                nullable = false,
                references = {~"players", id},
                on_delete = cascade
            },
            #kura_column{
                name = quest_id,
                type = uuid,
                nullable = false,
                references = {~"quests", id},
                on_delete = cascade
            },
            #kura_column{name = period_key, type = string, nullable = false},
            #kura_column{name = counter, type = bigint, nullable = false, default = 0},
            #kura_column{name = target, type = bigint, nullable = false},
            #kura_column{name = completed_at, type = utc_datetime},
            #kura_column{name = claimed_at, type = utc_datetime},
            #kura_column{name = inserted_at, type = utc_datetime, nullable = false},
            #kura_column{name = updated_at, type = utc_datetime, nullable = false}
        ]},
        {create_table, ~"quests", [
            #kura_column{name = id, type = uuid, primary_key = true, nullable = false},
            #kura_column{name = quest_key, type = string, nullable = false},
            #kura_column{name = title, type = string, nullable = false},
            #kura_column{name = description, type = text},
            #kura_column{name = counter, type = string, nullable = false},
            #kura_column{name = target, type = bigint, nullable = false},
            #kura_column{name = period, type = string, nullable = false, default = <<"none">>},
            #kura_column{name = reward_currency, type = string},
            #kura_column{name = reward_amount, type = bigint, nullable = false, default = 0},
            #kura_column{name = active, type = boolean, nullable = false, default = true},
            #kura_column{name = metadata, type = jsonb, default = #{}},
            #kura_column{name = inserted_at, type = utc_datetime, nullable = false},
            #kura_column{name = updated_at, type = utc_datetime, nullable = false}
        ]},
        {create_index, ~"quest_progress", [player_id, quest_id, period_key], #{unique => true}},
        {create_index, ~"quest_progress", [player_id, completed_at], #{}},
        {create_index, ~"quests", [quest_key], #{unique => true}},
        {create_index, ~"quests", [counter, active], #{}}
    ].

-spec down() -> [kura_migration:operation()].
down() ->
    [
        {drop_table, ~"quest_progress"},
        {drop_table, ~"quests"},
        {drop_index, ~"quest_progress_player_id_quest_id_period_key_index"},
        {drop_index, ~"quest_progress_player_id_completed_at_index"},
        {drop_index, ~"quests_quest_key_index"},
        {drop_index, ~"quests_counter_active_index"}
    ].
