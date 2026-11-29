# upsert-plan

Ruby command line tool and library. Give it an existing CSV and an incoming CSV and the column (or columns) that identify a row. It plans an upsert without calling anything: each incoming row is an insert, an update (with every changed column as column: old -> new) or unchanged, and it counts the existing rows that are not in the incoming file. Nothing is deleted and nothing is sent anywhere.

Part of the [OneGTMLab](https://www.onegtmlab.dev) free GTM tools. Background on the idea: [Freshsales](https://www.onegtmlab.dev/tool-directory/crm/freshsales).

## Install

```
gem install upsert-plan
```

## Use

Two CSV files with a header row, and --key with one column name or a comma list of names (a composite key: the parts are trimmed, lower-cased and joined with a bar). It is a diff of two files you give it: it knows no CRM, calls no API and deletes nothing. --ignore takes a comma list of columns to leave out of the comparison (default none). The compared columns are the columns present in both files, minus the key columns, minus the ignored ones; columns only in the incoming file are listed once as not compared. Values are compared trimmed and case-sensitive; keys are trimmed and case-insensitive. --empty keep|overwrite (default keep, set by you): with keep an empty incoming cell is never a change; with overwrite an empty incoming cell that differs from a filled existing cell is a change, shown as old -> (empty). Existing keys that are absent from the incoming file are only counted. --out FILE writes a CSV of the incoming rows that are an insert or an update, with an extra first column called action. Headers are matched trimmed and ignoring upper and lower case, extra columns are fine, and a UTF-8 BOM and CRLF line endings are accepted. A key column missing in either file (the file is named), an empty key value (the file and row are named), a duplicate key inside one file (the key is named), a bad option, a missing file or an incoming file with no data rows stops the run with an error and a non-zero exit code.

```
$ ruby bin/upsert-plan existing.csv incoming.csv --key email
existing rows: 5
incoming rows: 6
key: email
compared columns: name, company, plan, phone
not compared (not in existing): source
empty incoming cells: keep (an empty cell is not a change)

insert: 2
update: 2
unchanged: 2
not in incoming (nothing is deleted): 1

updates (2)
  beta@example.com
    plan: Pro -> Basic
  gamma@example.com
    company: Example Com -> Example Org
    phone: (empty) -> 555-0103

inserts (2)
  zeta@example.com
  eta@example.com
```

## Test

```
ruby test/run.rb
```

Offline, no network calls, no dependencies beyond the language runtime. MIT licensed.
