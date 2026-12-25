-module(asobi_quest_progress).
-moduledoc """
One player's counter for one quest in one period.

This row **is** the counter. asobi has no counter primitive, so quests brings
its own: `counter` is incremented in the database with a single `UPDATE ...
SET counter = counter + $1`, which is why two concurrent kills from two match
processes cannot lose an increment.

`target` is copied from the quest at row creation rather than read through the
association. Retuning a live quest from 10 to 20 must not un-complete the
players who already finished it, and a completed row that reverts to
incomplete after a claim is a duplicate reward.

`period_key` is what makes a daily quest a daily quest: the same player and
quest get a fresh row per window (see `m:asobi_quests_period`). A
non-recurring quest uses the constant `all`, so the unique index covers both
cases with no nullable column.
""".
-behaviour(kura_schema).

-include_lib("kura/include/kura.hrl").

-export([table/0, fields/0, associations/0, indexes/0, generate_id/0]).

-doc false.
-spec table() -> binary().
table() -> ~"quest_progress".

-doc false.
-spec fields() -> [#kura_field{}].
fields() ->
    [
        #kura_field{name = id, type = uuid, primary_key = true, nullable = false},
        #kura_field{name = player_id, type = uuid, nullable = false},
        #kura_field{name = quest_id, type = uuid, nullable = false},
        #kura_field{name = period_key, type = string, nullable = false},
        #kura_field{name = counter, type = bigint, nullable = false, default = 0},
        #kura_field{name = target, type = bigint, nullable = false},
        #kura_field{name = completed_at, type = utc_datetime},
        #kura_field{name = claimed_at, type = utc_datetime},
        #kura_field{name = inserted_at, type = utc_datetime, nullable = false},
        #kura_field{name = updated_at, type = utc_datetime, nullable = false}
    ].

-doc """
The two foreign keys, both cascading.

`player_id` **must** cascade. asobi's guest reaper deletes players, and with
`no_action` the first progress row makes that player undeletable - the reaper
swallows the constraint violation as `skipped`, so the visible symptom is
guests quietly ceasing to be reaped rather than an error anyone sees.

`quest_id` cascades for the same class of reason: progress against a deleted
definition is unreadable, and keeping it would block the delete.
""".
-spec associations() -> [#kura_assoc{}].
associations() ->
    [
        #kura_assoc{
            name = player,
            type = belongs_to,
            schema = asobi_player,
            foreign_key = player_id,
            on_delete = cascade
        },
        #kura_assoc{
            name = quest,
            type = belongs_to,
            schema = asobi_quest,
            foreign_key = quest_id,
            on_delete = cascade
        }
    ].

-doc false.
-spec indexes() -> [{[atom()], map()}].
indexes() ->
    [
        {[player_id, quest_id, period_key], #{unique => true}},
        {[player_id, completed_at], #{}}
    ].

-doc false.
-spec generate_id() -> binary().
generate_id() -> asobi_id:generate().
