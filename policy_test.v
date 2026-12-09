module main

fn test_policy_yaml_and_json_parse_and_validate() {
	yaml_policy := '
policy_version: 1
unattributed:
  default_scope: proj-unassigned
  warn: true
scopes:
  - id: org
    period: custom
    period_start: "2026-11-01"
    period_end: "2026-11-10"
    budget: 500
  - id: team-platform
    parent: org
    period: custom
    period_start: "2026-11-01"
    period_end: "2026-11-10"
    budget: 200
  - id: proj-api
    parent: team-platform
    period: custom
    period_start: "2026-11-01"
    period_end: "2026-11-10"
    budget: 100
  - id: proj-unassigned
    parent: org
    period: custom
    period_start: "2026-11-01"
    period_end: "2026-11-10"
    budget: 100
rules:
  - id: r-api
    scope: proj-api
    source: cosmos
    match:
      service.name: api-gateway
'
	p := parse_policy(yaml_policy) or {
		assert false, err.msg()
		return
	}
	errs := validate_policy(p)
	assert errs.len == 0, 'unexpected errors: ${errs}'
	assert p.scopes.len == 4
	assert p.rules.len == 1
	assert p.unattributed.warn

	json_policy := '{"policy_version":1,"scopes":[{"id":"org","period":"monthly","budget":1000}],"rules":[{"id":"r1","scope":"org","source":"devin"}]}'
	pj := parse_policy(json_policy) or {
		assert false, err.msg()
		return
	}
	assert validate_policy(pj).len == 0
}

fn test_policy_validation_catches_cycles_duplicates_non_leaf_and_shadowed_rules() {
	bad_policy := '
policy_version: 2
unattributed:
  default_scope: a
scopes:
  - id: a
    parent: b
    period: custom
    period_start: "2026-11-01"
    period_end: "2026-11-10"
    budget: 100
  - id: b
    parent: a
    period: custom
    period_start: "2026-11-01"
    period_end: "2026-11-10"
    budget: 100
  - id: a
    period: custom
    period_start: "2026-11-10"
    period_end: "2026-11-01"
    budget: 0
  - id: leaf
    parent: missing-parent
    period: monthly
    budget: 50
rules:
  - id: r1
    scope: a
    source: cosmos
    match:
      team: "plat*"
  - id: r2
    scope: leaf
    source: cosmos
    match:
      team: "platform"
  - id: r3
    scope: leaf
    source: cosmos
    match:
      team: "platform"
'
	p := parse_policy(bad_policy) or {
		assert false, err.msg()
		return
	}
	errs := validate_policy(p)
	joined := errs.join('\n')
	assert joined.contains('policy_version must be 1')
	assert joined.contains('duplicate scope id "a"')
	assert joined.contains('cycle detected')
	assert joined.contains('unknown parent "missing-parent"')
	assert joined.contains('non-leaf scope "a"')
	assert joined.contains('rule "r2" can never match because it is shadowed by earlier rule "r1"')
	assert joined.contains('rule "r3" can never match because it is shadowed by earlier rule "r1"')
}

fn test_policy_rollup_and_parent_stop_override_cosmos() {
	policy_text := '
policy_version: 1
unattributed:
  warn: true
scopes:
  - id: org
    period: custom
    period_start: "2026-11-01"
    period_end: "2026-11-10"
    budget: 100
    warn_at: 80
    stop_at: 100
  - id: team-a
    parent: org
    period: custom
    period_start: "2026-11-01"
    period_end: "2026-11-10"
    budget: 100
  - id: proj-a1
    parent: team-a
    period: custom
    period_start: "2026-11-01"
    period_end: "2026-11-10"
    budget: 100
  - id: team-b
    parent: org
    period: custom
    period_start: "2026-11-01"
    period_end: "2026-11-10"
    budget: 100
  - id: proj-b1
    parent: team-b
    period: custom
    period_start: "2026-11-01"
    period_end: "2026-11-10"
    budget: 100
rules:
  - id: rule-a1
    scope: proj-a1
    source: cosmos
    match:
      service.name: svc-a
      deployment.environment: prod
  - id: rule-b1
    scope: proj-b1
    source: cosmos
    match:
      team: beta
'
	otlp := '{"resourceSpans":[
		{"resource":{"attributes":[
			{"key":"service.name","value":{"stringValue":"svc-a"}},
			{"key":"deployment.environment","value":{"stringValue":"prod"}}
		]},"scopeSpans":[{"spans":[
			{"startTimeUnixNano":"1793505600000000000","attributes":[
				{"key":"cosmos.credits","value":{"doubleValue":30}}
			]}
		]}]},
		{"resource":{"attributes":[
			{"key":"team","value":{"stringValue":"beta"}}
		]},"scopeSpans":[{"spans":[
			{"startTimeUnixNano":"1793505600000000000","attributes":[
				{"key":"cosmos.credits","value":{"doubleValue":25}}
			]}
		]}]},
		{"resource":{"attributes":[
			{"key":"service.name","value":{"stringValue":"mystery"}}
		]},"scopeSpans":[{"spans":[
			{"startTimeUnixNano":"1793505600000000000","attributes":[
				{"key":"cosmos.credits","value":{"doubleValue":5}}
			]}
		]}]}
	]}'
	policy := parse_policy(policy_text)!
	records, unit := parse_cosmos_records(otlp, 'credits')!
	report := evaluate_policy(records, 'cosmos', unit, policy, Options{
		source: 'cosmos'
		as_of:  '2026-11-05'
	})!
	// Elapsed 5 of 10 days: proj-a1 used 30 (forecast 60 = ok), proj-b1 used 25 (forecast 50 = ok),
	// but org rolled up 55 (forecast 110 >= 100 = stop), which overrides every child to stop!
	assert report.status == 'stop'
	assert report.unattributed_used == 5
	assert report.unattributed_warning
	mut by_id := map[string]ScopeResult{}
	for s in report.scopes {
		by_id[s.id] = s
	}
	assert by_id['org'].used == 55
	assert by_id['org'].forecast == 110
	assert by_id['org'].status == 'stop'
	assert by_id['proj-a1'].used == 30
	assert by_id['proj-a1'].status == 'stop'
	assert by_id['proj-a1'].matched_rules == ['rule-a1']
	assert by_id['proj-b1'].used == 25
	assert by_id['proj-b1'].status == 'stop'
	assert by_id['proj-b1'].matched_rules == ['rule-b1']
}

fn test_policy_devin_and_factory_attribution_and_scope_filter() {
	policy_text := '
policy_version: 1
unattributed:
  default_scope: shared
  warn: false
scopes:
  - id: org
    period: monthly
    budget: 1000
  - id: team-core
    parent: org
    period: monthly
    budget: 300
  - id: team-ml
    parent: org
    period: monthly
    budget: 300
  - id: shared
    parent: org
    period: monthly
    budget: 200
rules:
  - id: devin-core
    scope: team-core
    source: devin
    match:
      project_id: core-app
  - id: factory-ml
    scope: team-ml
    source: factory
    match:
      repository: "ml/*"
'
	policy := parse_policy(policy_text)!

	devin_json := '{"total_acus":30,"org_id":"org-1","consumption_by_date":[
		{"date":1793505600,"acus":20,"project_id":"core-app"},
		{"date":1793505600,"acus":10,"project_id":"other"}
	]}'
	devin_recs, devin_unit := parse_devin_records(devin_json)!
	devin_report := evaluate_policy(devin_recs, 'devin', devin_unit, policy, Options{
		source: 'devin'
		as_of:  '2026-11-15'
		scope:  'team-core'
	})!
	assert devin_report.scopes.len == 1
	assert devin_report.scopes[0].id == 'team-core'
	assert devin_report.scopes[0].used == 20
	assert devin_report.scopes[0].period_start == '2026-11-01'
	assert devin_report.scopes[0].period_end == '2026-11-30'
	assert devin_report.scopes[0].matched_rules == ['devin-core']
	assert devin_report.unattributed_used == 10
	assert devin_report.status == 'ok'

	factory_json := '{"org_id":"org-1","data":[
		{"date":"2026-11-05","billable_tokens":150,"repository":"ml/trainer"},
		{"date":"2026-11-05","billable_tokens":20,"repository":"docs/site"}
	]}'
	factory_recs, factory_unit := parse_factory_records(factory_json)!
	factory_report := evaluate_policy(factory_recs, 'factory', factory_unit, policy, Options{
		source: 'factory'
		as_of:  '2026-11-15'
	})!
	mut by_id := map[string]ScopeResult{}
	for s in factory_report.scopes {
		by_id[s.id] = s
	}
	// 150 in 15 of 30 days -> forecast 300 == 100% of team-ml budget -> stop
	assert by_id['team-ml'].used == 150
	assert by_id['team-ml'].status == 'stop'
	assert by_id['shared'].used == 20
	assert by_id['org'].used == 170
	assert by_id['org'].status == 'ok'
	assert factory_report.status == 'stop'
}

fn test_policy_quarterly_period_resolution() {
	policy_text := '
policy_version: 1
scopes:
  - id: org
    period: quarterly
    budget: 1000
rules:
  - id: all-devin
    scope: org
    source: devin
'
	policy := parse_policy(policy_text)!
	devin_json := '{"total_acus":10,"consumption_by_date":[{"date":1793505600,"acus":10}]}'
	recs, unit := parse_devin_records(devin_json)!
	report := evaluate_policy(recs, 'devin', unit, policy, Options{
		source: 'devin'
		as_of:  '2026-11-01'
	})!
	assert report.scopes[0].period_start == '2026-10-01'
	assert report.scopes[0].period_end == '2026-12-31'
}
