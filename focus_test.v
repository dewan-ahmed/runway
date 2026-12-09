module main

import os

fn test_rate_card_validation_catches_gaps_overlaps_and_invalid_fields() {
	bad_rc := '
rate_card_version: 2
billing_currency: us
rates:
  - source: devin
    unit: ACU
    effective_start: "2026-11-01"
    effective_end: "2026-11-10"
    unit_price: 2.0
  - source: devin
    unit: ACU
    effective_start: "2026-11-10"
    effective_end: "2026-11-20"
    unit_price: 2.5
  - source: factory
    unit: credits
    effective_start: "2026-11-01"
    effective_end: "2026-11-10"
    unit_price: 0.1
  - source: factory
    unit: credits
    effective_start: "2026-11-15"
    effective_end: "2026-11-30"
    unit_price: 0.12
'
	rc := parse_rate_card(bad_rc)!
	errs := validate_rate_card(rc)
	joined := errs.join('\n')
	assert joined.contains('rate_card_version must be 1')
	assert joined.contains('billing_currency must be a 3-letter uppercase ISO code')
	assert joined.contains('overlapping effective dates for devin|ACU|')
	assert joined.contains('gap in effective dates for factory|credits|')
}

fn test_rate_card_contiguous_ranges_and_json_format_are_valid() {
	good_rc := '
rate_card_version: 1
billing_currency: USD
rates:
  - source: devin
    unit: ACU
    effective_start: "2026-11-01"
    effective_end: "2026-11-15"
    unit_price: 2.25
    effective_unit_price: 2.0
    pricing_category: Committed
  - source: devin
    unit: ACU
    effective_start: "2026-11-16"
    effective_end: "2026-11-30"
    unit_price: 2.5
'
	rc := parse_rate_card(good_rc)!
	assert validate_rate_card(rc).len == 0

	json_rc := '{"rate_card_version":1,"billing_currency":"CAD","rates":[{"source":"cosmos","unit":"credits","effective_start":"2026-11-01","effective_end":"2026-11-30","unit_price":0.05}]}'
	rc_json := parse_rate_card(json_rc)!
	assert validate_rate_card(rc_json).len == 0
}

fn test_unmatched_records_keep_native_units_and_never_default_to_zero() {
	rc_text := '
rate_card_version: 1
billing_currency: USD
rates:
  - source: devin
    unit: ACU
    effective_start: "2026-11-01"
    effective_end: "2026-11-02"
    unit_price: 2.0
'
	rc := parse_rate_card(rc_text)!
	devin_json := '{"total_acus":40,"consumption_by_date":[
		{"date":1793505600,"acus":10},
		{"date":1793764800,"acus":30}
	]}'
	records, _ := parse_devin_records(devin_json)!
	rows, rated, unrated := build_focus_rows(records, rc)!
	assert rows.len == 2
	assert rated == 1
	assert unrated == 1

	// 2026-11-01 is rated: 10 ACU * 2.0 = 20 USD.
	assert rows[0].consumed_quantity == '10'
	assert rows[0].consumed_unit == 'ACU'
	assert rows[0].billed_cost == '20'
	assert rows[0].effective_cost == '20'
	assert rows[0].rated

	// 2026-11-04 is outside effective_end -> unrated, empty costs, flagged in tags.
	assert rows[1].consumed_quantity == '30'
	assert rows[1].consumed_unit == 'ACU'
	assert rows[1].billed_cost == ''
	assert rows[1].effective_cost == ''
	assert !rows[1].rated
	assert rows[1].tags.contains('"runway.unrated":"true"')
}

fn test_focus_roundtrip_deterministic_for_devin_factory_and_cosmos() {
	rc_text := '
rate_card_version: 1
billing_currency: USD
rates:
  - source: devin
    unit: ACU
    effective_start: "2026-11-01"
    effective_end: "2026-11-30"
    unit_price: 2.5
    effective_unit_price: 2.0
    pricing_category: Committed
  - source: factory
    unit: credits
    effective_start: "2026-11-01"
    effective_end: "2026-11-30"
    unit_price: 0.1
  - source: factory
    unit: credits
    model: claude-opus
    effective_start: "2026-11-01"
    effective_end: "2026-11-30"
    unit_price: 0.25
    pricing_category: Discounted
  - source: cosmos
    unit: credits
    effective_start: "2026-11-01"
    effective_end: "2026-11-30"
    unit_price: 0.5
'
	rc := parse_rate_card(rc_text)!

	// 1. Devin fixture
	devin_json := '{"total_acus":15,"org_id":"org-1","consumption_by_date":[
		{"date":1793505600,"acus":15,"project_id":"proj-alpha"}
	]}'
	d_recs, _ := parse_devin_records(devin_json)!
	d_rows_a, _, _ := build_focus_rows(d_recs, rc)!
	d_rows_b, _, _ := build_focus_rows(d_recs, rc)!
	csv_a := render_focus_csv(d_rows_a)
	csv_b := render_focus_csv(d_rows_b)
	assert csv_a == csv_b
	assert csv_a.starts_with('BillingCurrency,BilledCost,EffectiveCost,ChargeCategory,ChargePeriodStart,ChargePeriodEnd,ConsumedQuantity,ConsumedUnit,PricingCategory,ProviderName,ServiceName,ResourceId,SkuId,Tags\n')
	assert csv_a.contains('USD,37.5,30,Usage,2026-11-01T00:00:00Z,2026-11-02T00:00:00Z,15,ACU,Committed,Devin,Devin,proj-alpha,devin-ACU,')

	// 2. Factory fixture (model-specific rate overrides default)
	factory_json := '{"data":[
		{"date":"2026-11-05","billable_tokens":10,"model":"claude-opus","repository":"acme/api"},
		{"date":"2026-11-05","billable_tokens":10,"repository":"acme/web"}
	]}'
	f_recs, _ := parse_factory_records(factory_json)!
	f_rows, f_rated, f_unrated := build_focus_rows(f_recs, rc)!
	assert f_rated == 2
	assert f_unrated == 0
	f_csv := render_focus_csv(f_rows)
	assert f_csv.contains('USD,2.5,2.5,Usage,2026-11-05T00:00:00Z,2026-11-06T00:00:00Z,10,credits,Discounted,Factory,Factory Analytics,acme/api,claude-opus,')
	assert f_csv.contains('USD,1,1,Usage,2026-11-05T00:00:00Z,2026-11-06T00:00:00Z,10,credits,Standard,Factory,Factory Analytics,acme/web,factory-credits,')

	// 3. Cosmos OTLP fixture + end-to-end file & manifest provenance check
	cosmos_json := '{"resourceSpans":[{"resource":{"attributes":[
		{"key":"service.name","value":{"stringValue":"checkout"}}
	]},"scopeSpans":[{"spans":[
		{"startTimeUnixNano":"1793505600000000000","attributes":[
			{"key":"cosmos.credits","value":{"doubleValue":12}},
			{"key":"session.id","value":{"stringValue":"sess-42"}}
		]}
	]}]}]}'
	tmp := os.join_path(os.temp_dir(), 'runway-focus-test-${os.getpid()}')
	os.mkdir_all(tmp)!
	defer {
		os.rmdir_all(tmp) or {}
	}
	rc_path := os.join_path(tmp, 'rates.yaml')
	in_path := os.join_path(tmp, 'traces.json')
	out_path := os.join_path(tmp, 'usage.csv')
	os.write_file(rc_path, rc_text)!
	os.write_file(in_path, cosmos_json)!

	manifest, csv_out := execute_focus_export(ExportOptions{
		format:    'focus'
		source:    'cosmos'
		file:      in_path
		rate_card: rc_path
		out:       out_path
		measure:   'credits'
	})!
	assert manifest.runway_version == runway_version
	assert manifest.focus_version == focus_spec_version
	assert manifest.rate_card_version == 1
	assert manifest.total_records == 1
	assert manifest.rated_records == 1
	assert manifest.unrated_records == 0
	assert manifest.input_sha256.len == 64
	assert manifest.rate_card_sha256.len == 64
	assert manifest.output_sha256.len == 64
	assert os.read_file(out_path)! == csv_out
	assert os.exists('${out_path}.manifest.json')
	assert csv_out.contains('USD,6,6,Usage,2026-11-01T00:00:00Z,2026-11-02T00:00:00Z,12,credits,Standard,Cosmos,Cosmos,sess-42,cosmos-credits,')
}
