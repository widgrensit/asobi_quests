-module(asobi_quests_error).
-moduledoc """
The `quests.*` error codes.

This module should not exist. `asobi_error` owns the one error object and its
code set is a closed `?CODES` macro in core, with no registration seam, so an
extension cannot add `quests.already_claimed` to it. What it can do is call
`asobi_error:object/3`, which takes an arbitrary code and an explicit message
and does not consult the closed set - so the object's *shape* is core's, and
only the code table is duplicated here.

Two consequences worth stating plainly:

- **HTTP status is ours to carry.** `asobi_error:status/1` returns 500 for any
  code it does not define, so `status/1` below exists purely because core
  cannot be asked.
- **Core logs every one of these as a defect.** `asobi_error:handle/3` calls
  `log_undefined/1` and emits `undefined_error_code` at ERROR level for a code
  outside `?CODES`. A player claiming an already-claimed quest is a normal
  outcome, and on the day extension errors go through that handler they will
  read as an alertable core bug.

`asobi_extension_reserved` derives the reserved RPC prefixes from
`asobi_error:codes/0`, on the stated grounds that an RPC prefix and an error
domain are the same token by construction. The contract therefore already
assumes extensions mint codes in their own domain. Nothing lets them.
""".

-export([object/1, object/2, status/1, codes/0, of_reason/1]).

%% {Code, HttpStatus, Message}. Same three columns as core's ?CODES, and the
%% same intent: `code` is the contract, `message` is prose.
-define(CODES, [
    {~"quests.not_found", 404, ~"No quest is defined under this key."},
    {~"quests.not_completed", 409, ~"This quest is not complete yet."},
    {~"quests.already_claimed", 409, ~"This quest's reward has already been claimed."},
    {~"quests.invalid_definition", 422, ~"The quest definition is not valid. See `details`."},
    {~"quests.invalid_params", 400, ~"The request is missing a field or has the wrong shape."},
    {~"quests.failed", 500, ~"The quest operation failed."}
]).

-doc "The error object for `Code`, with no details.".
-spec object(binary()) -> asobi_error:object().
object(Code) ->
    object(Code, #{}).

-doc "The error object for `Code`, carrying `Details`.".
-spec object(binary(), asobi_error:details()) -> asobi_error:object().
object(Code, Details) when is_binary(Code), is_map(Details) ->
    asobi_error:object(Code, message(Code), Details).

-doc "The HTTP status for `Code`.".
-spec status(binary()) -> pos_integer().
status(Code) when is_binary(Code) ->
    case lists:keyfind(Code, 1, ?CODES) of
        {_, Status, _} -> Status;
        false -> 500
    end.

-doc "Every code this extension defines.".
-spec codes() -> [binary()].
codes() ->
    [Code || {Code, _, _} <- ?CODES].

-doc "The code for a domain failure reason. An unmapped reason is `quests.failed`.".
-spec of_reason(term()) -> binary().
of_reason(quest_not_found) -> ~"quests.not_found";
of_reason(not_found) -> ~"quests.not_found";
of_reason(not_completed) -> ~"quests.not_completed";
of_reason(already_claimed) -> ~"quests.already_claimed";
of_reason(invalid_progress) -> ~"quests.invalid_params";
of_reason(invalid_params) -> ~"quests.invalid_params";
of_reason({missing, _Field}) -> ~"quests.invalid_params";
of_reason(_Reason) -> ~"quests.failed".

message(Code) ->
    case lists:keyfind(Code, 1, ?CODES) of
        {_, _, Message} -> Message;
        false -> ~"The quests extension reported an error code it does not define."
    end.
