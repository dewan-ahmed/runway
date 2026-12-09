module main

import json
import os
import strconv
import time

const snapshot_schema_version = 1

struct SnapshotOptions {
	out               string
	source            string
	file              string
	budget            f64
	period_start      string
	period_end        string
	as_of             string
	warn_at           f64    = 80.0
	stop_at           f64    = 100.0
	measure           string = 'credits'
	policy            string
	scope             string
	ttl_minutes       int = 60
	generated_at      string
	source_updated_at string
}

struct SnapshotScopeSummary {
	id               string
	status           string
	status_label     string
	used             f64
	budget           f64
	remaining        f64
	used_percent     f64
	forecast_percent f64
	exhaustion_date  string
}

struct UsageSnapshot {
	snapshot_version  int = snapshot_schema_version
	generated_at      string
	expires_at        string
	ttl_minutes       int
	source            string
	unit              string
	source_updated_at string
	period_start      string
	period_end        string
	as_of             string
	used              f64
	budget            f64
	remaining         f64
	used_percent      f64
	daily_rate        f64
	forecast          f64
	forecast_percent  f64
	runway_days       f64
	exhaustion_date   string
	status            string
	status_label      string
	scopes            []SnapshotScopeSummary
}

fn status_label_for(status string) string {
	return match status {
		'ok' { 'OK' }
		'warning' { 'WARNING' }
		'stop' { 'STOP' }
		else { status.to_upper() }
	}
}

fn parse_snapshot_options(args []string) !SnapshotOptions {
	mut out := ''
	mut source := ''
	mut file := ''
	mut budget := 0.0
	mut period_start := ''
	mut period_end := ''
	mut as_of := ''
	mut warn_at := 80.0
	mut stop_at := 100.0
	mut measure := 'credits'
	mut policy := ''
	mut scope := ''
	mut ttl_minutes := 60
	mut generated_at := ''
	mut source_updated_at := ''
	mut index := 0
	for index < args.len {
		if index + 1 >= args.len {
			return error('${args[index]} requires a value')
		}
		value := args[index + 1]
		match args[index] {
			'--out', '-o' { out = value }
			'--source' { source = value }
			'--file', '-f' { file = value }
			'--budget' { budget = strconv.atof64(value)! }
			'--period-start' { period_start = value }
			'--period-end' { period_end = value }
			'--as-of' { as_of = value }
			'--warn-at' { warn_at = strconv.atof64(value)! }
			'--stop-at' { stop_at = strconv.atof64(value)! }
			'--measure' { measure = value }
			'--policy' { policy = value }
			'--scope' { scope = value }
			'--ttl-minutes' { ttl_minutes = value.int() }
			'--generated-at' { generated_at = value }
			'--source-updated-at' { source_updated_at = value }
			else { return error('unknown option "${args[index]}"') }
		}

		index += 2
	}
	if out == '' {
		return error('snapshot requires --out PATH')
	}
	if ttl_minutes <= 0 {
		return error('--ttl-minutes must be greater than zero')
	}
	if policy != '' {
		if source == '' || file == '' {
			return error('snapshot --policy requires --source and --file')
		}
	} else if source == '' || file == '' || period_start == '' || period_end == '' || budget == 0 {
		return error('snapshot requires --out, --source, --file, --budget, --period-start, and --period-end (or --policy)')
	}
	return SnapshotOptions{
		out:               out
		source:            source
		file:              file
		budget:            budget
		period_start:      period_start
		period_end:        period_end
		as_of:             as_of
		warn_at:           warn_at
		stop_at:           stop_at
		measure:           measure
		policy:            policy
		scope:             scope
		ttl_minutes:       ttl_minutes
		generated_at:      generated_at
		source_updated_at: source_updated_at
	}
}

fn resolve_snapshot_timestamps(options SnapshotOptions) !(string, string, string) {
	gen_time := if options.generated_at != '' {
		time.parse_rfc3339(options.generated_at) or {
			return error('invalid --generated-at "${options.generated_at}", expected RFC3339 UTC timestamp')
		}
	} else {
		time.utc()
	}
	exp_time := gen_time.add(time.Duration(i64(options.ttl_minutes) * 60 * time.second))
	gen_str := gen_time.format_rfc3339()
	exp_str := exp_time.format_rfc3339()
	src_updated := if options.source_updated_at != '' {
		time.parse_rfc3339(options.source_updated_at) or {
			return error('invalid --source-updated-at "${options.source_updated_at}", expected RFC3339 UTC timestamp')
		}
		options.source_updated_at
	} else if options.file != '' && options.file != '-' && os.exists(options.file) {
		time.unix(os.file_last_mod_unix(options.file)).format_rfc3339()
	} else {
		gen_str
	}
	return gen_str, exp_str, src_updated
}

fn build_snapshot(options SnapshotOptions) !UsageSnapshot {
	gen_str, exp_str, src_updated := resolve_snapshot_timestamps(options)!
	base_opts := Options{
		source:       options.source
		file:         options.file
		budget:       options.budget
		period_start: options.period_start
		period_end:   options.period_end
		as_of:        options.as_of
		warn_at:      options.warn_at
		stop_at:      options.stop_at
		measure:      options.measure
		policy:       options.policy
		scope:        options.scope
	}
	if options.policy != '' {
		policy := load_policy(options.policy)!
		records, unit := load_records(base_opts)!
		report := evaluate_policy(records, options.source, unit, policy, base_opts)!
		mut scopes := []SnapshotScopeSummary{cap: report.scopes.len}
		for s in report.scopes {
			scopes << SnapshotScopeSummary{
				id:               s.id
				status:           s.status
				status_label:     status_label_for(s.status)
				used:             s.used
				budget:           s.budget
				remaining:        s.remaining
				used_percent:     s.used_percent
				forecast_percent: s.forecast_percent
				exhaustion_date:  s.exhaustion_date
			}
		}
		// Pick the primary root/top scope for top-level summary metrics.
		mut primary := ScopeResult{}
		if report.scopes.len > 0 {
			primary = report.scopes[0]
			for s in report.scopes {
				if s.parent == '' || (options.scope != '' && s.id == options.scope) {
					primary = s
					break
				}
			}
		}
		return UsageSnapshot{
			generated_at:      gen_str
			expires_at:        exp_str
			ttl_minutes:       options.ttl_minutes
			source:            report.source
			unit:              report.unit
			source_updated_at: src_updated
			period_start:      primary.period_start
			period_end:        primary.period_end
			as_of:             report.as_of
			used:              primary.used
			budget:            primary.budget
			remaining:         primary.remaining
			used_percent:      primary.used_percent
			daily_rate:        primary.daily_rate
			forecast:          primary.forecast
			forecast_percent:  primary.forecast_percent
			runway_days:       primary.runway_days
			exhaustion_date:   primary.exhaustion_date
			status:            report.status
			status_label:      status_label_for(report.status)
			scopes:            scopes
		}
	}
	series := load_usage(base_opts)!
	fc := forecast_usage(series, base_opts)!
	return UsageSnapshot{
		generated_at:      gen_str
		expires_at:        exp_str
		ttl_minutes:       options.ttl_minutes
		source:            fc.source
		unit:              fc.unit
		source_updated_at: src_updated
		period_start:      fc.period_start
		period_end:        fc.period_end
		as_of:             fc.as_of
		used:              fc.used
		budget:            fc.budget
		remaining:         fc.remaining
		used_percent:      fc.used_percent
		daily_rate:        fc.daily_rate
		forecast:          fc.forecast
		forecast_percent:  fc.forecast_percent
		runway_days:       fc.runway_days
		exhaustion_date:   fc.exhaustion_date
		status:            fc.status
		status_label:      status_label_for(fc.status)
	}
}

// write_snapshot_atomic writes the snapshot JSON to a sibling temporary file
// and atomically renames it into place so menu-bar/widget readers never observe
// a partially written file.
fn write_snapshot_atomic(path string, snapshot UsageSnapshot) !string {
	encoded := json.encode(snapshot)
	if path == '-' {
		return encoded
	}
	dir := os.dir(path)
	if dir != '' && dir != '.' && !os.exists(dir) {
		os.mkdir_all(dir)!
	}
	tmp_path := '${path}.tmp-${os.getpid()}'
	os.write_file(tmp_path, '${encoded}\n') or {
		os.rm(tmp_path) or {}
		return err
	}
	os.mv(tmp_path, path) or {
		os.rm(tmp_path) or {}
		return err
	}
	return encoded
}
