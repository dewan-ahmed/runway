module main

import json
import os

fn test_snapshot_writes_versioned_atomic_json() {
	tmp := os.join_path(os.temp_dir(), 'runway-snapshot-test')
	os.mkdir_all(tmp)!
	defer {
		os.rmdir_all(tmp) or {}
	}
	input_path := os.join_path(tmp, 'devin.json')
	os.write_file(input_path,
		'{"total_acus":40,"consumption_by_date":[{"date":1793505600,"acus":10},{"date":1793764800,"acus":30}]}')!
	out_path := os.join_path(tmp, 'nested', 'snapshot.json')

	opts := parse_snapshot_options([
		'--out',
		out_path,
		'--source',
		'devin',
		'--file',
		input_path,
		'--budget',
		'100',
		'--period-start',
		'2026-11-01',
		'--period-end',
		'2026-11-10',
		'--as-of',
		'2026-11-04',
		'--ttl-minutes',
		'30',
		'--generated-at',
		'2026-11-04T12:00:00Z',
		'--source-updated-at',
		'2026-11-04T11:55:00Z',
	])!
	snap := build_snapshot(opts)!
	write_snapshot_atomic(opts.out, snap)!

	assert os.exists(out_path)
	// Ensure no temporary file was left behind after atomic rename.
	entries := os.ls(os.dir(out_path))!
	assert entries == ['snapshot.json']

	raw := os.read_file(out_path)!
	decoded := json.decode(UsageSnapshot, raw)!
	assert decoded.snapshot_version == 1
	assert decoded.generated_at == '2026-11-04T12:00:00.000Z'
	assert decoded.expires_at == '2026-11-04T12:30:00.000Z'
	assert decoded.ttl_minutes == 30
	assert decoded.source == 'devin'
	assert decoded.unit == 'ACU'
	assert decoded.source_updated_at == '2026-11-04T11:55:00Z'
	assert decoded.used == 40
	assert decoded.budget == 100
	assert decoded.remaining == 60
	assert decoded.forecast == 100
	assert decoded.forecast_percent == 100
	assert decoded.exhaustion_date == '2026-11-10'
	assert decoded.status == 'stop'
	assert decoded.status_label == 'STOP'
}

fn test_snapshot_supports_policy_mode() {
	tmp := os.join_path(os.temp_dir(), 'runway-snapshot-policy-test')
	os.mkdir_all(tmp)!
	defer {
		os.rmdir_all(tmp) or {}
	}
	policy_path := os.join_path(tmp, 'policy.yaml')
	os.write_file(policy_path, '
policy_version: 1
scopes:
  - id: acme
    period: custom
    period_start: 2026-11-01
    period_end: 2026-11-10
    budget: 100
    warn_at: 80
    stop_at: 100
  - id: platform
    parent: acme
    period: custom
    period_start: 2026-11-01
    period_end: 2026-11-10
    budget: 100
    warn_at: 80
    stop_at: 100
rules:
  - id: r1
    scope: platform
    match:
      project_id: core
')!
	input_path := os.join_path(tmp, 'factory.json')
	os.write_file(input_path,
		'{"data":[{"date":"2026-11-01","billable_tokens":9,"project_id":"core"}]}')!
	out_path := os.join_path(tmp, 'snapshot.json')

	opts := parse_snapshot_options([
		'--out',
		out_path,
		'--policy',
		policy_path,
		'--source',
		'factory',
		'--file',
		input_path,
		'--as-of',
		'2026-11-01',
		'--generated-at',
		'2026-11-01T15:00:00Z',
	])!
	snap := build_snapshot(opts)!
	assert snap.status == 'warning'
	assert snap.status_label == 'WARNING'
	assert snap.scopes.len == 2
	assert snap.scopes.any(it.id == 'acme' && it.status_label == 'WARNING')
}

fn test_snapshot_options_validation() {
	for args in [['--source', 'devin', '--file', 'u.json'],
		['--out', 's.json', '--source', 'devin', '--file', 'u.json'],
		['--out', 's.json', '--source', 'devin', '--file', 'u.json', '--budget', '100',
			'--period-start', '2026-11-01', '--period-end', '2026-11-10', '--ttl-minutes', '0'],
		['--out', 's.json', '--bogus', '1']] {
		if _ := parse_snapshot_options(args) {
			assert false, 'expected error for ${args}'
		}
	}
}
