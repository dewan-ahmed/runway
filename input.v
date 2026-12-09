module main

import json
import os
import strconv
import time

struct DevinConsumption {
	total_acus          f64
	org_id              string
	organization_id     string
	user_id             string
	project_id          string
	repository          string
	repo                string
	consumption_by_date []DevinDay
}

struct DevinDay {
	date            int
	acus            f64
	id              string
	session_id      string
	org_id          string
	organization_id string
	user_id         string
	project_id      string
	repository      string
	repo            string
	model           string
}

struct FactoryConsumption {
	org_id string
	data   []FactoryDay
}

struct FactoryDay {
	date            string
	billable_tokens f64
	id              string
	session_id      string
	org_id          string
	user_id         string
	user            string
	project         string
	project_id      string
	repository      string
	repo            string
	model           string
}

struct OtlpExport {
	resource_spans []OtlpResourceSpans @[json: resourceSpans]
}

struct OtlpResource {
	attributes []OtlpKeyValue
}

struct OtlpResourceSpans {
	resource    OtlpResource
	scope_spans []OtlpScopeSpans @[json: scopeSpans]
}

struct OtlpScopeSpans {
	spans []OtlpSpan
}

struct OtlpSpan {
	trace_id             string @[json: traceId]
	span_id              string @[json: spanId]
	start_time_unix_nano string @[json: startTimeUnixNano]
	attributes           []OtlpKeyValue
}

struct OtlpKeyValue {
	key   string
	value OtlpAnyValue
}

struct OtlpAnyValue {
	string_value string @[json: stringValue]
	int_value    string @[json: intValue]
	double_value f64    @[json: doubleValue]
}

fn load_usage(options Options) !UsageSeries {
	content := read_input_content(options.file)!
	return parse_usage_for_source(options.source, content, options.measure)
}

fn parse_usage_for_source(source string, content string, measure string) !UsageSeries {
	return match source {
		'devin' { parse_devin(content)! }
		'factory' { parse_factory(content)! }
		'cosmos' { parse_cosmos(content, measure)! }
		else { error('unsupported source "${source}"') }
	}
}

fn parse_devin(content string) !UsageSeries {
	response := json.decode(DevinConsumption, content)!
	mut days := []DailyUsage{}
	for entry in response.consumption_by_date {
		days << DailyUsage{
			date:   time.unix(i64(entry.date)).ymmdd()
			amount: entry.acus
		}
	}
	if days.len == 0 {
		return error('Devin input has no consumption_by_date entries')
	}
	return UsageSeries{
		source: 'devin'
		unit:   'ACU'
		days:   days
	}
}

fn parse_factory(content string) !UsageSeries {
	response := json.decode(FactoryConsumption, content)!
	mut days := []DailyUsage{}
	for entry in response.data {
		if entry.date != '' {
			days << DailyUsage{
				date:   entry.date
				amount: entry.billable_tokens
			}
		}
	}
	if days.len == 0 {
		return error('Factory input has no dated data entries')
	}
	return UsageSeries{
		source: 'factory'
		unit:   'credits'
		days:   days
	}
}

fn parse_cosmos(content string, measure string) !UsageSeries {
	attribute := match measure {
		'credits' { 'cosmos.credits' }
		'cost' { 'cosmos.cost_usd' }
		else { return error('Cosmos measure must be "credits" or "cost"') }
	}

	export := json.decode(OtlpExport, content)!
	mut totals := map[string]f64{}
	for resource in export.resource_spans {
		for scope in resource.scope_spans {
			for span in scope.spans {
				if span.start_time_unix_nano.len < 10 {
					continue
				}
				seconds := strconv.parse_int(span.start_time_unix_nano[..10], 10, 64) or {
					continue
				}
				for item in span.attributes {
					if item.key == attribute {
						date := time.unix(seconds).ymmdd()
						totals[date] += item.value.double_value
					}
				}
			}
		}
	}
	mut days := []DailyUsage{}
	for date, amount in totals {
		days << DailyUsage{
			date:   date
			amount: amount
		}
	}
	if days.len == 0 {
		return error('Cosmos input has no ${attribute} span attributes')
	}
	return UsageSeries{
		source: 'cosmos'
		unit:   if measure == 'cost' { 'USD' } else { 'credits' }
		days:   days
	}
}

fn load_records(options Options) !([]UsageRecord, string) {
	content := read_input_content(options.file)!
	return parse_records_for_source(options.source, content, options.measure)
}

fn read_input_content(file string) !string {
	return if file == '-' {
		os.get_raw_lines_joined()
	} else {
		os.read_file(file)!
	}
}

fn parse_records_for_source(source string, content string, measure string) !([]UsageRecord, string) {
	return match source {
		'devin' { parse_devin_records(content)! }
		'factory' { parse_factory_records(content)! }
		'cosmos' { parse_cosmos_records(content, measure)! }
		else { error('unsupported source "${source}"') }
	}
}

fn set_non_empty(mut attrs map[string]string, key string, value string) {
	if value != '' {
		attrs[key] = value
	}
}

fn parse_devin_records(content string) !([]UsageRecord, string) {
	response := json.decode(DevinConsumption, content)!
	mut records := []UsageRecord{}
	for entry in response.consumption_by_date {
		mut attrs := map[string]string{}
		set_non_empty(mut attrs, 'org_id', response.org_id)
		set_non_empty(mut attrs, 'org_id', response.organization_id)
		set_non_empty(mut attrs, 'user_id', response.user_id)
		set_non_empty(mut attrs, 'project_id', response.project_id)
		set_non_empty(mut attrs, 'repository', response.repository)
		set_non_empty(mut attrs, 'repository', response.repo)
		set_non_empty(mut attrs, 'org_id', entry.org_id)
		set_non_empty(mut attrs, 'org_id', entry.organization_id)
		set_non_empty(mut attrs, 'user_id', entry.user_id)
		set_non_empty(mut attrs, 'project_id', entry.project_id)
		set_non_empty(mut attrs, 'repository', entry.repository)
		set_non_empty(mut attrs, 'repository', entry.repo)
		set_non_empty(mut attrs, 'model', entry.model)
		set_non_empty(mut attrs, 'session_id', entry.session_id)
		set_non_empty(mut attrs, 'record_id', entry.id)
		records << UsageRecord{
			date:       time.unix(i64(entry.date)).ymmdd()
			amount:     entry.acus
			source:     'devin'
			unit:       'ACU'
			attributes: attrs
		}
	}
	if records.len == 0 {
		return error('Devin input has no consumption_by_date entries')
	}
	return records, 'ACU'
}

fn parse_factory_records(content string) !([]UsageRecord, string) {
	response := json.decode(FactoryConsumption, content)!
	mut records := []UsageRecord{}
	for entry in response.data {
		if entry.date == '' {
			continue
		}
		mut attrs := map[string]string{}
		set_non_empty(mut attrs, 'org_id', response.org_id)
		set_non_empty(mut attrs, 'org_id', entry.org_id)
		set_non_empty(mut attrs, 'user_id', entry.user_id)
		set_non_empty(mut attrs, 'user_id', entry.user)
		set_non_empty(mut attrs, 'project_id', entry.project)
		set_non_empty(mut attrs, 'project_id', entry.project_id)
		set_non_empty(mut attrs, 'repository', entry.repository)
		set_non_empty(mut attrs, 'repository', entry.repo)
		set_non_empty(mut attrs, 'model', entry.model)
		set_non_empty(mut attrs, 'session_id', entry.session_id)
		set_non_empty(mut attrs, 'record_id', entry.id)
		records << UsageRecord{
			date:       entry.date
			amount:     entry.billable_tokens
			source:     'factory'
			unit:       'credits'
			attributes: attrs
		}
	}
	if records.len == 0 {
		return error('Factory input has no dated data entries')
	}
	return records, 'credits'
}

fn otlp_attr_string(v OtlpAnyValue) string {
	if v.string_value != '' {
		return v.string_value
	}
	if v.int_value != '' {
		return v.int_value
	}
	if v.double_value != 0 {
		return '${v.double_value}'
	}
	return ''
}

fn parse_cosmos_records(content string, measure string) !([]UsageRecord, string) {
	attribute := match measure {
		'credits' { 'cosmos.credits' }
		'cost' { 'cosmos.cost_usd' }
		else { return error('Cosmos measure must be "credits" or "cost"') }
	}

	unit := if measure == 'cost' { 'USD' } else { 'credits' }
	export := json.decode(OtlpExport, content)!
	mut records := []UsageRecord{}
	for resource in export.resource_spans {
		mut res_attrs := map[string]string{}
		for item in resource.resource.attributes {
			val := otlp_attr_string(item.value)
			if val != '' {
				res_attrs[item.key] = val
			}
		}
		for scope in resource.scope_spans {
			for span in scope.spans {
				if span.start_time_unix_nano.len < 10 {
					continue
				}
				seconds := strconv.parse_int(span.start_time_unix_nano[..10], 10, 64) or {
					continue
				}
				mut amount := 0.0
				mut found := false
				mut attrs := res_attrs.clone()
				set_non_empty(mut attrs, 'trace_id', span.trace_id)
				set_non_empty(mut attrs, 'span_id', span.span_id)
				for item in span.attributes {
					if item.key == attribute {
						amount += item.value.double_value
						found = true
					} else {
						val := otlp_attr_string(item.value)
						if val != '' {
							attrs[item.key] = val
						}
					}
				}
				if found {
					records << UsageRecord{
						date:       time.unix(seconds).ymmdd()
						amount:     amount
						source:     'cosmos'
						unit:       unit
						attributes: attrs
					}
				}
			}
		}
	}
	if records.len == 0 {
		return error('Cosmos input has no ${attribute} span attributes')
	}
	return records, unit
}
