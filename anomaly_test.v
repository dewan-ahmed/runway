module main

import json
import os

fn build_baseline_records(days int) []UsageRecord {
	start := parse_date('2026-10-01') or { panic(err) }
	mut records := []UsageRecord{}
	for i in 0 .. days {
		day := start.add_days(i)
		date := day.ymmdd()
		weekend := day.day_of_week() >= 6
		base := if weekend { 10.0 } else { 40.0 + f64(i % 3) }
		records << UsageRecord{
			date:       date
			amount:     base * 0.6
			source:     'cosmos'
			unit:       'credits'
			attributes: {
				'user_id':              'alice'
				'project_id':           'core-api'
				'gen_ai.request.model': 'model-small'
				'session.id':           'sess-a-${i}'
				'trace_id':             'trace-a-${i}'
			}
		}
		records << UsageRecord{
			date:       date
			amount:     base * 0.4
			source:     'cosmos'
			unit:       'credits'
			attributes: {
				'user_id':              'bob'
				'project_id':           'web-ui'
				'gen_ai.request.model': 'model-small'
				'session.id':           'sess-b-${i}'
				'trace_id':             'trace-b-${i}'
			}
		}
	}
	return records
}

fn test_clean_baseline_has_no_false_positives() {
	records := build_baseline_records(36)
	report :=
		detect_anomalies_from_records(records, 'cosmos', 'credits', AnomalyOptions{}, SuppressionConfig{})!
	assert report.status == 'ok'
	assert report.severity == 'none'
	assert report.reason_code == ''
	assert report.active_anomalies == 0
	assert report.anomalies.len == 0
}

fn test_detects_new_high_volume_actor_and_contributors_with_trace_ids() {
	mut records := build_baseline_records(36)
	as_of := records[records.len - 1].date
	records << UsageRecord{
		date:       as_of
		amount:     250.0
		source:     'cosmos'
		unit:       'credits'
		attributes: {
			'user_id':              'runaway-bot'
			'project_id':           'migration-job'
			'gen_ai.request.model': 'model-small'
			'session.id':           'sess-loop-99'
			'trace_id':             'trace-spike-001'
		}
	}
	report :=
		detect_anomalies_from_records(records, 'cosmos', 'credits', AnomalyOptions{}, SuppressionConfig{})!
	assert report.status == 'anomaly'
	assert report.severity == 'high'
	assert report.reason_code == 'BURN_RATE_SPIKE'
	assert report.active_anomalies >= 2
	assert report.anomalies.any(it.dimension == 'user' && it.value == 'runaway-bot'
		&& it.reason_code == 'NEW_HIGH_VOLUME_ACTOR' && 'trace-spike-001' in it.record_ids)
	assert report.anomalies.any(it.dimension == 'project' && it.value == 'migration-job'
		&& it.reason_code == 'NEW_HIGH_VOLUME_ACTOR')
	assert report.contributors.len > 0
	assert report.contributors.any(it.dimension == 'user' && it.value == 'runaway-bot'
		&& it.delta == 250.0 && 'trace-spike-001' in it.record_ids)
}

fn test_detects_model_mix_shift() {
	mut records := build_baseline_records(36)
	as_of := records[records.len - 1].date
	records << UsageRecord{
		date:       as_of
		amount:     180.0
		source:     'cosmos'
		unit:       'credits'
		attributes: {
			'user_id':              'alice'
			'project_id':           'core-api'
			'gen_ai.request.model': 'model-heavy-opus'
			'session.id':           'sess-heavy-1'
			'trace_id':             'trace-model-shift'
		}
	}
	report :=
		detect_anomalies_from_records(records, 'cosmos', 'credits', AnomalyOptions{}, SuppressionConfig{})!
	assert report.status == 'anomaly'
	assert report.anomalies.any(it.dimension == 'model' && it.value == 'model-heavy-opus'
		&& it.reason_code == 'MODEL_MIX_SHIFT' && 'trace-model-shift' in it.record_ids)
}

fn test_detects_session_count_surge() {
	mut records := build_baseline_records(36)
	as_of := records[records.len - 1].date
	for s in 0 .. 12 {
		records << UsageRecord{
			date:       as_of
			amount:     1.0
			source:     'cosmos'
			unit:       'credits'
			attributes: {
				'user_id':              'alice'
				'project_id':           'core-api'
				'gen_ai.request.model': 'model-small'
				'session.id':           'sess-surge-${s}'
				'trace_id':             'trace-surge-${s}'
			}
		}
	}
	report :=
		detect_anomalies_from_records(records, 'cosmos', 'credits', AnomalyOptions{}, SuppressionConfig{})!
	assert report.status == 'anomaly'
	assert report.anomalies.any(it.dimension == 'session' && it.value == 'distinct_sessions'
		&& it.reason_code == 'SESSION_COUNT_SURGE' && it.observed == 14.0)
}

fn test_suppressions_silence_active_and_ignore_expired() {
	mut records := build_baseline_records(36)
	as_of := records[records.len - 1].date
	records << UsageRecord{
		date:       as_of
		amount:     300.0
		source:     'cosmos'
		unit:       'credits'
		attributes: {
			'user_id':              'loadtest-bot'
			'project_id':           'loadtest'
			'gen_ai.request.model': 'model-small'
			'session.id':           'sess-lt-1'
			'trace_id':             'trace-lt-1'
		}
	}
	supp_yaml := '
suppression_version: 1
suppressions:
  - id: planned-loadtest
    reason: Scheduled load test window
    start_date: 2026-11-01
    end_date: 2026-11-10
    expires_at: 2026-11-15
    source: cosmos
  - id: old-migration
    reason: Expired October migration
    start_date: 2026-10-01
    end_date: 2026-10-15
    expires_at: 2026-10-20
    source: cosmos
'
	supp := parse_suppressions(supp_yaml)!
	report := detect_anomalies_from_records(records, 'cosmos', 'credits', AnomalyOptions{}, supp)!
	assert report.status == 'suppressed'
	assert report.reason_code == 'SUPPRESSED'
	assert report.active_anomalies == 0
	assert report.suppressed_anomalies > 0
	assert report.expired_suppressions == ['old-migration']
	assert report.anomalies.all(it.suppressed && it.suppression_id == 'planned-loadtest')
}

fn test_expired_suppression_does_not_silence_anomaly() {
	mut records := build_baseline_records(36)
	as_of := records[records.len - 1].date
	records << UsageRecord{
		date:       as_of
		amount:     300.0
		source:     'cosmos'
		unit:       'credits'
		attributes: {
			'user_id':    'alice'
			'project_id': 'core-api'
		}
	}
	supp :=
		parse_suppressions('{"suppression_version":1,"suppressions":[{"id":"stale","start_date":"2026-11-01","end_date":"2026-11-10","expires_at":"2026-11-04"}]}')!
	report := detect_anomalies_from_records(records, 'cosmos', 'credits', AnomalyOptions{}, supp)!
	assert report.status == 'anomaly'
	assert report.active_anomalies > 0
	assert report.suppressed_anomalies == 0
	assert report.expired_suppressions == ['stale']
}

fn test_mixed_source_inputs_and_determinism() {
	tmp := os.join_path(os.temp_dir(), 'runway-mixed-anomaly-test')
	os.mkdir_all(tmp)!
	defer {
		os.rmdir_all(tmp) or {}
	}
	start := parse_date('2026-10-01')!
	mut devin_entries := []string{}
	mut factory_entries := []string{}
	for i in 0 .. 36 {
		day := start.add_days(i)
		ts := day.unix()
		date := day.ymmdd()
		weekend := day.day_of_week() >= 6
		dev_amt := if i == 35 {
			250.0
		} else if weekend {
			5.0
		} else {
			20.0
		}
		fac_amt := if weekend { 5.0 } else { 20.0 }
		devin_entries << '{"date":${ts},"acus":${dev_amt},"user_id":"dev-alice"}'
		factory_entries << '{"date":"${date}","billable_tokens":${fac_amt},"user_id":"fac-bob"}'
	}
	devin_path := os.join_path(tmp, 'devin.json')
	factory_path := os.join_path(tmp, 'factory.json')
	os.write_file(devin_path,
		'{"total_acus":1000,"consumption_by_date":[${devin_entries.join(',')}]}')!
	os.write_file(factory_path, '{"data":[${factory_entries.join(',')}]}')!

	opts := parse_anomaly_options(['--input', 'devin:${devin_path}', '--input',
		'factory:${factory_path}'])!
	records, src, unit := load_anomaly_records(opts)!
	assert src == 'mixed'
	assert unit == 'mixed'
	r1 := detect_anomalies_from_records(records, src, unit, opts, SuppressionConfig{})!
	r2 := detect_anomalies_from_records(records, src, unit, opts, SuppressionConfig{})!
	assert r1.status == 'anomaly'
	assert r1.anomalies.any(it.dimension == 'source' && it.value == 'devin'
		&& it.reason_code == 'BURN_RATE_SPIKE')
	assert json.encode(r1) == json.encode(r2)
}

fn test_check_anomalies_option_parsing() {
	opts := parse_options(['--source', 'devin', '--file', 'u.json', '--budget', '100',
		'--period-start', '2026-11-01', '--period-end', '2026-11-30', '--anomalies', '--lookback',
		'14', '--threshold', '4.0', '--suppressions', 's.yaml'])!
	assert opts.anomalies
	assert opts.lookback == 14
	assert opts.threshold == 4.0
	assert opts.suppressions == 's.yaml'
}

fn test_insufficient_baseline_from_records() {
	records := build_baseline_records(10)
	report :=
		detect_anomalies_from_records(records, 'cosmos', 'credits', AnomalyOptions{}, SuppressionConfig{})!
	assert report.status == 'insufficient_baseline'
	assert report.reason_code == 'INSUFFICIENT_BASELINE'
	assert report.severity == 'info'
}
