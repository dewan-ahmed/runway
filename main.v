module main

import json
import os
import strconv

fn main() {
	if os.args.len < 2 || os.args[1] in ['help', '--help', '-h'] {
		print_help()
		return
	}
	if os.args[1] == 'sessions' {
		options := parse_session_options(os.args[2..]) or {
			eprintln('runway: ${err}')
			exit(3)
		}
		content := if options.file == '-' {
			os.get_raw_lines_joined()
		} else {
			os.read_file(options.file) or {
				eprintln('runway: ${err}')
				exit(3)
			}
		}
		report := attribute_sessions(content, options) or {
			eprintln('runway: ${err}')
			exit(3)
		}
		println(json.encode(report))
		if report.runaway > 0 {
			exit(4)
		}
		return
	}
	if os.args[1] == 'anomalies' {
		options := parse_anomaly_options(os.args[2..]) or {
			eprintln('runway: ${err}')
			exit(3)
		}
		records, source_label, unit_label := load_anomaly_records(options) or {
			eprintln('runway: ${err}')
			exit(3)
		}
		supp := load_suppressions(options.suppressions) or {
			eprintln('runway: ${err}')
			exit(3)
		}
		report := detect_anomalies_from_records(records, source_label, unit_label, options, supp) or {
			eprintln('runway: ${err}')
			exit(3)
		}
		println(json.encode(report))
		if report.status == 'anomaly' {
			exit(4)
		}
		return
	}
	if os.args[1] == 'export' {
		options := parse_export_options(os.args[2..]) or {
			eprintln('runway: ${err}')
			exit(3)
		}
		manifest, csv_output := execute_focus_export(options) or {
			eprintln('runway: ${err}')
			exit(3)
		}
		if options.out == '-' {
			print(csv_output)
		} else {
			println(json.encode(manifest))
		}
		return
	}
	if os.args[1] == 'policy' {
		run_policy_command(os.args[2..])
		return
	}
	if os.args[1] == 'snapshot' {
		options := parse_snapshot_options(os.args[2..]) or {
			eprintln('runway: ${err}')
			exit(3)
		}
		snap := build_snapshot(options) or {
			eprintln('runway: ${err}')
			exit(3)
		}
		encoded := write_snapshot_atomic(options.out, snap) or {
			eprintln('runway: ${err}')
			exit(3)
		}
		println(encoded)
		return
	}
	if os.args[1] != 'check' {
		eprintln('runway: unknown command "${os.args[1]}"')
		exit(3)
	}
	options := parse_options(os.args[2..]) or {
		eprintln('runway: ${err}')
		exit(3)
	}
	if options.policy != '' {
		policy := load_policy(options.policy) or {
			eprintln('runway: ${err}')
			exit(3)
		}
		records, unit := load_records(options) or {
			eprintln('runway: ${err}')
			exit(3)
		}
		report := evaluate_policy(records, options.source, unit, policy, options) or {
			eprintln('runway: ${err}')
			exit(3)
		}
		if options.anomalies {
			supp := load_suppressions(options.suppressions) or {
				eprintln('runway: ${err}')
				exit(3)
			}
			anom := detect_anomalies_from_records(records, options.source, unit, AnomalyOptions{
				source:       options.source
				file:         options.file
				measure:      options.measure
				as_of:        options.as_of
				lookback:     options.lookback
				threshold:    options.threshold
				suppressions: options.suppressions
			}, supp) or {
				eprintln('runway: ${err}')
				exit(3)
			}
			println(json.encode(PolicyCheckWithAnomaliesReport{
				policy_report: report
				anomalies:     anom
			}))
			match report.status {
				'stop' {
					exit(2)
				}
				'warning' {
					exit(1)
				}
				else {
					if anom.status == 'anomaly' {
						exit(4)
					}
				}
			}

			return
		}
		println(json.encode(report))
		match report.status {
			'warning' { exit(1) }
			'stop' { exit(2) }
			else {}
		}

		return
	}
	if options.anomalies {
		content := read_input_content(options.file) or {
			eprintln('runway: ${err}')
			exit(3)
		}
		records, unit := parse_records_for_source(options.source, content, options.measure) or {
			eprintln('runway: ${err}')
			exit(3)
		}
		series := parse_usage_for_source(options.source, content, options.measure) or {
			eprintln('runway: ${err}')
			exit(3)
		}

		result := forecast_usage(series, options) or {
			eprintln('runway: ${err}')
			exit(3)
		}
		supp := load_suppressions(options.suppressions) or {
			eprintln('runway: ${err}')
			exit(3)
		}
		anom := detect_anomalies_from_records(records, options.source, unit, AnomalyOptions{
			source:       options.source
			file:         options.file
			measure:      options.measure
			as_of:        options.as_of
			lookback:     options.lookback
			threshold:    options.threshold
			suppressions: options.suppressions
		}, supp) or {
			eprintln('runway: ${err}')
			exit(3)
		}
		println(json.encode(CheckWithAnomaliesReport{
			forecast:  result
			anomalies: anom
		}))
		match result.status {
			'stop' {
				exit(2)
			}
			'warning' {
				exit(1)
			}
			else {
				if anom.status == 'anomaly' {
					exit(4)
				}
			}
		}

		return
	}
	series := load_usage(options) or {
		eprintln('runway: ${err}')
		exit(3)
	}
	result := forecast_usage(series, options) or {
		eprintln('runway: ${err}')
		exit(3)
	}
	println(json.encode(result))
	match result.status {
		'warning' { exit(1) }
		'stop' { exit(2) }
		else {}
	}
}

fn run_policy_command(args []string) {
	if args.len == 0 || args[0] != 'validate' {
		eprintln('runway: policy requires subcommand "validate"')
		exit(3)
	}
	path := parse_policy_validate_args(args[1..]) or {
		eprintln('runway: ${err}')
		exit(3)
	}
	policy := load_policy(path) or {
		eprintln('runway: ${err}')
		exit(3)
	}
	errs := validate_policy(policy)
	result := PolicyValidationResult{
		valid:          errs.len == 0
		policy_version: policy.policy_version
		scopes:         policy.scopes.len
		rules:          policy.rules.len
		errors:         errs
	}
	println(json.encode(result))
	if !result.valid {
		exit(3)
	}
}

fn parse_policy_validate_args(args []string) !string {
	if args.len == 1 && !args[0].starts_with('-') {
		return args[0]
	}
	mut path := ''
	mut index := 0
	for index < args.len {
		if index + 1 >= args.len {
			return error('${args[index]} requires a value')
		}
		match args[index] {
			'--policy', '--file', '-f' { path = args[index + 1] }
			else { return error('unknown option "${args[index]}"') }
		}

		index += 2
	}
	if path == '' {
		return error('policy validate requires --policy PATH')
	}
	return path
}

fn parse_options(args []string) !Options {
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
	mut anomalies := false
	mut lookback := 28
	mut threshold := 3.5
	mut suppressions := ''
	mut index := 0
	for index < args.len {
		if args[index] == '--anomalies' {
			anomalies = true
			index++
			continue
		}
		if index + 1 >= args.len {
			return error('${args[index]} requires a value')
		}
		value := args[index + 1]
		match args[index] {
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
			'--lookback' { lookback = value.int() }
			'--threshold' { threshold = strconv.atof64(value)! }
			'--suppressions' { suppressions = value }
			else { return error('unknown option "${args[index]}"') }
		}

		index += 2
	}
	if anomalies {
		if lookback < min_baseline_days {
			return error('--lookback must be at least ${min_baseline_days}')
		}
		if threshold <= 0 {
			return error('--threshold must be greater than zero')
		}
	}
	if policy != '' {
		if source == '' || file == '' {
			return error('check --policy requires --source and --file')
		}
	} else if source == '' || file == '' || period_start == '' || period_end == '' || budget == 0 {
		return error('check requires --source, --file, --budget, --period-start, and --period-end')
	}
	return Options{
		source:       source
		file:         file
		budget:       budget
		period_start: period_start
		period_end:   period_end
		as_of:        as_of
		warn_at:      warn_at
		stop_at:      stop_at
		measure:      measure
		policy:       policy
		scope:        scope
		anomalies:    anomalies
		lookback:     lookback
		threshold:    threshold
		suppressions: suppressions
	}
}

fn print_help() {
	println('runway forecasts software-factory usage against a budget.')
	println('')
	println('Usage:')
	println('  runway check --source devin|factory|cosmos --file PATH --budget NUMBER \\')
	println('    --period-start YYYY-MM-DD --period-end YYYY-MM-DD [options]')
	println('  runway check --policy PATH --source devin|factory|cosmos --file PATH [--scope ID] [options]')
	println('  runway policy validate --policy PATH')
	println('  runway export --format focus --source devin|factory|cosmos --file PATH \\')
	println('    --rate-card PATH --out usage.csv [--manifest PATH] [--measure credits|cost]')
	println('  runway anomalies --source devin|factory|cosmos --file PATH [--as-of DATE] [--lookback 28] [--threshold 3.5] [--suppressions PATH] [--top 5]')
	println('  runway anomalies --input SOURCE:PATH [--input SOURCE:PATH ...] [--as-of DATE] [--lookback 28] [--threshold 3.5] [--suppressions PATH]')
	println('  runway sessions --source cosmos --file PATH [--group-by session.id] [--session-cap N] [--top 10]')
	println('  runway snapshot --out PATH --source devin|factory|cosmos --file PATH --budget NUMBER \\')
	println('    --period-start YYYY-MM-DD --period-end YYYY-MM-DD [--ttl-minutes 60]')
	println('  runway snapshot --out PATH --policy PATH --source devin|factory|cosmos --file PATH [--scope ID] [--ttl-minutes 60]')
	println('')
	println('Options:')
	println('  --as-of YYYY-MM-DD      Forecast from this date (default: latest input date)')
	println('  --warn-at PERCENT       Warning threshold (default: 80)')
	println('  --stop-at PERCENT       Stop threshold (default: 100)')
	println('  --measure credits|cost  Cosmos measure (default: credits)')
	println('  --policy PATH           Evaluate hierarchical budget scopes from a policy file')
	println('  --scope ID              Limit policy evaluation to one scope subtree')
	println('  --anomalies             Include burn-rate anomaly analysis alongside check')
	println('  --suppressions PATH     YAML/JSON file of time-bounded anomaly suppressions')
}
