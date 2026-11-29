# frozen_string_literal: true

require 'open3'
require 'tmpdir'
require_relative '../lib/upsert_plan'

$failures = 0
$count = 0

def check(name, expected, actual)
  $count += 1
  return if expected == actual

  $failures += 1
  warn "FAIL #{name}: expected #{expected.inspect}, got #{actual.inspect}"
end

def raises(name, pattern)
  $count += 1
  yield
  $failures += 1
  warn "FAIL #{name}: no error raised"
rescue ArgumentError => e
  return if e.message.match?(pattern)

  $failures += 1
  warn "FAIL #{name}: message #{e.message.inspect} does not match #{pattern.inspect}"
end

U = UpsertPlan
ROOT = File.expand_path('..', __dir__)
BIN = File.join(ROOT, 'bin/upsert-plan')
EXISTING = File.join(ROOT, 'existing.csv')
INCOMING = File.join(ROOT, 'incoming.csv')

def plan(ex, inc, **opts)
  U.plan(ex, inc, key: ['email'], **opts)
end

# The README example, checked by hand. Existing has 5 rows, incoming has 6.
# alpha: key differs only in case (ALPHA vs alpha), every compared cell equal -> unchanged.
# beta: plan Pro -> Basic -> update. gamma: company Example Com -> Example Org and phone (empty) -> 555-0103 -> update.
# delta: incoming phone is empty, default keep -> unchanged. zeta, eta: not in existing -> insert. epsilon: not in incoming.
r = plan(File.read(EXISTING), File.read(INCOMING))
check('row counts', [5, 6], [r[:existing_rows], r[:incoming_rows]])
check('compared columns', %w[name company plan phone], r[:compared])
check('not compared', ['source'], r[:not_compared])
check('inserts', %w[zeta@example.com eta@example.com], r[:inserts])
check('update keys', %w[beta@example.com gamma@example.com], r[:updates].map { |u| u[:key] })
check('beta change', [['plan', 'Pro', 'Basic']], r[:updates][0][:changes])
check('gamma changes', [['company', 'Example Com', 'Example Org'], ['phone', '', '555-0103']], r[:updates][1][:changes])
check('unchanged', 2, r[:unchanged])
check('not in incoming', 1, r[:not_in_incoming])
text = U.render(r)
check('render counts', true, text.include?("insert: 2\nupdate: 2\nunchanged: 2\nnot in incoming (nothing is deleted): 1\n"))
check('render change line', true, text.include?("    phone: (empty) -> 555-0103\n"))

# --empty overwrite: delta's empty incoming phone now differs from the filled 555-0104.
ro = plan(File.read(EXISTING), File.read(INCOMING), empty: 'overwrite')
check('overwrite updates', %w[beta@example.com gamma@example.com delta@example.com], ro[:updates].map { |u| u[:key] })
check('overwrite delta change', [['phone', '555-0104', '']], ro[:updates][2][:changes])
check('overwrite unchanged', 1, ro[:unchanged])

# --ignore leaves a column out: ignoring plan removes beta's only change, so beta becomes unchanged.
ri = plan(File.read(EXISTING), File.read(INCOMING), ignore: ['Plan'])
check('ignore compared', %w[name company phone], ri[:compared])
check('ignore updates', %w[gamma@example.com], ri[:updates].map { |u| u[:key] })
check('ignore unchanged', 3, ri[:unchanged])

# Values are compared trimmed and case-sensitive; keys are trimmed and case-insensitive.
ex = "email,name\na@example.com,Alpha\n"
check('trimmed equal', 1, plan(ex, "email,name\n  A@Example.com , Alpha \n")[:unchanged])
check('case-sensitive value', [['name', 'Alpha', 'alpha']], plan(ex, "email,name\na@example.com,alpha\n")[:updates][0][:changes])

# Composite key: parts trimmed, lower-cased, joined with |.
cex = "first,last,city\nAda,Beta,One\nAda,Gamma,Two\n"
cinc = "first,last,city\n ada ,BETA,One\nAda,Gamma,Three\nBo,Delta,Four\n"
rc = U.plan(cex, cinc, key: U.key_columns('first, last'))
check('composite counts', [1, 1, 1], [rc[:inserts].size, rc[:updates].size, rc[:unchanged]])
check('composite insert key', ['Bo|Delta'], rc[:inserts])
check('composite update', [['city', 'Two', 'Three']], rc[:updates][0][:changes])

# BOM, CRLF, header spacing and case, extra columns ignored by the comparison.
rb = U.plan("﻿Email , Name \r\nx@example.com,One\r\n", " EMAIL,name,Extra\r\nx@example.com,One,zzz\r\ny@example.com,Two,q\r\n", key: ['email'])
check('bom crlf', [1, 1, ['extra']], [rb[:unchanged], rb[:inserts].size, rb[:not_compared]])

# Existing file with a header and no data rows: every incoming row is an insert.
check('empty existing', 1, plan("email,name\n", "email,name\nq@example.com,Q\n")[:inserts].size)

# Output file: action first, then the incoming columns, only inserts and updates, in incoming order.
csv = U.plan_csv(r)
check('plan csv', "action,email,name,company,plan,phone,source\n" \
                  "update,beta@example.com,Beta Two,Example Org,Basic,555-0102,import-a\n" \
                  "update,gamma@example.com,Gamma Three,Example Org,Basic,555-0103,import-a\n" \
                  "insert,zeta@example.com,Zeta Six,Example Net,Pro,555-0106,import-a\n" \
                  "insert,eta@example.com,Eta Seven,Example Net,Basic,555-0107,import-a\n", csv)

# Arguments.
a = U.parse_args(%w[e.csv i.csv --key Email,Name --ignore Phone,Plan --empty overwrite --out p.csv])
check('parse args', [%w[email name], %w[phone plan], 'overwrite', 'p.csv'], a.values_at(:key, :ignore, :empty, :out))
check('parse key=', %w[email], U.parse_args(%w[e.csv i.csv --key=email])[:key])
raises('key required', /--key is required/) { U.parse_args(%w[e.csv i.csv]) }
raises('one file', /two CSV files/) { U.parse_args(%w[e.csv --key email]) }
raises('unknown option', /unknown option --nope/) { U.parse_args(%w[e.csv i.csv --key email --nope]) }
raises('bad empty mode', /--empty must be keep or overwrite/) { U.parse_args(%w[e.csv i.csv --key email --empty maybe]) }
raises('key needs value', /--key needs a value/) { U.parse_args(%w[e.csv i.csv --key]) }

# Input errors.
raises('key missing in existing', /key column\(s\) email not found in old\.csv/) do
  U.plan("id,name\n1,a\n", "email,name\nq@example.com,a\n", key: ['email'], existing_name: 'old.csv', incoming_name: 'new.csv')
end
raises('key missing in incoming', /key column\(s\) email not found in new\.csv/) do
  U.plan("email,name\nq@example.com,a\n", "id,name\n1,a\n", key: ['email'], existing_name: 'old.csv', incoming_name: 'new.csv')
end
raises('empty key incoming', /new\.csv row 3: empty key value in column email/) do
  U.plan("email,name\nq@example.com,a\n", "email,name\nq@example.com,a\n  ,b\n", key: ['email'], existing_name: 'old.csv', incoming_name: 'new.csv')
end
raises('empty key existing', /old\.csv row 2: empty key value/) do
  U.plan("email,name\n,a\n", "email,name\nq@example.com,a\n", key: ['email'], existing_name: 'old.csv', incoming_name: 'new.csv')
end
raises('duplicate key incoming', /duplicate key "Q@example.com" in new\.csv \(rows 2 and 3\)/) do
  U.plan("email,name\nq@example.com,a\n", "email,name\nq@example.com,a\nQ@example.com,b\n", key: ['email'], incoming_name: 'new.csv')
end
raises('duplicate key existing', /duplicate key .* in old\.csv/) do
  U.plan("email,name\nq@example.com,a\nq@example.com,b\n", "email,name\nq@example.com,a\n", key: ['email'], existing_name: 'old.csv')
end
raises('no incoming rows', /no data rows in new\.csv/) { U.plan("email,name\nq@example.com,a\n", "email,name\n", key: ['email'], incoming_name: 'new.csv') }
raises('bad empty mode in plan', /--empty must be keep or overwrite/) { plan("email\nq@example.com\n", "email\nq@example.com\n", empty: 'x') }

# Command line.
o, _e, st = Open3.capture3(BIN, EXISTING, INCOMING, '--key', 'email')
check('cli ok exit', true, st.success?)
check('cli output matches render', U.render(r), o)
Dir.mktmpdir do |dir|
  out = File.join(dir, 'plan.csv')
  o, _e, st = Open3.capture3(BIN, EXISTING, INCOMING, '--key', 'email', '--out', out)
  check('cli out exit', true, st.success?)
  check('cli out file', csv, File.read(out))
  check('cli out message', true, o.end_with?("wrote 4 rows to #{out}\n"))
  bad = File.join(dir, 'bad.csv')
  File.write(bad, "id,name\n1,a\n")
  _o, e, st = Open3.capture3(BIN, bad, INCOMING, '--key', 'email')
  check('cli key missing exit', false, st.success?)
  check('cli key missing message', true, e.start_with?('error: key column(s) email not found in bad.csv'))
  File.write(bad, "email,name\n,a\n")
  _o, e, st = Open3.capture3(BIN, EXISTING, bad, '--key', 'email')
  check('cli empty key exit', false, st.success?)
  check('cli empty key message', true, e.start_with?('error: bad.csv row 2: empty key value'))
  File.write(bad, "email,name\n")
  _o, e, st = Open3.capture3(BIN, EXISTING, bad, '--key', 'email')
  check('cli no rows exit', false, st.success?)
  check('cli no rows message', true, e.start_with?('error: no data rows in bad.csv'))
  _o, e, st = Open3.capture3(BIN, EXISTING, INCOMING, '--key', 'email', '--out', File.join(dir, 'no', 'such', 'plan.csv'))
  check('cli unwritable out exit', false, st.success?)
  check('cli unwritable out message', true, e.start_with?('error: No such file'))
end
_o, e, st = Open3.capture3(BIN, File.join(ROOT, 'nope.csv'), INCOMING, '--key', 'email')
check('cli missing file exit', false, st.success?)
check('cli missing file message', true, e.start_with?('error: No such file'))
_o, e, st = Open3.capture3(BIN, EXISTING, INCOMING)
check('cli missing key exit', false, st.success?)
check('cli missing key message', true, e.start_with?('error: --key is required'))

puts "#{$count - $failures} of #{$count} checks passed"
exit($failures.zero? ? 0 : 1)
