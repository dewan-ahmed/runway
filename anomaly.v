module main

import math
import os
import yaml

const min_baseline_days = 7
const anomaly_report_version = 1
const suppression_schema_version = 1
const max_record_ids_per_finding = 20

struct AnomalyInput {
	source string
	file   string
}

struct AnomalyOptions {
	source       string
	file         string
	inputs       []AnomalyInput
	measure      string = 'credits'
	as_of        string
	lookback     int = 28
	threshold    f64 = 3.5
	suppressions string
	top          int = 5
}

struct SuppressionConfig {
	suppression_version int = suppression_schema_version
	suppressions        []SuppressionRule
}

struct SuppressionRule {
	id          string
	reason      string
	start_date  string
	end_date    string
	expires_at  string
	source      string
	dimension   string
	value       string
	reason_code string
}

struct AnomalyContributor {
	dimension           string
	value               string
	baseline_median     f64
	observed            f64
	delta               f64
	delta_share_percent f64
	record_ids          []string
}

struct AnomalyFinding {
	dimension           string
	value               string
	reason_code         string
	severity            string
	baseline_median     f64
	observed            f64
	delta               f64
	delta_share_percent f64
	score               f64
	record_ids          []string
	suppressed          bool
	suppression_id      string
}

struct AnomalyReport {
	version              int = anomaly_report_version
	source               string
	unit                 string
	as_of                string
	day_type             string
	baseline_days        int
	median               f64
	mad                  f64
	value                f64
	score                f64
	status               string
	severity             string
	reason_code          string
	active_anomalies     int
	suppressed_anomalies int
	anomalies            []AnomalyFinding
	contributors         []AnomalyContributor
	expired_suppressions []string
}

struct CheckWithAnomaliesReport {
	forecast  Forecast
	anomalies AnomalyReport
}

struct PolicyCheckWithAnomaliesReport {
	policy_report PolicyCheckReport
	anomalies     AnomalyReport
}

fn parse_anomaly_options(args []string) !AnomalyOptions {
	mut values := map[string]string{}
	mut inputs := []AnomalyInput{}
	mut index := 0
	for index < args.len {
		flag := args[index]
		if flag !in ['--source', '--file', '-f', '--input', '--measure', '--as-of', '--lookback',
			'--threshold', '--suppressions', '--top'] {
			return error('unknown option "${flag}"')
		}
		if index + 1 >= args.len {
			return error('${flag} requires a value')
		}
		val := args[index + 1]
		if flag == '--input' {
			colon := val.index(':') or { return error('--input expects SOURCE:PATH, got "${val}"') }
			src := val[..colon]
			path := val[colon + 1..]
			if src == '' || path == '' {
				return error('--input expects SOURCE:PATH, got "${val}"')
			}
			inputs << AnomalyInput{
				source: src
				file:   path
			}
		} else if flag == '-f' {
			values['--file'] = val
		} else {
			values[flag] = val
		}
		index += 2
	}
	source := values['--source'] or { '' }
	file := values['--file'] or { '' }
	if inputs.len == 0 && (source == '' || file == '') {
		return error('anomalies requires --source and --file (or one or more --input SOURCE:PATH)')
	}
	if inputs.len > 0 && (source != '' || file != '') {
		return error('use either --source/--file or --input, not both')
	}
	top := (values['--top'] or { '5' }).int()
	if top <= 0 {
		return error('--top must be greater than zero')
	}
	options := AnomalyOptions{
		source:       source
		file:         file
		inputs:       inputs
		measure:      values['--measure'] or { 'credits' }
		as_of:        values['--as-of'] or { '' }
		lookback:     (values['--lookback'] or { '28' }).int()
		threshold:    (values['--threshold'] or { '3.5' }).f64()
		suppressions: values['--suppressions'] or { '' }
		top:          top
	}
	if options.lookback < min_baseline_days {
		return error('--lookback must be at least ${min_baseline_days}')
	}
	if options.threshold <= 0 {
		return error('--threshold must be greater than zero')
	}
	return options
}

fn load_anomaly_records(options AnomalyOptions) !([]UsageRecord, string, string) {
	if options.inputs.len == 0 {
		content := read_input_content(options.file)!
		records, unit := parse_records_for_source(options.source, content, options.measure)!
		return records, options.source, unit
	}
	mut all_records := []UsageRecord{}
	mut sources_seen := map[string]bool{}
	mut units_seen := map[string]bool{}
	mut last_source := ''
	mut last_unit := ''
	for inp in options.inputs {
		content := read_input_content(inp.file)!
		recs, unit := parse_records_for_source(inp.source, content, options.measure)!
		sources_seen[inp.source] = true
		units_seen[unit] = true
		last_source = inp.source
		last_unit = unit
		for r in recs {
			all_records << r
		}
	}
	source_label := if sources_seen.len == 1 { last_source } else { 'mixed' }
	unit_label := if units_seen.len == 1 { last_unit } else { 'mixed' }
	return all_records, source_label, unit_label
}

fn load_suppressions(path string) !SuppressionConfig {
	if path == '' {
		return SuppressionConfig{}
	}
	content := os.read_file(path)!
	return parse_suppressions(content)
}

fn parse_suppressions(content string) !SuppressionConfig {
	doc := yaml.parse_text(content)!
	root := yaml_as_map(doc.root, 'suppressions root')!
	version := if v := root['suppression_version'] {
		yaml_as_int(v, 'suppression_version')!
	} else {
		0
	}
	if version != suppression_schema_version {
		return error('suppression_version must be ${suppression_schema_version}, got ${version}')
	}
	mut rules := []SuppressionRule{}
	if raw := root['suppressions'] {
		items := yaml_as_list(raw, 'suppressions')!
		for i, item in items {
			m := yaml_as_map(item, 'suppressions[${i}]')!
			rule := SuppressionRule{
				id:          if v := m['id'] { yaml_as_string(v) } else { '' }
				reason:      if v := m['reason'] { yaml_as_string(v) } else { '' }
				start_date:  if v := m['start_date'] { yaml_as_string(v) } else { '' }
				end_date:    if v := m['end_date'] { yaml_as_string(v) } else { '' }
				expires_at:  if v := m['expires_at'] { yaml_as_string(v) } else { '' }
				source:      if v := m['source'] { yaml_as_string(v) } else { '' }
				dimension:   if v := m['dimension'] { yaml_as_string(v) } else { '' }
				value:       if v := m['value'] { yaml_as_string(v) } else { '' }
				reason_code: if v := m['reason_code'] { yaml_as_string(v) } else { '' }
			}
			if rule.id == '' {
				return error('suppressions[${i}] requires a non-empty id')
			}
			parse_date(rule.start_date) or {
				return error('suppressions[${i}] (${rule.id}) invalid start_date: ${err}')
			}
			parse_date(rule.end_date) or {
				return error('suppressions[${i}] (${rule.id}) invalid end_date: ${err}')
			}
			if rule.end_date < rule.start_date {
				return error('suppressions[${i}] (${rule.id}) end_date must not be before start_date')
			}
			parse_date(rule.expires_at) or {
				return error('suppressions[${i}] (${rule.id}) invalid expires_at: ${err}')
			}
			rules << rule
		}
	}
	return SuppressionConfig{
		suppression_version: version
		suppressions:        rules
	}
}

fn suppression_pattern_matches(pattern string, value string) bool {
	if pattern.ends_with('*') {
		return value.starts_with(pattern[..pattern.len - 1])
	}
	return pattern == value
}

fn suppression_matches(rule SuppressionRule, finding AnomalyFinding, report_source string) bool {
	if rule.source != '' && rule.source != report_source && !(finding.dimension == 'source'
		&& finding.value == rule.source) {
		return false
	}
	if rule.dimension != '' && rule.dimension != finding.dimension {
		return false
	}
	if rule.value != '' && !suppression_pattern_matches(rule.value, finding.value) {
		return false
	}
	if rule.reason_code != '' && rule.reason_code != finding.reason_code {
		return false
	}
	return true
}

fn record_dimension_value(rec UsageRecord, dim string) string {
	return match dim {
		'source' {
			rec.source
		}
		'user' {
			for k in ['user_id', 'user', 'enduser.id', 'actor'] {
				if v := rec.attributes[k] {
					if v != '' {
						return v
					}
				}
			}
			''
		}
		'project' {
			for k in ['scope', 'project_id', 'project', 'repository', 'repo', 'service.name'] {
				if v := rec.attributes[k] {
					if v != '' {
						return v
					}
				}
			}
			''
		}
		'model' {
			for k in ['gen_ai.request.model', 'gen_ai.response.model', 'model'] {
				if v := rec.attributes[k] {
					if v != '' {
						return v
					}
				}
			}
			''
		}
		'session' {
			for k in ['session.id', 'session_id', 'workflow.id', 'run.id'] {
				if v := rec.attributes[k] {
					if v != '' {
						return v
					}
				}
			}
			''
		}
		else {
			''
		}
	}
}

fn record_identifier(rec UsageRecord) string {
	for k in ['trace_id', 'record_id', 'span_id', 'session.id', 'session_id', 'workflow.id'] {
		if v := rec.attributes[k] {
			if v != '' {
				return v
			}
		}
	}
	return ''
}

fn append_unique_id(mut ids []string, id string) {
	if id == '' || ids.len >= max_record_ids_per_finding {
		return
	}
	if id !in ids {
		ids << id
	}
}

fn severity_for_score(score f64, threshold f64) string {
	return if score >= threshold * 2.0 { 'high' } else { 'medium' }
}

fn severity_rank(sev string) int {
	return match sev {
		'high' { 3 }
		'medium' { 2 }
		'info' { 1 }
		else { 0 }
	}
}

fn robust_scale(median f64, mad f64) f64 {
	return if mad > 0 { mad / 0.6745 } else { math.max(median * 0.1, 1.0) }
}

// detect_burn_spike compares the as-of day with the same day type (weekday or
// weekend) over the lookback window using a median/MAD robust z-score.
// Missing days in the window count as zero usage.
fn detect_burn_spike(series UsageSeries, options AnomalyOptions) !AnomalyReport {
	as_of_value := if options.as_of != '' { options.as_of } else { latest_date(series.days)! }
	as_of := parse_date(as_of_value)!
	mut by_date := map[string]f64{}
	for day in series.days {
		by_date[day.date] += day.amount
	}
	weekend := as_of.day_of_week() >= 6
	mut baseline := []f64{}
	for offset in 1 .. options.lookback + 1 {
		day := as_of.add_days(-offset)
		if (day.day_of_week() >= 6) == weekend {
			baseline << by_date[day.ymmdd()] or { 0.0 }
		}
	}
	value := by_date[as_of_value] or { 0.0 }
	mut report := AnomalyReport{
		source:        series.source
		unit:          series.unit
		as_of:         as_of_value
		day_type:      if weekend { 'weekend' } else { 'weekday' }
		baseline_days: baseline.len
		value:         round2(value)
		status:        'ok'
		severity:      'none'
	}
	earliest := earliest_date(series.days)
	if baseline.len < min_baseline_days / 2 || earliest > as_of.add_days(-options.lookback).ymmdd() {
		return AnomalyReport{
			...report
			status:      'insufficient_baseline'
			severity:    'info'
			reason_code: 'INSUFFICIENT_BASELINE'
		}
	}
	median := median_of(baseline)
	mad := median_of(baseline.map(math.abs(it - median)))
	scale := robust_scale(median, mad)
	score := (value - median) / scale
	report = AnomalyReport{
		...report
		median: round2(median)
		mad:    round2(mad)
		score:  round2(score)
	}
	if score >= options.threshold {
		sev := severity_for_score(score, options.threshold)
		return AnomalyReport{
			...report
			status:           'anomaly'
			severity:         sev
			reason_code:      'BURN_RATE_SPIKE'
			active_anomalies: 1
			anomalies:        [
				AnomalyFinding{
					dimension:           'total'
					value:               'all'
					reason_code:         'BURN_RATE_SPIKE'
					severity:            sev
					baseline_median:     round2(median)
					observed:            round2(value)
					delta:               round2(value - median)
					delta_share_percent: 100.0
					score:               round2(score)
				},
			]
		}
	}
	return report
}

// detect_anomalies_from_records performs linear-time O(N) baseline and per-dimension
// anomaly detection with explainable contributors, stable reason codes, and
// time-bounded suppressions.
fn detect_anomalies_from_records(records []UsageRecord, source string, unit string, options AnomalyOptions, supp SuppressionConfig) !AnomalyReport {
	if records.len == 0 {
		return error('usage input has no records')
	}
	mut earliest := records[0].date
	mut latest := records[0].date
	for rec in records {
		if rec.date < earliest {
			earliest = rec.date
		}
		if rec.date > latest {
			latest = rec.date
		}
	}
	as_of_value := if options.as_of != '' { options.as_of } else { latest }
	as_of := parse_date(as_of_value)!
	weekend := as_of.day_of_week() >= 6

	mut baseline_dates := []string{}
	mut baseline_date_set := map[string]bool{}
	for offset in 1 .. options.lookback + 1 {
		day := as_of.add_days(-offset)
		if (day.day_of_week() >= 6) == weekend {
			d := day.ymmdd()
			baseline_dates << d
			baseline_date_set[d] = true
		}
	}

	dimensions := ['source', 'user', 'project', 'model', 'session']
	mut total_by_date := map[string]f64{}
	mut dim_by_date := map[string]map[string]map[string]f64{}
	for dim in dimensions {
		dim_by_date[dim] = map[string]map[string]f64{}
	}
	mut sessions_by_date := map[string]map[string]bool{}
	mut dim_record_ids := map[string]map[string][]string{}
	for dim in dimensions {
		dim_record_ids[dim] = map[string][]string{}
	}
	mut total_record_ids := []string{}

	// Single linear pass over all records: O(N).
	for rec in records {
		in_baseline := baseline_date_set[rec.date] or { false }
		is_as_of := rec.date == as_of_value
		if !in_baseline && !is_as_of {
			continue
		}
		total_by_date[rec.date] += rec.amount
		rid := if is_as_of { record_identifier(rec) } else { '' }
		if is_as_of && rid != '' {
			append_unique_id(mut total_record_ids, rid)
		}
		for dim in dimensions {
			val := record_dimension_value(rec, dim)
			if val == '' {
				continue
			}
			if val !in dim_by_date[dim] {
				dim_by_date[dim][val] = map[string]f64{}
			}
			dim_by_date[dim][val][rec.date] += rec.amount
			if is_as_of && rid != '' {
				mut ids := dim_record_ids[dim][val] or { []string{} }
				append_unique_id(mut ids, rid)
				dim_record_ids[dim][val] = ids
			}
			if dim == 'session' {
				if rec.date !in sessions_by_date {
					sessions_by_date[rec.date] = map[string]bool{}
				}
				sessions_by_date[rec.date][val] = true
			}
		}
	}

	mut baseline := []f64{cap: baseline_dates.len}
	for d in baseline_dates {
		baseline << total_by_date[d] or { 0.0 }
	}
	value := total_by_date[as_of_value] or { 0.0 }
	mut report := AnomalyReport{
		source:        source
		unit:          unit
		as_of:         as_of_value
		day_type:      if weekend { 'weekend' } else { 'weekday' }
		baseline_days: baseline.len
		value:         round2(value)
		status:        'ok'
		severity:      'none'
	}
	if baseline.len < min_baseline_days / 2 || earliest > as_of.add_days(-options.lookback).ymmdd() {
		return AnomalyReport{
			...report
			status:      'insufficient_baseline'
			severity:    'info'
			reason_code: 'INSUFFICIENT_BASELINE'
		}
	}

	median := median_of(baseline)
	mad := median_of(baseline.map(math.abs(it - median)))
	scale := robust_scale(median, mad)
	score := (value - median) / scale
	total_delta := value - median
	share_denom := if total_delta > 0 { total_delta } else { math.max(value, 1.0) }

	mut findings := []AnomalyFinding{}
	mut contributors := []AnomalyContributor{}

	total_record_ids.sort()
	if score >= options.threshold {
		findings << AnomalyFinding{
			dimension:           'total'
			value:               'all'
			reason_code:         'BURN_RATE_SPIKE'
			severity:            severity_for_score(score, options.threshold)
			baseline_median:     round2(median)
			observed:            round2(value)
			delta:               round2(total_delta)
			delta_share_percent: 100.0
			score:               round2(score)
			record_ids:          total_record_ids
		}
	}

	// Per-dimension spikes, new high-volume actors, and contributors.
	// For ephemeral sessions, build the baseline distribution of per-session
	// amounts so normal daily session IDs do not false-positive against zero.
	mut baseline_session_amounts := []f64{}
	for val, by_d in dim_by_date['session'] {
		_ = val
		for d in baseline_dates {
			if amt := by_d[d] {
				if amt > 0 {
					baseline_session_amounts << amt
				}
			}
		}
	}
	sess_base_med := median_of(baseline_session_amounts)
	sess_base_mad := median_of(baseline_session_amounts.map(math.abs(it - sess_base_med)))
	sess_base_scale := robust_scale(sess_base_med, sess_base_mad)

	for dim in dimensions {
		// Skip single-source 'source' breakdown when it merely mirrors total.
		if dim == 'source' && dim_by_date['source'].len <= 1 {
			continue
		}
		mut vals := dim_by_date[dim].keys()
		vals.sort()
		for val in vals {
			observed := dim_by_date[dim][val][as_of_value] or { 0.0 }
			if observed <= 0 {
				continue
			}
			mut d_med := 0.0
			mut d_scale := 1.0
			mut seen_in_baseline := false
			if dim == 'session' {
				d_med = sess_base_med
				d_scale = sess_base_scale
				seen_in_baseline = baseline_session_amounts.len > 0
			} else {
				mut d_base := []f64{cap: baseline_dates.len}
				for d in baseline_dates {
					amt := dim_by_date[dim][val][d] or { 0.0 }
					if amt > 0 {
						seen_in_baseline = true
					}
					d_base << amt
				}
				d_med = median_of(d_base)
				d_mad := median_of(d_base.map(math.abs(it - d_med)))
				d_scale = robust_scale(d_med, d_mad)
			}
			d_delta := observed - d_med
			d_score := d_delta / d_scale
			d_share := if d_delta > 0 { math.min(d_delta / share_denom * 100.0, 100.0) } else { 0.0 }
			mut ids := (dim_record_ids[dim][val] or { []string{} }).clone()
			ids.sort()

			if d_delta > 0 {
				contributors << AnomalyContributor{
					dimension:           dim
					value:               val
					baseline_median:     round2(d_med)
					observed:            round2(observed)
					delta:               round2(d_delta)
					delta_share_percent: round2(d_share)
					record_ids:          ids
				}
			}

			if !seen_in_baseline && dim in ['user', 'project', 'source'] {
				min_new_actor_spend := math.max(median * 0.25, 1.0)
				if observed >= min_new_actor_spend && d_score >= options.threshold {
					findings << AnomalyFinding{
						dimension:           dim
						value:               val
						reason_code:         'NEW_HIGH_VOLUME_ACTOR'
						severity:            severity_for_score(d_score, options.threshold)
						baseline_median:     0.0
						observed:            round2(observed)
						delta:               round2(observed)
						delta_share_percent: round2(d_share)
						score:               round2(d_score)
						record_ids:          ids
					}
					continue
				}
			}

			if d_score >= options.threshold && d_delta > 0 {
				findings << AnomalyFinding{
					dimension:           dim
					value:               val
					reason_code:         'BURN_RATE_SPIKE'
					severity:            severity_for_score(d_score, options.threshold)
					baseline_median:     round2(d_med)
					observed:            round2(observed)
					delta:               round2(d_delta)
					delta_share_percent: round2(d_share)
					score:               round2(d_score)
					record_ids:          ids
				}
			}
		}
	}

	// MODEL_MIX_SHIFT: detect substantial shift in model share on as_of vs baseline.
	if dim_by_date['model'].len > 0 && value > 0 {
		mut baseline_model_total := 0.0
		mut baseline_by_model := map[string]f64{}
		mut as_of_model_total := 0.0
		mut model_keys := dim_by_date['model'].keys()
		model_keys.sort()
		for m in model_keys {
			as_of_model_total += dim_by_date['model'][m][as_of_value] or { 0.0 }
			for d in baseline_dates {
				amt := dim_by_date['model'][m][d] or { 0.0 }
				baseline_by_model[m] += amt
				baseline_model_total += amt
			}
		}
		if baseline_model_total > 0 && as_of_model_total > 0 {
			for m in model_keys {
				obs := dim_by_date['model'][m][as_of_value] or { 0.0 }
				if obs <= 0 {
					continue
				}
				base_share := (baseline_by_model[m] or { 0.0 }) / baseline_model_total
				cur_share := obs / as_of_model_total
				shift := cur_share - base_share
				if shift >= 0.25 && obs >= math.max(median * 0.2, 1.0) {
					mut d_base := []f64{cap: baseline_dates.len}
					for d in baseline_dates {
						d_base << dim_by_date['model'][m][d] or { 0.0 }
					}
					d_med := median_of(d_base)
					d_delta := obs - d_med
					d_share := if d_delta > 0 {
						math.min(d_delta / share_denom * 100.0, 100.0)
					} else {
						0.0
					}
					mut ids := (dim_record_ids['model'][m] or { []string{} }).clone()
					ids.sort()
					shift_score := shift * 10.0
					findings << AnomalyFinding{
						dimension:           'model'
						value:               m
						reason_code:         'MODEL_MIX_SHIFT'
						severity:            if shift >= 0.5 { 'high' } else { 'medium' }
						baseline_median:     round2(d_med)
						observed:            round2(obs)
						delta:               round2(d_delta)
						delta_share_percent: round2(d_share)
						score:               round2(shift_score)
						record_ids:          ids
					}
				}
			}
		}
	}

	// SESSION_COUNT_SURGE: distinct session count on as_of vs baseline days.
	as_of_sessions := if m := sessions_by_date[as_of_value] { m.len } else { 0 }
	if as_of_sessions > 0 {
		mut s_base := []f64{cap: baseline_dates.len}
		mut had_baseline_sessions := false
		for d in baseline_dates {
			cnt := if m := sessions_by_date[d] { f64(m.len) } else { 0.0 }
			if cnt > 0 {
				had_baseline_sessions = true
			}
			s_base << cnt
		}
		if had_baseline_sessions {
			s_med := median_of(s_base)
			s_mad := median_of(s_base.map(math.abs(it - s_med)))
			s_scale := robust_scale(s_med, s_mad)
			s_delta := f64(as_of_sessions) - s_med
			s_score := s_delta / s_scale
			if s_score >= options.threshold && s_delta > 0 {
				mut s_ids := sessions_by_date[as_of_value].keys()
				s_ids.sort()
				if s_ids.len > max_record_ids_per_finding {
					s_ids = s_ids[..max_record_ids_per_finding].clone()
				}
				findings << AnomalyFinding{
					dimension:           'session'
					value:               'distinct_sessions'
					reason_code:         'SESSION_COUNT_SURGE'
					severity:            severity_for_score(s_score, options.threshold)
					baseline_median:     round2(s_med)
					observed:            round2(f64(as_of_sessions))
					delta:               round2(s_delta)
					delta_share_percent: 100.0
					score:               round2(s_score)
					record_ids:          s_ids
				}
			}
		}
	}

	// Apply time-bounded suppressions and track expired rules.
	mut expired := []string{}
	mut active_rules := []SuppressionRule{}
	for rule in supp.suppressions {
		if as_of_value > rule.expires_at {
			expired << rule.id
			continue
		}
		if as_of_value >= rule.start_date && as_of_value <= rule.end_date {
			active_rules << rule
		}
	}
	expired.sort()

	mut active_count := 0
	mut suppressed_count := 0
	for i in 0 .. findings.len {
		for rule in active_rules {
			if suppression_matches(rule, findings[i], source) {
				findings[i] = AnomalyFinding{
					...findings[i]
					suppressed:     true
					suppression_id: rule.id
				}
				break
			}
		}
		if findings[i].suppressed {
			suppressed_count++
		} else {
			active_count++
		}
	}

	// Deterministic ordering for contributors and findings.
	contributors.sort_with_compare(fn (a &AnomalyContributor, b &AnomalyContributor) int {
		if a.delta != b.delta {
			return if a.delta > b.delta { -1 } else { 1 }
		}
		if a.dimension != b.dimension {
			return compare_strings(a.dimension, b.dimension)
		}
		return compare_strings(a.value, b.value)
	})
	if contributors.len > options.top {
		contributors = contributors[..options.top].clone()
	}

	findings.sort_with_compare(fn (a &AnomalyFinding, b &AnomalyFinding) int {
		if a.suppressed != b.suppressed {
			return if !a.suppressed { -1 } else { 1 }
		}
		if a.dimension == 'total' && b.dimension != 'total' {
			return -1
		}
		if b.dimension == 'total' && a.dimension != 'total' {
			return 1
		}
		ra := severity_rank(a.severity)
		rb := severity_rank(b.severity)
		if ra != rb {
			return if ra > rb { -1 } else { 1 }
		}
		if a.score != b.score {
			return if a.score > b.score { -1 } else { 1 }
		}
		if a.dimension != b.dimension {
			return compare_strings(a.dimension, b.dimension)
		}
		if a.value != b.value {
			return compare_strings(a.value, b.value)
		}
		return compare_strings(a.reason_code, b.reason_code)
	})

	mut status := 'ok'
	mut severity := 'none'
	mut reason_code := ''
	if active_count > 0 {
		status = 'anomaly'
		reason_code = findings[0].reason_code
		for f in findings {
			if !f.suppressed && severity_rank(f.severity) > severity_rank(severity) {
				severity = f.severity
			}
		}
	} else if suppressed_count > 0 {
		status = 'suppressed'
		severity = 'info'
		reason_code = 'SUPPRESSED'
	}

	return AnomalyReport{
		...report
		median:               round2(median)
		mad:                  round2(mad)
		score:                round2(score)
		status:               status
		severity:             severity
		reason_code:          reason_code
		active_anomalies:     active_count
		suppressed_anomalies: suppressed_count
		anomalies:            findings
		contributors:         contributors
		expired_suppressions: expired
	}
}

fn earliest_date(days []DailyUsage) string {
	mut earliest := ''
	for day in days {
		if earliest == '' || day.date < earliest {
			earliest = day.date
		}
	}
	return earliest
}

fn median_of(values []f64) f64 {
	if values.len == 0 {
		return 0
	}
	mut sorted := values.clone()
	sorted.sort()
	middle := sorted.len / 2
	return if sorted.len % 2 == 1 {
		sorted[middle]
	} else {
		(sorted[middle - 1] + sorted[middle]) / 2
	}
}
