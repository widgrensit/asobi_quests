-module(asobi_quests_error_tests).

-include_lib("eunit/include/eunit.hrl").

object_has_core_shape_test() ->
    _ = application:load(asobi),
    Object = asobi_quests_error:object(~"quests.already_claimed", #{~"quest_key" => ~"k"}),
    ?assertMatch(
        #{
            error := #{
                code := ~"quests.already_claimed",
                message := <<_/binary>>,
                details := #{~"quest_key" := ~"k"}
            }
        },
        Object
    ).

details_default_to_an_empty_map_test() ->
    #{error := #{details := Details}} = asobi_quests_error:object(~"quests.not_found"),
    ?assertEqual(#{}, Details).

status_comes_from_this_module_test() ->
    ?assertEqual(404, asobi_quests_error:status(~"quests.not_found")),
    ?assertEqual(409, asobi_quests_error:status(~"quests.already_claimed")),
    ?assertEqual(422, asobi_quests_error:status(~"quests.invalid_definition")).

%% The reason this module exists: core's status/1 answers 500 for every code
%% it does not define, and it cannot be told about ours.
core_cannot_status_an_extension_code_test() ->
    _ = application:load(asobi),
    ?assertEqual(500, asobi_error:status(~"quests.already_claimed")),
    ?assertNotEqual(
        asobi_error:status(~"quests.already_claimed"),
        asobi_quests_error:status(~"quests.already_claimed")
    ).

unknown_code_is_a_server_error_test() ->
    ?assertEqual(500, asobi_quests_error:status(~"quests.invented")).

reasons_map_onto_codes_test() ->
    ?assertEqual(~"quests.not_found", asobi_quests_error:of_reason(quest_not_found)),
    ?assertEqual(~"quests.not_completed", asobi_quests_error:of_reason(not_completed)),
    ?assertEqual(~"quests.already_claimed", asobi_quests_error:of_reason(already_claimed)),
    ?assertEqual(~"quests.invalid_params", asobi_quests_error:of_reason({missing, quest_key})).

unmapped_reason_is_never_leaked_test() ->
    ?assertEqual(
        ~"quests.failed",
        asobi_quests_error:of_reason({pgsql_error, #{message => ~"relation does not exist"}})
    ).
