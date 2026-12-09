module main

import math
import os
import time
import yaml

struct Policy {
	policy_version int
	unattributed   UnattributedConfig
	scopes         []ScopeConfig
	rules          []AttributionRule
}

struct UnattributedConfig {
	default_scope string
	warn          bool
}

struct ScopeConfig {
	id           string
	parent       string
	period       string = 'custom'
	period_start string
	period_end   string
	budget       f64
	unit         string
	warn_at      f64 = 80.0
	stop_at      f64 = 100.0
}

struct AttributionRule {
	id          string
	scope       string
	source      string
	match_rules map[string]string
}

struct ScopeResult {
	id               string
	parent           string
	period           string
	period_start     string
	period_end       string
	unit             string
	used             f64
	budget           f64
	used_percent     f64
	daily_rate       f64
	forecast         f64
	forecast_percent f64
	remaining        f64
	runway_days      f64
	exhaustion_date  string
	status           string
	matched_rules    []string
}

struct PolicyCheckReport {
	version              int = 1
	policy_version       int = 1
	source               string
	unit                 string
	as_of                string
	scope_filter         string
	unattributed_used    f64
	unattributed_warning bool
	status               string
	scopes               []ScopeResult
}

struct PolicyValidationResult {
	valid          bool
	policy_version int
	scopes         int
	rules          int
	errors         []string
}

fn load_policy(path string) !Policy {
	content := os.read_file(path)!
	return parse_policy(content)
}

fn parse_policy(content string) !Policy {
	doc := yaml.parse_text(content)!
	root := yaml_as_map(doc.root, 'policy root')!
	policy_version := if v := root['policy_version'] {
		yaml_as_int(v, 'policy_version')!
	} else {
		0
	}
	mut unattr := UnattributedConfig{}
	if u_raw := root['unattributed'] {
		if u_raw !is yaml.Null {
			u_map := yaml_as_map(u_raw, 'unattributed')!
			unattr = UnattributedConfig{
				default_scope: if v := u_map['default_scope'] {
					yaml_as_string(v)
				} else {
					''
				}
				warn:          if v := u_map['warn'] {
					yaml_as_bool(v, 'unattributed.warn')!
				} else {
					false
				}
			}
		}
	}
	mut scopes := []ScopeConfig{}
	if s_raw := root['scopes'] {
		s_list := yaml_as_list(s_raw, 'scopes')!
		for i, item in s_list {
			m := yaml_as_map(item, 'scopes[${i}]')!
			period := if v := m['period'] { yaml_as_string(v) } else { 'custom' }
			warn_at := if v := m['warn_at'] {
				yaml_as_f64(v, 'scopes[${i}].warn_at')!
			} else {
				80.0
			}
			stop_at := if v := m['stop_at'] {
				yaml_as_f64(v, 'scopes[${i}].stop_at')!
			} else {
				100.0
			}
			budget := if v := m['budget'] {
				yaml_as_f64(v, 'scopes[${i}].budget')!
			} else {
				0.0
			}
			scopes << ScopeConfig{
				id:           if v := m['id'] { yaml_as_string(v) } else { '' }
				parent:       if v := m['parent'] { yaml_as_string(v) } else { '' }
				period:       if period == '' { 'custom' } else { period }
				period_start: if v := m['period_start'] { yaml_as_string(v) } else { '' }
				period_end:   if v := m['period_end'] { yaml_as_string(v) } else { '' }
				budget:       budget
				unit:         if v := m['unit'] { yaml_as_string(v) } else { '' }
				warn_at:      warn_at
				stop_at:      stop_at
			}
		}
	}
	mut rules := []AttributionRule{}
	if r_raw := root['rules'] {
		if r_raw !is yaml.Null {
			r_list := yaml_as_list(r_raw, 'rules')!
			for i, item in r_list {
				m := yaml_as_map(item, 'rules[${i}]')!
				mut match_map := map[string]string{}
				if mm_raw := m['match'] {
					if mm_raw !is yaml.Null {
						mm := yaml_as_map(mm_raw, 'rules[${i}].match')!
						for k, v in mm {
							match_map[k] = yaml_as_string(v)
						}
					}
				}
				rules << AttributionRule{
					id:          if v := m['id'] { yaml_as_string(v) } else { '' }
					scope:       if v := m['scope'] { yaml_as_string(v) } else { '' }
					source:      if v := m['source'] { yaml_as_string(v) } else { '' }
					match_rules: match_map
				}
			}
		}
	}
	return Policy{
		policy_version: policy_version
		unattributed:   unattr
		scopes:         scopes
		rules:          rules
	}
}

fn yaml_as_map(v yaml.Any, name string) !map[string]yaml.Any {
	if v is map[string]yaml.Any {
		return v
	}
	return error('${name} must be a mapping')
}

fn yaml_as_list(v yaml.Any, name string) ![]yaml.Any {
	if v is []yaml.Any {
		return v
	}
	return error('${name} must be a list')
}

fn yaml_as_string(v yaml.Any) string {
	return match v {
		string { v }
		int { '${v}' }
		i64 { '${v}' }
		u64 { '${v}' }
		f64 { '${v}' }
		bool { '${v}' }
		else { '' }
	}
}

fn yaml_as_int(v yaml.Any, name string) !int {
	return match v {
		int { v }
		i64 { int(v) }
		u64 { int(v) }
		else { error('${name} must be an integer') }
	}
}

fn yaml_as_f64(v yaml.Any, name string) !f64 {
	return match v {
		f64 { v }
		int { f64(v) }
		i64 { f64(v) }
		u64 { f64(v) }
		else { error('${name} must be a number') }
	}
}

fn yaml_as_bool(v yaml.Any, name string) !bool {
	return match v {
		bool { v }
		else { error('${name} must be a boolean') }
	}
}

fn validate_policy(policy Policy) []string {
	mut errs := []string{}
	if policy.policy_version != 1 {
		errs << 'policy_version must be 1 (got ${policy.policy_version})'
	}
	if policy.scopes.len == 0 {
		errs << 'policy must define at least one scope'
	}
	mut scope_map := map[string]ScopeConfig{}
	for scope in policy.scopes {
		if scope.id == '' {
			errs << 'every scope must have a non-empty id'
			continue
		}
		if scope.id in scope_map {
			errs << 'duplicate scope id "${scope.id}"'
		} else {
			scope_map[scope.id] = scope
		}
		if scope.budget <= 0 {
			errs << 'scope "${scope.id}" budget must be greater than zero'
		}
		if scope.warn_at <= 0 || scope.stop_at <= scope.warn_at {
			errs << 'scope "${scope.id}" requires 0 < warn_at < stop_at'
		}
		if scope.period !in ['monthly', 'quarterly', 'custom'] {
			errs << 'scope "${scope.id}" has invalid period "${scope.period}" (expected monthly, quarterly, or custom)'
		} else if scope.period == 'custom' {
			if scope.period_start == '' || scope.period_end == '' {
				errs << 'scope "${scope.id}" with custom period requires period_start and period_end'
			} else {
				validate_date_range(scope.id, scope.period_start, scope.period_end, mut errs)
			}
		} else if scope.period_start != '' || scope.period_end != '' {
			if scope.period_start == '' || scope.period_end == '' {
				errs << 'scope "${scope.id}" must set both period_start and period_end if either is set'
			} else {
				validate_date_range(scope.id, scope.period_start, scope.period_end, mut errs)
			}
		}
	}
	mut has_children := map[string]bool{}
	for scope in policy.scopes {
		if scope.parent == '' {
			continue
		}
		if scope.parent !in scope_map {
			errs << 'scope "${scope.id}" references unknown parent "${scope.parent}"'
		} else {
			has_children[scope.parent] = true
		}
	}
	// Detect cycles in parent pointers.
	mut state := map[string]int{} // 0=unvisited, 1=visiting, 2=visited
	for scope in policy.scopes {
		if scope.id == '' || state[scope.id] != 0 {
			continue
		}
		mut curr := scope.id
		mut path := []string{}
		for curr != '' {
			if state[curr] == 1 {
				errs << 'cycle detected in scope hierarchy involving "${curr}"'
				break
			}
			if state[curr] == 2 {
				break
			}
			state[curr] = 1
			path << curr
			if parent_scope := scope_map[curr] {
				if parent_scope.parent != '' && parent_scope.parent in scope_map {
					curr = parent_scope.parent
				} else {
					curr = ''
				}
			} else {
				curr = ''
			}
		}
		for node in path {
			state[node] = 2
		}
	}
	if policy.unattributed.default_scope != '' {
		ds := policy.unattributed.default_scope
		if ds !in scope_map {
			errs << 'unattributed.default_scope references unknown scope "${ds}"'
		} else if has_children[ds] {
			errs << 'unattributed.default_scope "${ds}" must be a leaf scope'
		}
	}
	mut seen_rules := map[string]bool{}
	for i, rule in policy.rules {
		if rule.id == '' {
			errs << 'rules[${i}] must have a non-empty id'
		} else if seen_rules[rule.id] {
			errs << 'duplicate rule id "${rule.id}"'
		} else {
			seen_rules[rule.id] = true
		}
		if rule.scope == '' || rule.scope !in scope_map {
			errs << 'rule "${rule.id}" references unknown scope "${rule.scope}"'
		} else if has_children[rule.scope] {
			errs << 'rule "${rule.id}" targets non-leaf scope "${rule.scope}"'
		}
		if rule.source !in ['', 'devin', 'factory', 'cosmos'] {
			errs << 'rule "${rule.id}" has unsupported source "${rule.source}"'
		}
		for j in 0 .. i {
			prev := policy.rules[j]
			if rule_shadows(prev, rule) {
				errs << 'rule "${rule.id}" can never match because it is shadowed by earlier rule "${prev.id}"'
				break
			}
		}
	}
	return errs
}

fn validate_date_range(scope_id string, start_str string, end_str string, mut errs []string) {
	start := parse_date(start_str) or {
		errs << 'scope "${scope_id}" has invalid period_start "${start_str}"'
		return
	}
	end := parse_date(end_str) or {
		errs << 'scope "${scope_id}" has invalid period_end "${end_str}"'
		return
	}
	if end.unix() < start.unix() {
		errs << 'scope "${scope_id}" period_end must not be before period_start'
	}
}

fn pattern_covers(broader string, narrower string) bool {
	if broader == '*' || broader == narrower {
		return true
	}
	if broader.ends_with('*') {
		prefix := broader[..broader.len - 1]
		return narrower.starts_with(prefix)
	}
	return false
}

fn rule_shadows(earlier AttributionRule, later AttributionRule) bool {
	if earlier.source != '' && earlier.source != later.source {
		return false
	}
	for k, ev in earlier.match_rules {
		lv := later.match_rules[k] or { return false }
		if !pattern_covers(ev, lv) {
			return false
		}
	}
	return true
}

fn match_value(pattern string, actual string) bool {
	if pattern == '*' {
		return actual != ''
	}
	if pattern.ends_with('*') {
		return actual.starts_with(pattern[..pattern.len - 1])
	}
	return actual == pattern
}

fn rule_matches_record(rule AttributionRule, rec UsageRecord) bool {
	if rule.source != '' && rule.source != rec.source {
		return false
	}
	for k, pat in rule.match_rules {
		actual := rec.attributes[k] or { return false }
		if !match_value(pat, actual) {
			return false
		}
	}
	return true
}

fn resolve_scope_period(scope ScopeConfig, as_of time.Time) !(string, string) {
	if scope.period_start != '' && scope.period_end != '' {
		return scope.period_start, scope.period_end
	}
	year := as_of.year
	month := as_of.month
	match scope.period {
		'monthly' {
			start_str := '${year:04d}-${month:02d}-01'
			last_day := days_in_month(year, month)
			end_str := '${year:04d}-${month:02d}-${last_day:02d}'
			return start_str, end_str
		}
		'quarterly' {
			q_start_month := ((month - 1) / 3) * 3 + 1
			q_end_month := q_start_month + 2
			last_day := days_in_month(year, q_end_month)
			start_str := '${year:04d}-${q_start_month:02d}-01'
			end_str := '${year:04d}-${q_end_month:02d}-${last_day:02d}'
			return start_str, end_str
		}
		else {
			return error('scope "${scope.id}" requires period_start and period_end')
		}
	}
}

fn days_in_month(year int, month int) int {
	return match month {
		1, 3, 5, 7, 8, 10, 12 {
			31
		}
		4, 6, 9, 11 {
			30
		}
		2 {
			if (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 {
				29
			} else {
				28
			}
		}
		else {
			30
		}
	}
}

fn latest_record_date(records []UsageRecord) !string {
	if records.len == 0 {
		return error('usage input has no dated entries')
	}
	mut latest := records[0].date
	for rec in records[1..] {
		if rec.date > latest {
			latest = rec.date
		}
	}
	return latest
}

fn status_rank(status string) int {
	return match status {
		'stop' { 2 }
		'warning' { 1 }
		else { 0 }
	}
}

fn evaluate_policy(records []UsageRecord, source string, unit string, policy Policy, options Options) !PolicyCheckReport {
	errs := validate_policy(policy)
	if errs.len > 0 {
		return error('invalid policy: ${errs.join('; ')}')
	}
	mut scope_map := map[string]ScopeConfig{}
	mut children_map := map[string][]string{}
	for scope in policy.scopes {
		scope_map[scope.id] = scope
		if scope.parent != '' {
			children_map[scope.parent] << scope.id
		}
	}
	if options.scope != '' && options.scope !in scope_map {
		return error('unknown scope "${options.scope}"')
	}
	as_of_value := if options.as_of != '' {
		options.as_of
	} else {
		latest_record_date(records)!
	}
	as_of := parse_date(as_of_value)!

	// Attribute each record to at most one leaf scope (first matching rule wins).
	mut leaf_records := map[string][]UsageRecord{}
	mut matched_rule_set := map[string]map[string]bool{}
	mut unattributed_records := []UsageRecord{}
	for rec in records {
		mut matched := false
		for rule in policy.rules {
			if rule_matches_record(rule, rec) {
				leaf_records[rule.scope] << rec
				if rule.scope !in matched_rule_set {
					matched_rule_set[rule.scope] = map[string]bool{}
				}
				matched_rule_set[rule.scope][rule.id] = true
				matched = true
				break
			}
		}
		if !matched {
			unattributed_records << rec
			if policy.unattributed.default_scope != '' {
				leaf_records[policy.unattributed.default_scope] << rec
			}
		}
	}

	// Collect subtree scope ids for roll-up.
	mut descendants := map[string][]string{}
	for scope in policy.scopes {
		descendants[scope.id] = collect_subtree(scope.id, children_map)
	}

	// Compute per-scope forecasts.
	mut results_by_id := map[string]ScopeResult{}
	for scope in policy.scopes {
		p_start_str, p_end_str := resolve_scope_period(scope, as_of)!
		start := parse_date(p_start_str)!
		end := parse_date(p_end_str)!
		if as_of.unix() < start.unix() || as_of.unix() > end.unix() {
			return error('as-of date ${as_of_value} falls outside scope "${scope.id}" period ${p_start_str}..${p_end_str}')
		}
		mut used := 0.0
		mut rules_for_scope := []string{}
		mut seen_rule := map[string]bool{}
		for sub_id in descendants[scope.id] {
			for rec in leaf_records[sub_id] {
				d := parse_date(rec.date)!
				if d.unix() >= start.unix() && d.unix() <= as_of.unix() {
					used += rec.amount
				}
			}
			for rule in policy.rules {
				if rule.id in matched_rule_set[sub_id] && !seen_rule[rule.id] {
					seen_rule[rule.id] = true
					rules_for_scope << rule.id
				}
			}
		}
		elapsed_days := days_inclusive(start, as_of)
		period_days := days_inclusive(start, end)
		daily_rate := used / f64(elapsed_days)
		projected := daily_rate * f64(period_days)
		used_percent := used / scope.budget * 100.0
		forecast_percent := projected / scope.budget * 100.0
		remaining := math.max(scope.budget - used, 0.0)
		runway_days := if daily_rate > 0 { remaining / daily_rate } else { 0.0 }
		mut exhaustion_date := ''
		if daily_rate > 0 {
			days_to_budget := int(math.ceil(scope.budget / daily_rate)) - 1
			exhaustion := start.add_days(days_to_budget)
			if exhaustion.unix() <= end.unix() {
				exhaustion_date = exhaustion.ymmdd()
			}
		}
		status := if forecast_percent >= scope.stop_at {
			'stop'
		} else if forecast_percent >= scope.warn_at {
			'warning'
		} else {
			'ok'
		}
		results_by_id[scope.id] = ScopeResult{
			id:               scope.id
			parent:           scope.parent
			period:           scope.period
			period_start:     p_start_str
			period_end:       p_end_str
			unit:             if scope.unit != '' { scope.unit } else { unit }
			used:             round2(used)
			budget:           round2(scope.budget)
			used_percent:     round2(used_percent)
			daily_rate:       round2(daily_rate)
			forecast:         round2(projected)
			forecast_percent: round2(forecast_percent)
			remaining:        round2(remaining)
			runway_days:      round2(runway_days)
			exhaustion_date:  exhaustion_date
			status:           status
			matched_rules:    rules_for_scope
		}
	}

	// Apply parent stop override: if any ancestor is 'stop', child becomes 'stop'.
	mut effective_status := map[string]string{}
	for scope in policy.scopes {
		mut st := results_by_id[scope.id].status
		mut ancestor := scope.parent
		for ancestor != '' {
			if results_by_id[ancestor].status == 'stop' {
				st = 'stop'
				break
			}
			ancestor = scope_map[ancestor].parent
		}
		effective_status[scope.id] = st
	}

	// Filter to requested subtree if --scope is provided.
	mut allowed := map[string]bool{}
	if options.scope != '' {
		for id in descendants[options.scope] {
			allowed[id] = true
		}
	} else {
		for scope in policy.scopes {
			allowed[scope.id] = true
		}
	}

	mut out_scopes := []ScopeResult{}
	mut overall_status := 'ok'
	for scope in policy.scopes {
		if !allowed[scope.id] {
			continue
		}
		res := results_by_id[scope.id]
		st := effective_status[scope.id]
		if status_rank(st) > status_rank(overall_status) {
			overall_status = st
		}
		out_scopes << ScopeResult{
			...res
			status: st
		}
	}

	mut unattr_used := 0.0
	for rec in unattributed_records {
		d := parse_date(rec.date)!
		if d.unix() <= as_of.unix() {
			unattr_used += rec.amount
		}
	}
	unattr_warn := policy.unattributed.warn && unattr_used > 0
	if unattr_warn && status_rank('warning') > status_rank(overall_status) {
		overall_status = 'warning'
	}

	return PolicyCheckReport{
		policy_version:       policy.policy_version
		source:               source
		unit:                 unit
		as_of:                as_of_value
		scope_filter:         options.scope
		unattributed_used:    round2(unattr_used)
		unattributed_warning: unattr_warn
		status:               overall_status
		scopes:               out_scopes
	}
}

fn collect_subtree(root string, children_map map[string][]string) []string {
	mut out := [root]
	for child in children_map[root] {
		out << collect_subtree(child, children_map)
	}
	return out
}
