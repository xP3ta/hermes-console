# Fixtures of Hilos (`work`)

Copied unchanged from console-agents `docs/fixtures/work/` at harness-plugin
commit `b8c0d21` (contract: `docs/PROTOCOL.md` §10 of that commit, through
§10.27):

    git -C <harness-plugin> archive b8c0d21 docs/fixtures/work \
      | tar -x --strip-components=2 -C test/console_agents/fixtures/

Served by `../../support/fake_console_agents_server.dart` and checked by
`../../work_contract_test.dart`. Do not edit them here.
