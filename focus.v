module main

import crypto.sha256
import json
import math
import os
import strings
import yaml

const runway_version = '0.1.0'
const focus_spec_version = '1.0'

struct RateCard {
	rate_card_version int
	billing_currency  string
	rates             []RateEntry
}

struct RateEntry {
	source               string
	unit                 string
	model                string
	effective_start      string
	effective_end        string
	unit_price           f64
	effective_unit_price f64
	has_effective_price  bool
	pricing_category     string = 'Standard'
}

struct ExportOptions {
	format    string = 'focus'
	source    string
	file      string
	rate_card string
	out       string
	manifest  string
	measure   string = 'credits'
}

struct FocusRow {
	billing_currency    string
	billed_cost         string
	effective_cost      string
	charge_category     string
	charge_period_start string
	charge_period_end   string
	consumed_quantity   string
	consumed_unit       string
	pricing_category    string
	provider_name       string
	service_name        string
	resource_id         string
	sku_id              string
	tags                string
	rated               bool
}

struct ExportManifest {
	runway_version    string
	focus_version     string
	rate_card_version int
	rate_card_sha256  string
	input_file        string
	input_sha256      string
	output_file       string
	output_sha256     string
	billing_currency  string
	total_records     int
	rated_records     int
	unrated_records   int
}

fn parse_export_options(args []string) !ExportOptions {
	mut opts := ExportOptions{}
	mut index := 0
	for index < args.len {
		if index + 1 >= args.len {
			return error('${args[index]} requires a value')
		}
		value := args[index + 1]
		match args[index] {
			'--format' {
				opts = ExportOptions{
					...opts
					format: value
				}
			}
			'--source' {
				opts = ExportOptions{
					...opts
					source: value
				}
			}
			'--file', '-f' {
				opts = ExportOptions{
					...opts
					file: value
				}
			}
			'--rate-card' {
				opts = ExportOptions{
					...opts
					rate_card: value
				}
			}
			'--out', '-o' {
				opts = ExportOptions{
					...opts
					out: value
				}
			}
			'--manifest' {
				opts = ExportOptions{
					...opts
					manifest: value
				}
			}
			'--measure' {
				opts = ExportOptions{
					...opts
					measure: value
				}
			}
			else {
				return error('unknown option "${args[index]}"')
			}
		}

		index += 2
	}
	if opts.format != 'focus' {
		return error('unsupported export format "${opts.format}" (expected "focus")')
	}
	if opts.source == '' || opts.file == '' || opts.rate_card == '' || opts.out == '' {
		return error('export requires --source, --file, --rate-card, and --out')
	}
	return opts
}

fn parse_rate_card(content string) !RateCard {
	doc := yaml.parse_text(content)!
	root := rc_as_map(doc.root, 'rate card root')!
	version := if v := root['rate_card_version'] {
		rc_as_int(v, 'rate_card_version')!
	} else {
		0
	}
	currency := if v := root['billing_currency'] {
		rc_as_string(v)
	} else {
		''
	}
	mut rates := []RateEntry{}
	if r_raw := root['rates'] {
		r_list := rc_as_list(r_raw, 'rates')!
		for i, item in r_list {
			m := rc_as_map(item, 'rates[${i}]')!
			unit_price := if v := m['unit_price'] {
				rc_as_f64(v, 'rates[${i}].unit_price')!
			} else {
				-1.0
			}
			mut eff_price := unit_price
			mut has_eff := false
			if v := m['effective_unit_price'] {
				if v !is yaml.Null {
					eff_price = rc_as_f64(v, 'rates[${i}].effective_unit_price')!
					has_eff = true
				}
			}
			cat := if v := m['pricing_category'] { rc_as_string(v) } else { 'Standard' }
			rates << RateEntry{
				source:               if v := m['source'] { rc_as_string(v) } else { '' }
				unit:                 if v := m['unit'] { rc_as_string(v) } else { '' }
				model:                if v := m['model'] { rc_as_string(v) } else { '' }
				effective_start:      if v := m['effective_start'] { rc_as_string(v) } else { '' }
				effective_end:        if v := m['effective_end'] { rc_as_string(v) } else { '' }
				unit_price:           unit_price
				effective_unit_price: eff_price
				has_effective_price:  has_eff
				pricing_category:     if cat == '' { 'Standard' } else { cat }
			}
		}
	}
	return RateCard{
		rate_card_version: version
		billing_currency:  currency
		rates:             rates
	}
}

fn rc_as_map(v yaml.Any, name string) !map[string]yaml.Any {
	if v is map[string]yaml.Any {
		return v
	}
	return error('${name} must be a mapping')
}

fn rc_as_list(v yaml.Any, name string) ![]yaml.Any {
	if v is []yaml.Any {
		return v
	}
	return error('${name} must be a list')
}

fn rc_as_string(v yaml.Any) string {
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

fn rc_as_int(v yaml.Any, name string) !int {
	return match v {
		int { v }
		i64 { int(v) }
		u64 { int(v) }
		else { error('${name} must be an integer') }
	}
}

fn rc_as_f64(v yaml.Any, name string) !f64 {
	return match v {
		f64 { v }
		int { f64(v) }
		i64 { f64(v) }
		u64 { f64(v) }
		else { error('${name} must be a number') }
	}
}

fn is_valid_currency(code string) bool {
	if code.len != 3 {
		return false
	}
	for ch in code {
		if ch < `A` || ch > `Z` {
			return false
		}
	}
	return true
}

fn validate_rate_card(rc RateCard) []string {
	mut errs := []string{}
	if rc.rate_card_version != 1 {
		errs << 'rate_card_version must be 1 (got ${rc.rate_card_version})'
	}
	if !is_valid_currency(rc.billing_currency) {
		errs << 'billing_currency must be a 3-letter uppercase ISO code (got "${rc.billing_currency}")'
	}
	if rc.rates.len == 0 {
		errs << 'rate card must define at least one rate'
	}
	mut groups := map[string][]RateEntry{}
	for i, r in rc.rates {
		if r.source !in ['devin', 'factory', 'cosmos'] {
			errs << 'rates[${i}] has unsupported source "${r.source}"'
		}
		if r.unit == '' {
			errs << 'rates[${i}] requires a non-empty unit'
		}
		if r.unit_price < 0 {
			errs << 'rates[${i}] unit_price must be non-negative'
		}
		if r.effective_unit_price < 0 {
			errs << 'rates[${i}] effective_unit_price must be non-negative'
		}
		if r.pricing_category !in ['Standard', 'Committed', 'Discounted'] {
			errs << 'rates[${i}] has invalid pricing_category "${r.pricing_category}"'
		}
		start := parse_date(r.effective_start) or {
			errs << 'rates[${i}] has invalid effective_start "${r.effective_start}"'
			continue
		}
		end := parse_date(r.effective_end) or {
			errs << 'rates[${i}] has invalid effective_end "${r.effective_end}"'
			continue
		}
		if end.unix() < start.unix() {
			errs << 'rates[${i}] effective_end (${r.effective_end}) is before effective_start (${r.effective_start})'
			continue
		}
		key := '${r.source}|${r.unit}|${r.model}'
		groups[key] << r
	}
	mut keys := groups.keys()
	keys.sort()
	for key in keys {
		mut entries := groups[key].clone()
		entries.sort(a.effective_start < b.effective_start)
		for i in 1 .. entries.len {
			prev := entries[i - 1]
			curr := entries[i]
			prev_end := parse_date(prev.effective_end) or { continue }
			curr_start := parse_date(curr.effective_start) or { continue }
			expected_next := prev_end.add_days(1)
			if curr_start.unix() <= prev_end.unix() {
				errs << 'overlapping effective dates for ${key}: ${prev.effective_start}..${prev.effective_end} and ${curr.effective_start}..${curr.effective_end}'
			} else if curr_start.unix() > expected_next.unix() {
				errs << 'gap in effective dates for ${key}: between ${prev.effective_end} and ${curr.effective_start}'
			}
		}
	}
	return errs
}

fn find_rate(rc RateCard, source string, unit string, model string, date string) ?RateEntry {
	// Prefer an exact model match first.
	if model != '' {
		for r in rc.rates {
			if r.source == source && r.unit == unit && r.model == model && r.effective_start <= date
				&& date <= r.effective_end {
				return r
			}
		}
	}
	// Fall back to default rate (empty model) for (source, unit).
	for r in rc.rates {
		if r.source == source && r.unit == unit && r.model == '' && r.effective_start <= date
			&& date <= r.effective_end {
			return r
		}
	}
	return none
}

fn provider_and_service(source string) (string, string) {
	return match source {
		'devin' { 'Devin', 'Devin' }
		'factory' { 'Factory', 'Factory Analytics' }
		'cosmos' { 'Cosmos', 'Cosmos' }
		else { source, source }
	}
}

fn derive_resource_id(rec UsageRecord) string {
	for key in ['session.id', 'service.name', 'project_id', 'repository', 'org_id'] {
		if v := rec.attributes[key] {
			if v != '' {
				return v
			}
		}
	}
	return '${rec.source}:${rec.date}'
}

fn format_number(val f64) string {
	rounded := math.round(val * 1000000.0) / 1000000.0
	mut s := '${rounded:.6f}'
	for s.ends_with('0') {
		s = s[..s.len - 1]
	}
	if s.ends_with('.') {
		s = s[..s.len - 1]
	}
	if s == '' || s == '-0' {
		return '0'
	}
	return s
}

fn encode_sorted_tags(attrs map[string]string) string {
	if attrs.len == 0 {
		return '{}'
	}
	mut keys := attrs.keys()
	keys.sort()
	mut sb := strings.new_builder(64)
	sb.write_u8(`{`)
	for i, k in keys {
		if i > 0 {
			sb.write_u8(`,`)
		}
		sb.write_string(json.encode(k))
		sb.write_u8(`:`)
		sb.write_string(json.encode(attrs[k]))
	}
	sb.write_u8(`}`)
	return sb.str()
}

fn build_focus_rows(records []UsageRecord, rc RateCard) !([]FocusRow, int, int) {
	errs := validate_rate_card(rc)
	if errs.len > 0 {
		return error('invalid rate card: ${errs.join('; ')}')
	}
	mut rows := []FocusRow{}
	mut rated := 0
	mut unrated := 0
	for rec in records {
		day := parse_date(rec.date)!
		next_day := day.add_days(1)
		provider, service := provider_and_service(rec.source)
		model := rec.attributes['gen_ai.request.model'] or { rec.attributes['model'] or { '' } }
		sku_id := if model != '' { model } else { '${rec.source}-${rec.unit}' }
		resource_id := derive_resource_id(rec)
		mut tags := rec.attributes.clone()

		if rate := find_rate(rc, rec.source, rec.unit, model, rec.date) {
			billed := rec.amount * rate.unit_price
			effective := rec.amount * rate.effective_unit_price
			rated++
			rows << FocusRow{
				billing_currency:    rc.billing_currency
				billed_cost:         format_number(billed)
				effective_cost:      format_number(effective)
				charge_category:     'Usage'
				charge_period_start: '${day.ymmdd()}T00:00:00Z'
				charge_period_end:   '${next_day.ymmdd()}T00:00:00Z'
				consumed_quantity:   format_number(rec.amount)
				consumed_unit:       rec.unit
				pricing_category:    rate.pricing_category
				provider_name:       provider
				service_name:        service
				resource_id:         resource_id
				sku_id:              sku_id
				tags:                encode_sorted_tags(tags)
				rated:               true
			}
		} else {
			unrated++
			tags['runway.unrated'] = 'true'
			rows << FocusRow{
				billing_currency:    rc.billing_currency
				billed_cost:         ''
				effective_cost:      ''
				charge_category:     'Usage'
				charge_period_start: '${day.ymmdd()}T00:00:00Z'
				charge_period_end:   '${next_day.ymmdd()}T00:00:00Z'
				consumed_quantity:   format_number(rec.amount)
				consumed_unit:       rec.unit
				pricing_category:    ''
				provider_name:       provider
				service_name:        service
				resource_id:         resource_id
				sku_id:              sku_id
				tags:                encode_sorted_tags(tags)
				rated:               false
			}
		}
	}
	rows.sort_with_compare(fn (a &FocusRow, b &FocusRow) int {
		if a.charge_period_start != b.charge_period_start {
			return compare_strings(a.charge_period_start, b.charge_period_start)
		}
		if a.provider_name != b.provider_name {
			return compare_strings(a.provider_name, b.provider_name)
		}
		if a.resource_id != b.resource_id {
			return compare_strings(a.resource_id, b.resource_id)
		}
		if a.sku_id != b.sku_id {
			return compare_strings(a.sku_id, b.sku_id)
		}
		if a.consumed_unit != b.consumed_unit {
			return compare_strings(a.consumed_unit, b.consumed_unit)
		}
		if a.consumed_quantity != b.consumed_quantity {
			return compare_strings(a.consumed_quantity, b.consumed_quantity)
		}
		return compare_strings(a.tags, b.tags)
	})
	return rows, rated, unrated
}

fn csv_escape(field string) string {
	if field.contains(',') || field.contains('"') || field.contains('\n') || field.contains('\r') {
		return '"' + field.replace('"', '""') + '"'
	}
	return field
}

fn render_focus_csv(rows []FocusRow) string {
	mut sb := strings.new_builder(256)
	sb.write_string('BillingCurrency,BilledCost,EffectiveCost,ChargeCategory,ChargePeriodStart,ChargePeriodEnd,ConsumedQuantity,ConsumedUnit,PricingCategory,ProviderName,ServiceName,ResourceId,SkuId,Tags\n')
	for r in rows {
		fields := [
			r.billing_currency,
			r.billed_cost,
			r.effective_cost,
			r.charge_category,
			r.charge_period_start,
			r.charge_period_end,
			r.consumed_quantity,
			r.consumed_unit,
			r.pricing_category,
			r.provider_name,
			r.service_name,
			r.resource_id,
			r.sku_id,
			r.tags,
		]
		for i, f in fields {
			if i > 0 {
				sb.write_u8(`,`)
			}
			sb.write_string(csv_escape(f))
		}
		sb.write_u8(`\n`)
	}
	return sb.str()
}

fn execute_focus_export(options ExportOptions) !(ExportManifest, string) {
	rc_content := os.read_file(options.rate_card)!
	rc := parse_rate_card(rc_content)!
	input_content := read_input_content(options.file)!
	records, _ := parse_records_for_source(options.source, input_content, options.measure)!
	rows, rated, unrated := build_focus_rows(records, rc)!
	csv_output := render_focus_csv(rows)
	manifest := ExportManifest{
		runway_version:    runway_version
		focus_version:     focus_spec_version
		rate_card_version: rc.rate_card_version
		rate_card_sha256:  sha256.hexhash(rc_content)
		input_file:        options.file
		input_sha256:      sha256.hexhash(input_content)
		output_file:       options.out
		output_sha256:     sha256.hexhash(csv_output)
		billing_currency:  rc.billing_currency
		total_records:     rows.len
		rated_records:     rated
		unrated_records:   unrated
	}
	if options.out != '-' {
		os.write_file(options.out, csv_output)!
		manifest_path := if options.manifest != '' {
			options.manifest
		} else {
			'${options.out}.manifest.json'
		}
		os.write_file(manifest_path, json.encode(manifest) + '\n')!
	} else if options.manifest != '' {
		os.write_file(options.manifest, json.encode(manifest) + '\n')!
	}
	return manifest, csv_output
}
